#!/usr/bin/env bash
# Local + remote health checks for lab-gateway.
# Run on the Pi (LAN) first; from offsite use Tailscale-connected laptop.
set -euo pipefail

ENV_FILE="${LAB_GATEWAY_ENV:-/etc/lab-gateway/env}"
if [[ -f "${ENV_FILE}" ]]; then
  # shellcheck disable=SC1090
  set -a && source "${ENV_FILE}" && set +a
fi

IDRAC_HOST="${IDRAC_HOST:-192.168.1.120}"
IDRAC_PROXY_PORT="${IDRAC_PROXY_PORT:-8443}"
LAB_CIDR="${LAB_CIDR:-192.168.1.0/24}"
BRIDGE_DIR="${BRIDGE_DIR:-/opt/dell-idrac6-bridge}"
CF_IDRAC_HOSTNAME="${CF_IDRAC_HOSTNAME:-}"
FAIL=0

ok() { echo "  OK  $*"; }
bad() { echo "  FAIL $*"; FAIL=1; }

echo "==> iDRAC proxy (localhost:${IDRAC_PROXY_PORT})"
if curl -fsS -o /dev/null -m 5 "http://127.0.0.1:${IDRAC_PROXY_PORT}/"; then
  ok "proxy responds"
else
  bad "proxy not responding — systemctl status idrac6-proxy"
fi

echo "==> iDRAC host reachability (${IDRAC_HOST})"
if ping -c1 -W2 "${IDRAC_HOST}" >/dev/null 2>&1; then
  ok "ping ${IDRAC_HOST}"
else
  bad "cannot ping ${IDRAC_HOST}"
fi

if [[ -x "${BRIDGE_DIR}/idrac6-bridge" ]]; then
  echo "==> IPMI power status"
  if "${BRIDGE_DIR}/idrac6-bridge" power status; then
    ok "ipmi power status"
  else
    bad "ipmi failed — enable IPMI over LAN on iDRAC"
  fi
  echo "==> Legacy TLS"
  if "${BRIDGE_DIR}/idrac6-bridge" test-tls; then
    ok "TLS handshake"
  else
    bad "TLS handshake to iDRAC"
  fi
fi

echo "==> Tailscale"
if command -v tailscale >/dev/null 2>&1; then
  if tailscale status >/dev/null 2>&1; then
    ok "tailscale up"
    if tailscale status --json 2>/dev/null | grep -q "${LAB_CIDR%/*}" || \
       tailscale status 2>/dev/null | grep -qi route; then
      ok "check admin console that ${LAB_CIDR} is approved"
    else
      echo "  NOTE approve subnet ${LAB_CIDR} in Tailscale admin if not already"
    fi
  else
    bad "tailscale not connected — run lab-gateway/tailscale/setup-subnet-router.sh"
  fi
else
  bad "tailscale not installed"
fi

echo "==> cloudflared"
if systemctl is-active --quiet cloudflared 2>/dev/null; then
  ok "cloudflared active"
elif command -v cloudflared >/dev/null 2>&1; then
  echo "  NOTE cloudflared installed but service not active"
else
  bad "cloudflared missing"
fi

if [[ -n "${CF_IDRAC_HOSTNAME}" ]]; then
  echo "==> Cloudflare hostname ${CF_IDRAC_HOSTNAME}"
  CODE="$(curl -sS -o /dev/null -w '%{http_code}' -m 15 "https://${CF_IDRAC_HOSTNAME}/" || echo err)"
  # 302/401/403 often means Access gate is working
  case "${CODE}" in
    200|301|302|401|403) ok "https://${CF_IDRAC_HOSTNAME} → HTTP ${CODE}" ;;
    *) bad "https://${CF_IDRAC_HOSTNAME} → ${CODE}" ;;
  esac
fi

echo
if [[ "${FAIL}" -eq 0 ]]; then
  echo "All checks passed (or Access-gated as expected)."
else
  echo "Some checks failed (${FAIL}). See lab-gateway/RECOVERY.md"
  exit 1
fi

cat <<EOF

Offsite failure drill (from phone/laptop on Tailscale):
  1. ping a lab LAN IP (e.g. Proxmox) via subnet route
  2. open http://lab-gateway:8443 via SSH tunnel, or https://${CF_IDRAC_HOSTNAME:-idrac.example.com}
  3. stop Tailscale on Proxmox (or power it off if safe) — Pi path must still work
  4. ssh to lab-gateway; idrac6-bridge power status

EOF
