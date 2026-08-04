#!/usr/bin/env bash
# Install / configure Cloudflare Tunnel → http://127.0.0.1:8443 (iDRAC proxy).
#
# Two modes (pick one):
#   A) Token (simplest): set CF_TUNNEL_TOKEN in /etc/lab-gateway/env
#      (Zero Trust → Networks → Tunnels → Create → Debian → copy token)
#   B) Login + named tunnel: run interactively with cloudflared tunnel login
#
# Always put Cloudflare Access in front of CF_IDRAC_HOSTNAME before going live.
set -euo pipefail

ENV_FILE="${LAB_GATEWAY_ENV:-/etc/lab-gateway/env}"
if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi
if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing ${ENV_FILE}" >&2
  exit 1
fi
# shellcheck disable=SC1090
set -a && source "${ENV_FILE}" && set +a

CF_IDRAC_HOSTNAME="${CF_IDRAC_HOSTNAME:?Set CF_IDRAC_HOSTNAME (e.g. idrac.example.com)}"
IDRAC_PROXY_PORT="${IDRAC_PROXY_PORT:-8443}"
CF_TUNNEL_NAME="${CF_TUNNEL_NAME:-lab-gateway}"

mkdir -p /etc/cloudflared

if [[ -n "${CF_TUNNEL_TOKEN:-}" ]]; then
  echo "==> Installing cloudflared service from tunnel token"
  cloudflared service install "${CF_TUNNEL_TOKEN}"
  systemctl enable --now cloudflared
  systemctl --no-pager --full status cloudflared || true
  cat <<EOF

Token-based tunnel installed.

In Zero Trust → Networks → Tunnels → ${CF_TUNNEL_NAME} → Public Hostname, add:
  Subdomain/domain matching: ${CF_IDRAC_HOSTNAME}
  Service: http://127.0.0.1:${IDRAC_PROXY_PORT}

Then Zero Trust → Access → Applications → Add:
  Application type: Self-hosted
  Domain: ${CF_IDRAC_HOSTNAME}
  Policy: allow your email / IdP only

EOF
  exit 0
fi

if ! cloudflared tunnel list 2>/dev/null | grep -q .; then
  echo "No CF_TUNNEL_TOKEN set and no existing tunnels."
  echo "Either:"
  echo "  1) Set CF_TUNNEL_TOKEN in ${ENV_FILE} and re-run, or"
  echo "  2) Run: cloudflared tunnel login"
  echo "     then: cloudflared tunnel create ${CF_TUNNEL_NAME}"
  echo "     then set CF_TUNNEL_ID in ${ENV_FILE} and re-run."
  exit 1
fi

CF_TUNNEL_ID="${CF_TUNNEL_ID:-}"
if [[ -z "${CF_TUNNEL_ID}" ]]; then
  CF_TUNNEL_ID="$(cloudflared tunnel list | awk -v n="${CF_TUNNEL_NAME}" '$2==n {print $1; exit}')"
fi
if [[ -z "${CF_TUNNEL_ID}" ]]; then
  echo "Creating tunnel ${CF_TUNNEL_NAME}..."
  cloudflared tunnel create "${CF_TUNNEL_NAME}"
  CF_TUNNEL_ID="$(cloudflared tunnel list | awk -v n="${CF_TUNNEL_NAME}" '$2==n {print $1; exit}')"
fi

CRED="/root/.cloudflared/${CF_TUNNEL_ID}.json"
if [[ ! -f "${CRED}" ]]; then
  CRED="/etc/cloudflared/${CF_TUNNEL_ID}.json"
fi
if [[ ! -f "${CRED}" ]]; then
  # common path after tunnel create
  CRED="$(find /root/.cloudflared /home/*/.cloudflared /etc/cloudflared -name "${CF_TUNNEL_ID}.json" 2>/dev/null | head -1 || true)"
fi
if [[ -z "${CRED}" || ! -f "${CRED}" ]]; then
  echo "Could not find credentials JSON for tunnel ${CF_TUNNEL_ID}" >&2
  exit 1
fi

install -m 600 "${CRED}" "/etc/cloudflared/${CF_TUNNEL_ID}.json"

cat >/etc/cloudflared/config.yml <<EOF
tunnel: ${CF_TUNNEL_ID}
credentials-file: /etc/cloudflared/${CF_TUNNEL_ID}.json

ingress:
  - hostname: ${CF_IDRAC_HOSTNAME}
    service: http://127.0.0.1:${IDRAC_PROXY_PORT}
  - service: http_status:404
EOF
chmod 600 /etc/cloudflared/config.yml

echo "==> DNS route for ${CF_IDRAC_HOSTNAME}"
cloudflared tunnel route dns "${CF_TUNNEL_NAME}" "${CF_IDRAC_HOSTNAME}" || \
  cloudflared tunnel route dns "${CF_TUNNEL_ID}" "${CF_IDRAC_HOSTNAME}" || true

echo "==> Installing systemd service"
cloudflared service install || true
# Ensure unit uses /etc/cloudflared/config.yml
systemctl enable cloudflared
systemctl restart cloudflared
systemctl --no-pager --full status cloudflared || true

cat <<EOF

Tunnel config written. Finish Access:

  Zero Trust → Access → Applications → Add self-hosted app
  Domain: ${CF_IDRAC_HOSTNAME}
  Policy: allow only your identities

Test (after Access):
  curl -I https://${CF_IDRAC_HOSTNAME}

Do NOT expose Proxmox or raw iDRAC IP through this tunnel without Access.

EOF
