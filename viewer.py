"""iDRAC 6 virtual console — download viewer.jnlp or launch KVM jar directly."""

from __future__ import annotations

import http.client
import os
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path
from typing import Optional
from urllib.parse import quote

from proxy import legacy_ssl_context

MAC_KVM_IO_CANDIDATES = (
    "avctKVMIOMac64.jar",
    "avctKVMIOMac.jar",
    "avctKVMIO.jar",
)
MAC_VM_CANDIDATES = (
    "avctVMMac64.jar",
    "avctVMMac.jar",
    "avctVM.jar",
)
MAC_VM_API_CANDIDATES = (
    "avctVMAPI_DLLMac64.jar",
    "avctVMAPI_DLLMac.jar",
    "avctVMAPI_DLL.jar",
)


class IDRACClient:
    def __init__(self, host: str, port: int = 443, timeout: int = 120) -> None:
        self.host = host
        self.port = port
        self.timeout = timeout
        self.ctx = legacy_ssl_context()
        self.cookie: Optional[str] = None

    def _request(
        self,
        method: str,
        path: str,
        body: bytes | None = None,
        headers: dict[str, str] | None = None,
    ) -> tuple[int, dict[str, str], bytes]:
        hdrs = {"Host": self.host, "Connection": "close"}
        if headers:
            hdrs.update(headers)
        if self.cookie:
            hdrs["Cookie"] = self.cookie

        conn = http.client.HTTPSConnection(
            self.host, self.port, context=self.ctx, timeout=self.timeout
        )
        try:
            conn.request(method, path, body=body, headers=hdrs)
            resp = conn.getresponse()
            data = resp.read()
            out_headers = {k: v for k, v in resp.getheaders()}
            for key, value in resp.getheaders():
                if key.lower() == "set-cookie" and "-http-session-" in value:
                    self.cookie = value.split(";", 1)[0]
            return resp.status, out_headers, data
        finally:
            conn.close()

    def login(self, user: str, password: str, console: bool = True) -> None:
        path = "/data/login?console" if console else "/data/login"
        body = f"user={quote(user, safe='')}&password={quote(password, safe='')}".encode()
        status, _, data = self._request(
            "POST",
            path,
            body=body,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
        )
        text = data.decode("utf-8", errors="replace")
        if status != 200 or "<authResult>1</authResult>" not in text:
            raise RuntimeError(f"iDRAC login failed ({status}): {text[:300]}")

        # Warm up session — some firmware builds require a follow-up page hit.
        self._request("GET", "/index.html")
        self._request("GET", "/session?aimGetIntProp=scl_int_enabled")

    def download(self, path: str) -> bytes:
        status, headers, data = self._request("GET", path)
        ctype = headers.get("Content-Type", "")
        if status != 200:
            raise RuntimeError(f"GET {path} -> HTTP {status}")
        if "html" in ctype.lower() and b"<jnlp" not in data.lower():
            raise RuntimeError(f"GET {path} returned HTML, not JNLP/binary")
        return data

    def fetch_jnlp(self) -> bytes:
        paths = (
            "/data?get=viewer.jnlp",
            "/data?file=viewer.jnlp",
            "/viewer.jnlp",
        )
        last_err: Exception | None = None
        for path in paths:
            try:
                data = self.download(path)
                if b"<jnlp" in data.lower() or b"<?xml" in data.lower():
                    return data
            except Exception as exc:
                last_err = exc
        raise RuntimeError(
            "Could not download viewer.jnlp (need Virtual Console privilege on this user). "
            f"Last error: {last_err}"
        )


def default_cache_dir(host: str) -> Path:
    base = Path.home() / ".cache" / "idrac6-bridge" / host.replace(":", "_")
    base.mkdir(parents=True, exist_ok=True)
    return base


def bundled_jdk_dir() -> Path:
    return Path.home() / ".cache" / "idrac6-bridge" / "jdk-11"


def bundled_jdk_x64_dir() -> Path:
    return Path.home() / ".cache" / "idrac6-bridge" / "jdk-8-x64"


def _java_candidates() -> list[Path]:
    candidates: list[Path] = []
    java_home = os.environ.get("JAVA_HOME")
    if java_home:
        candidates.append(Path(java_home) / "bin" / "java")

    bundled = bundled_jdk_dir()
    candidates.append(bundled / "bin" / "java")
    candidates.extend(bundled.glob("**/bin/java"))

    for pattern in (
        "/Library/Java/JavaVirtualMachines/temurin-8.jdk/Contents/Home/bin/java",
        "/Library/Java/JavaVirtualMachines/temurin-11.jdk/Contents/Home/bin/java",
        "/opt/homebrew/opt/openjdk@11/bin/java",
        "/usr/local/opt/openjdk@11/bin/java",
    ):
        candidates.append(Path(pattern))

    which_java = shutil.which("java")
    if which_java:
        candidates.append(Path(which_java))

    seen: set[str] = set()
    unique: list[Path] = []
    for path in candidates:
        key = str(path)
        if key not in seen:
            seen.add(key)
            unique.append(path)
    return unique


def _java_works(java_path: Path) -> bool:
    if not java_path.is_file():
        return False
    # macOS ships /usr/bin/java as a stub that opens a download prompt.
    if java_path.resolve() == Path("/usr/bin/java"):
        return False
    try:
        proc = subprocess.run(
            [str(java_path), "-version"],
            capture_output=True,
            timeout=15,
        )
        return proc.returncode == 0 and b"version" in (proc.stderr + proc.stdout).lower()
    except (subprocess.SubprocessError, OSError):
        return False


def _native_lib_arch(path: Path) -> Optional[str]:
    try:
        proc = subprocess.run(
            ["file", "-b", str(path)],
            capture_output=True,
            text=True,
            timeout=5,
        )
        out = proc.stdout.lower()
        if "x86_64" in out or "i386" in out:
            return "x86_64"
        if "arm64" in out or "aarch64" in out:
            return "arm64"
    except (subprocess.SubprocessError, OSError):
        pass
    return None


def native_libs_need_rosetta(lib_dir: Path) -> bool:
    import platform

    if platform.machine() != "arm64":
        return False
    for lib in lib_dir.glob("*"):
        if lib.suffix in (".jnilib", ".dylib", ".so"):
            if _native_lib_arch(lib) == "x86_64":
                return True
    return False


def bootstrap_jdk_x64() -> Path:
    """Download x64 Temurin 8 for Apple Silicon + iDRAC 6 Intel-only KVM libs."""
    import tarfile
    import urllib.request

    dest = bundled_jdk_x64_dir()
    for candidate in [dest / "bin" / "java", *dest.glob("**/bin/java")]:
        if _java_works(candidate):
            return candidate

    url = (
        "https://api.adoptium.net/v3/binary/latest/8/ga/mac/x64/"
        "jdk/hotspot/normal/eclipse"
    )
    print("Downloading x64 Temurin 8 for Rosetta (iDRAC KVM needs Java 8 + Intel libs) ...")
    dest.parent.mkdir(parents=True, exist_ok=True)
    archive = dest.parent / "temurin8-x64.tar.gz"
    req = urllib.request.Request(url, headers={"User-Agent": "idrac6-bridge/1.0"})
    with urllib.request.urlopen(req) as resp, open(archive, "wb") as out:
        shutil.copyfileobj(resp, out)
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True)
    with tarfile.open(archive) as tf:
        tf.extractall(dest)
    try:
        archive.unlink()
    except OSError:
        pass

    for candidate in [dest / "bin" / "java", *dest.glob("**/bin/java")]:
        if _java_works(candidate):
            print(f"x64 JDK ready at {candidate}")
            return candidate
    raise RuntimeError("Downloaded x64 JDK but java binary is missing or broken.")


def find_java_for_kvm(lib_dir: Path) -> tuple[list[str], str]:
    """Return ([optional arch prefix], java path) for launching KVM."""
    if native_libs_need_rosetta(lib_dir):
        java = str(bootstrap_jdk_x64())
        return (["arch", "-x86_64"], java)
    return ([], find_java())


def bootstrap_jdk() -> Path:
    """Download portable Temurin 11 into ~/.cache (no sudo)."""
    import platform
    import tarfile
    import urllib.request

    dest = bundled_jdk_dir()
    for candidate in [dest / "bin" / "java", *dest.glob("**/bin/java")]:
        if _java_works(candidate):
            print(f"JDK already present at {candidate}")
            return candidate

    arch = platform.machine()
    if arch == "arm64":
        url = (
            "https://api.adoptium.net/v3/binary/latest/11/ga/mac/aarch64/"
            "jdk/hotspot/normal/eclipse"
        )
    else:
        url = (
            "https://api.adoptium.net/v3/binary/latest/11/ga/mac/x64/"
            "jdk/hotspot/normal/eclipse"
        )

    print("Downloading portable Temurin 11 JDK (one-time, no password needed) ...")
    dest.parent.mkdir(parents=True, exist_ok=True)
    archive = dest.parent / "temurin11.tar.gz"
    req = urllib.request.Request(url, headers={"User-Agent": "idrac6-bridge/1.0"})
    with urllib.request.urlopen(req) as resp, open(archive, "wb") as out:
        shutil.copyfileobj(resp, out)

    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True)
    with tarfile.open(archive) as tf:
        tf.extractall(dest)
    try:
        archive.unlink()
    except OSError:
        pass

    for candidate in [dest / "bin" / "java", *dest.glob("**/bin/java")]:
        if _java_works(candidate):
            print(f"JDK ready at {candidate}")
            return candidate

    raise RuntimeError("Downloaded JDK but java binary is missing or broken.")


def find_java(bootstrap: bool = True) -> str:
    for candidate in _java_candidates():
        if _java_works(candidate):
            return str(candidate)

    if bootstrap:
        return str(bootstrap_jdk())

    raise RuntimeError(
        "Java not found. Run:\n"
        "  ./idrac6-bridge bootstrap-jdk\n"
        "Or install system-wide:\n"
        "  brew install --cask temurin@8"
    )


def find_javaws() -> Optional[str]:
    for candidate in (
        "/Applications/OpenWebStart.app/Contents/MacOS/OpenWebStart",
        "/Applications/OpenWebStart/OpenWebStart.app/Contents/MacOS/OpenWebStart",
    ):
        if Path(candidate).is_file():
            return candidate
    for name in ("openwebstart",):
        path = shutil.which(name)
        if path and Path(path).resolve() != Path("/usr/bin/javaws"):
            return path
    # /usr/bin/javaws on macOS is a stub — never use it.
    return None


def parse_jnlp(path: Path, idrac_host: str) -> tuple[str, list[str]]:
    """Return (iDRAC host, Main-class argument list) from viewer.jnlp."""
    root = ET.parse(path).getroot()
    ns = {"jnlp": "http://java.sun.com/xml/ns/jnlp"}
    # JNLP 1.0 often has no namespace prefix in the file.
    app = root.find("application-desc") or root.find("jnlp:application-desc", ns)
    if app is None:
        raise RuntimeError("Invalid JNLP: missing application-desc")

    args: list[str] = []
    host = idrac_host
    for arg in app.findall("argument") or app.findall("jnlp:argument", ns):
        text = (arg.text or "").strip()
        if not text:
            continue
        if text.startswith("ip="):
            # Proxy saves 127.0.0.1 — connect to real iDRAC.
            text = f"ip={idrac_host}"
        if text.startswith("helpurl="):
            text = re.sub(
                r"https?://[^/]+",
                f"https://{idrac_host}",
                text,
                count=1,
            )
        args.append(text)

    codebase = root.get("codebase", "")
    m = re.search(r"https?://([^:/]+)", codebase)
    if m and m.group(1) not in ("127.0.0.1", "localhost"):
        host = m.group(1)
    for a in args:
        if a.startswith("ip="):
            host = a.split("=", 1)[1]
    return host, args


def security_props_path() -> Path:
    return Path(__file__).resolve().parent / "idrac6-java.security"


def java_base_args() -> list[str]:
    props = security_props_path()
    return [
        f"-Djava.security.properties={props}",
        "-Djdk.tls.client.protocols=TLSv1,TLSv1.1,TLSv1.2",
        "-Dhttps.protocols=TLSv1,TLSv1.1,TLSv1.2",
        "-Dcom.sun.net.ssl.enableECC=false",
    ]


def download_file(client: IDRACClient, remote: str, dest: Path) -> bool:
    try:
        data = client.download(f"/software/{remote}")
    except Exception:
        return False
    dest.write_bytes(data)
    return True


def extract_native_libs(jar_path: Path, lib_dir: Path) -> None:
    lib_dir.mkdir(parents=True, exist_ok=True)
    native_suffixes = (".jnilib", ".dylib", ".so", ".dll")
    with zipfile.ZipFile(jar_path) as zf:
        for info in zf.infolist():
            name = info.filename
            if not name.lower().endswith(native_suffixes):
                continue
            target = lib_dir / Path(name).name
            target.write_bytes(zf.read(info))
            target.chmod(0o755)


def ensure_kvm_bundle(client: IDRACClient, cache: Path) -> tuple[Path, Path]:
    lib_dir = cache / "lib"
    lib_dir.mkdir(parents=True, exist_ok=True)
    main_jar = cache / "avctKVM.jar"

    if not main_jar.is_file():
        print(f"Downloading avctKVM.jar to {cache} ...")
        if not download_file(client, "avctKVM.jar", main_jar):
            raise RuntimeError("Failed to download /software/avctKVM.jar from iDRAC")

    io_jar = cache / "avctKVMIO-mac.jar"
    have_io = any(lib_dir.glob("libavctKVMIO.*"))
    have_vm = any(lib_dir.glob("libavm*.*"))
    have_vmapi = any(lib_dir.glob("libVMAPI*.*")) or any(
        lib_dir.glob("lib*VMAPI*.*")
    )
    if not have_io:
        for name in MAC_KVM_IO_CANDIDATES:
            print(f"Trying native IO jar: {name} ...")
            if download_file(client, name, io_jar):
                extract_native_libs(io_jar, lib_dir)
                break
    if not have_vmapi:
        for name in MAC_VM_API_CANDIDATES:
            vmapi_jar = cache / name
            print(f"Trying VM API jar (cert/ssl): {name} ...")
            if download_file(client, name, vmapi_jar):
                extract_native_libs(vmapi_jar, lib_dir)
                break
    if not have_vm:
        for name in MAC_VM_CANDIDATES:
            vm_jar = cache / name
            if download_file(client, name, vm_jar):
                extract_native_libs(vm_jar, lib_dir)
                break
    if not any(lib_dir.glob("*")):
        raise RuntimeError(
            "No Mac native KVM libraries found on iDRAC. "
            "Try Serial-over-LAN: ./idrac6-bridge sol"
        )

    return main_jar, lib_dir


def mac_java_gui_args(use_first_thread: bool = False) -> list[str]:
    """macOS GUI flags. XstartOnFirstThread keeps process alive but hides Swing windows."""
    args = ["-Djava.awt.headless=false"]
    if use_first_thread:
        args.insert(0, "-XstartOnFirstThread")
    return args


def explain_kvm_exit(code: int) -> None:
    if code == 0:
        return
    hints = {
        250: (
            "KVM exited — wrong password, expired JNLP tokens, or Mac GUI/thread issue."
        ),
        -6: "KVM crashed (SIGABRT) — common on Apple Silicon without -XstartOnFirstThread.",
    }
    msg = hints.get(code, f"KVM client exited with code {code}.")
    print(f"\n{msg}", file=sys.stderr)
    if code == 250:
        print(
            "Try a fresh viewer.jnlp right after launching Virtual Console in the web UI,\n"
            "or: ./idrac6-bridge console --mode jar",
            file=sys.stderr,
        )


def launch_jar_args(
    host: str,
    main_jar: Path,
    lib_dir: Path,
    kvm_args: list[str],
) -> int:
    import platform

    prefix, java = find_java_for_kvm(lib_dir)
    if prefix:
        print("Using Rosetta (iDRAC 6 KVM libraries are Intel-only on Apple Silicon).")
    # Ensure args that help Mac / reconnect (JNLP omits some of these).
    merged = list(kvm_args)
    keys = {a.split("=", 1)[0] for a in merged if "=" in a}
    if "vmprivilege" not in keys:
        merged.append("vmprivilege=true")
    if "reconnect" not in keys:
        merged.append("reconnect=2")

    on_mac = platform.system() == "Darwin"
    # Apple Silicon: without -XstartOnFirstThread the old Swing client SIGABRTs;
    # with it the process runs but windows stay at 0 — try both, prefer visible window.
    for use_first in ([False, True] if on_mac else [False]):
        cmd = [
            *prefix,
            java,
            *mac_java_gui_args(use_first_thread=use_first),
            *java_base_args(),
            "-cp",
            str(main_jar),
        ]
        if any(lib_dir.glob("*")):
            cmd.append(f"-Djava.library.path={lib_dir}")
        cmd.append("com.avocent.idrac.kvm.Main")
        cmd.extend(merged)
        label = "with -XstartOnFirstThread" if use_first else "standard AWT"
        print(f"Launching virtual console ({label}) ...")
        print("Look in Dock for 'java' — Cmd+Tab if you don't see a window.")
        code = subprocess.call(cmd)
        if code in (0, -6) and on_mac and not use_first:
            print("Retrying with alternate Mac GUI mode ...", file=sys.stderr)
            continue
        explain_kvm_exit(code if code >= 0 else 250)
        return code if code >= 0 else 250
    return 250


def launch_jar(
    host: str,
    user: str,
    password: str,
    cache: Path,
    client: IDRACClient,
) -> int:
    main_jar, lib_dir = ensure_kvm_bundle(client, cache)
    help_url = f"https://{host}:443/help/contents.html"
    kvm_args = [
        f"ip={host}",
        "kmport=5900",
        "vport=5900",
        f"user={user}",
        f"passwd={password}",
        "apcp=1",
        "version=2",
        "vmprivilege=true",
        f"helpurl={help_url}",
    ]
    return launch_jar_args(host, main_jar, lib_dir, kvm_args)


def patch_jnlp(jnlp: bytes, host: str) -> bytes:
    text = jnlp.decode("utf-8", errors="replace")
    # Keep iDRAC IP in codebase so jars download from the controller; Java uses idrac6-java.security.
    text = text.replace("https://127.0.0.1", f"https://{host}")
    return text.encode("utf-8")


def launch_jnlp_file(jnlp_path: Path, idrac_host: str | None = None) -> int:
    host = idrac_host or os.environ.get("IDRAC_HOST", "")
    cache = default_cache_dir(host)
    client = IDRACClient(host)

    # Prefer direct java launch (no OpenWebStart / javaws needed).
    try:
        _, kvm_args = parse_jnlp(jnlp_path, host)
        print(f"Launching from {jnlp_path.name} (session tokens from JNLP) ...")
        main_jar, lib_dir = ensure_kvm_bundle(client, cache)
        return launch_jar_args(host, main_jar, lib_dir, kvm_args)
    except Exception as exc:
        print(f"Direct launch failed ({exc}); trying OpenWebStart ...", file=sys.stderr)

    javaws = find_javaws()
    if not javaws:
        raise RuntimeError(
            "Could not launch JNLP. Install OpenWebStart or use:\n"
            "  ./idrac6-bridge console --mode jar"
        )
    prefix, java = find_java_for_kvm(cache / "lib")
    env = os.environ.copy()
    env["JAVA_HOME"] = str(Path(java).resolve().parent.parent)
    props = security_props_path()
    env["JAVA_TOOL_OPTIONS"] = (
        f"-Djava.security.properties={props} "
        "-Djdk.tls.client.protocols=TLSv1,TLSv1.1,TLSv1.2 "
        "-Dhttps.protocols=TLSv1,TLSv1.1,TLSv1.2"
    )
    print(f"Opening {jnlp_path} with {javaws} ...")
    cmd = [*prefix, javaws, str(jnlp_path)] if prefix else [javaws, str(jnlp_path)]
    return subprocess.call(cmd, env=env)


def cmd_console(
    host: str,
    user: str,
    password: str,
    mode: str,
    cache_dir: Path | None,
    save_jnlp: Path | None,
) -> int:
    cache = cache_dir or default_cache_dir(host)
    client = IDRACClient(host)

    if mode == "jar":
        return launch_jar(host, user, password, cache, client)

    print(f"Logging in to iDRAC at {host} ...")
    client.login(user, password, console=True)

    if mode in ("jnlp", "auto"):
        try:
            jnlp = client.fetch_jnlp()
            jnlp = patch_jnlp(jnlp, host)
            out = save_jnlp or (cache / "viewer.jnlp")
            out.write_bytes(jnlp)
            print(f"Saved {out}")
            if mode == "jnlp" or mode == "auto":
                return launch_jnlp_file(out)
        except RuntimeError as exc:
            if mode == "jnlp":
                print(str(exc), file=sys.stderr)
                return 1
            print(f"JNLP unavailable ({exc}); falling back to direct jar launch ...")

    return launch_jar(host, user, password, cache, client)
