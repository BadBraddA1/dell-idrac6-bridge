"""HTTP reverse proxy: modern browser -> localhost -> iDRAC 6 (TLS 1.0)."""

from __future__ import annotations

import http.client
import re
import ssl
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Optional
from urllib.parse import urljoin, urlparse


def legacy_ssl_context() -> ssl.SSLContext:
    """Build an SSL context old enough for iDRAC 6 (TLS 1.0, weak ciphers)."""
    # iDRAC 6 only speaks TLS 1.0 with legacy ciphers (e.g. DHE-RSA-AES256-SHA).
    # Python 3.13+ linked to OpenSSL 3.6+ rejects ssl.PROTOCOL_TLSv1 with
    # "[SSL] internal error". PROTOCOL_TLS_CLIENT + min TLSv1 + SECLEVEL=0 works.
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.minimum_version = ssl.TLSVersion.TLSv1
    ctx.maximum_version = ssl.TLSVersion.TLSv1_2
    if hasattr(ssl, "OP_LEGACY_SERVER_CONNECT"):
        ctx.options |= ssl.OP_LEGACY_SERVER_CONNECT
    for ciphers in (
        "DEFAULT@SECLEVEL=0",
        "AES256-SHA:DHE-RSA-AES256-SHA:ALL:@SECLEVEL=0",
    ):
        try:
            ctx.set_ciphers(ciphers)
            break
        except ssl.SSLError:
            continue
    return ctx


class IDRACProxyHandler(BaseHTTPRequestHandler):
    idrac_host: str = ""
    idrac_port: int = 443
    ssl_context: Optional[ssl.SSLContext] = None

    def log_message(self, fmt: str, *args) -> None:
        print(f"[proxy] {self.address_string()} {fmt % args}")

    def _upstream(
        self, method: str, path: str, headers: dict[str, str], body: bytes | None
    ) -> tuple[int, dict[str, str], bytes]:
        assert self.ssl_context is not None
        conn = http.client.HTTPSConnection(
            self.idrac_host,
            self.idrac_port,
            context=self.ssl_context,
            timeout=120,
        )
        try:
            conn.request(method, path, body=body, headers=headers)
            resp = conn.getresponse()
            data = resp.read()
            out_headers = {
                k: v
                for k, v in resp.getheaders()
                if k.lower() not in ("transfer-encoding", "connection")
            }
            return resp.status, out_headers, data
        finally:
            conn.close()

    def _rewrite_body(self, body: bytes, content_type: str) -> bytes:
        if not content_type or "html" not in content_type.lower():
            return body
        text = body.decode("utf-8", errors="replace")
        local = f"http://127.0.0.1:{self.server.server_port}"
        remote_https = f"https://{self.idrac_host}:{self.idrac_port}"
        remote_host = f"https://{self.idrac_host}"

        text = text.replace(remote_https, local)
        text = text.replace(remote_host, local)
        text = re.sub(
            rf"https?://{re.escape(self.idrac_host)}(?::\d+)?",
            local,
            text,
            flags=re.IGNORECASE,
        )
        return text.encode("utf-8")

    def _proxy(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path or "/"
        if parsed.query:
            path = f"{path}?{parsed.query}"

        length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(length) if length else None

        hop_by_hop = {
            "connection",
            "keep-alive",
            "proxy-authenticate",
            "proxy-authorization",
            "te",
            "trailers",
            "transfer-encoding",
            "upgrade",
            "host",
        }
        headers = {
            k: v
            for k, v in self.headers.items()
            if k.lower() not in hop_by_hop
        }
        headers["Host"] = self.idrac_host
        headers["Connection"] = "close"

        try:
            status, resp_headers, data = self._upstream(
                self.command, path, headers, body
            )
        except Exception as exc:
            self.send_error(502, f"Upstream iDRAC error: {exc}")
            return

        content_type = resp_headers.get("Content-Type", "")
        if "content-length" in {k.lower() for k in resp_headers}:
            resp_headers.pop("Content-Length", None)
            resp_headers.pop("content-length", None)
        data = self._rewrite_body(data, content_type)
        resp_headers["Content-Length"] = str(len(data))

        self.send_response(status)
        for key, value in resp_headers.items():
            if key.lower() == "location":
                value = value.replace(
                    f"https://{self.idrac_host}", f"http://127.0.0.1:{self.server.server_port}"
                )
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        self._proxy()

    def do_POST(self) -> None:
        self._proxy()

    def do_PUT(self) -> None:
        self._proxy()

    def do_DELETE(self) -> None:
        self._proxy()

    def do_HEAD(self) -> None:
        self._proxy()


def run_proxy(
    idrac_host: str,
    idrac_port: int,
    listen_port: int,
    bind_host: str = "127.0.0.1",
) -> None:
    ctx = legacy_ssl_context()
    # Never default to all interfaces — lab-gateway exposes via Tunnel/SSH only.
    bind = (bind_host or "127.0.0.1").strip() or "127.0.0.1"
    if bind in ("0.0.0.0", "::", "[::]"):
        raise ValueError(
            f"Refusing to bind proxy to {bind}; use 127.0.0.1 (or a Tailscale IP)"
        )

    handler = type(
        "Handler",
        (IDRACProxyHandler,),
        {
            "idrac_host": idrac_host,
            "idrac_port": idrac_port,
            "ssl_context": ctx,
        },
    )

    server = ThreadingHTTPServer((bind, listen_port), handler)
    server.daemon_threads = True
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping proxy.")
    finally:
        server.server_close()
