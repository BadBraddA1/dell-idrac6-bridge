#!/usr/bin/env bash
# Advertise lab LAN into the tailnet as a subnet router.
# Requires: Tailscale installed; reusable auth key in /etc/lab-gateway/env (TS_AUTHKEY)
# Then approve routes + disable key expiry in https://login.tailscale.com/admin/machines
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

LAB_CIDR="${LAB_CIDR:?Set LAB_CIDR in ${ENV_FILE}}"
TS_HOSTNAME="${TS_HOSTNAME:-lab-gateway}"
ROUTES="${LAB_CIDR}"
if [[ -n "${LAB_CIDRS_EXTRA:-}" ]]; then
  ROUTES="${LAB_CIDR},${LAB_CIDRS_EXTRA}"
fi

sysctl -w net.ipv4.ip_forward=1 >/dev/null
sysctl -w net.ipv6.conf.all.forwarding=1 >/dev/null || true

ARGS=(
  up
  --hostname="${TS_HOSTNAME}"
  --advertise-routes="${ROUTES}"
  --snat-subnet-routes=false
  --accept-dns=false
  --accept-routes=false
)

if [[ -n "${TS_AUTHKEY:-}" ]]; then
  ARGS+=(--auth-key="${TS_AUTHKEY}")
fi

if [[ -n "${TS_TAG:-}" ]]; then
  # Requires ACL tagOwners to allow this node to self-assign the tag
  ARGS+=(--advertise-tags="${TS_TAG}")
fi

echo "Running: tailscale ${ARGS[*]//${TS_AUTHKEY:-}/tskey-***}"
tailscale "${ARGS[@]}"

echo
echo "Tailscale status:"
tailscale status
echo
echo "Advertised routes:"
tailscale status --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin)
self=d.get("Self") or {}
print("  hostname:", self.get("HostName"))
print("  addrs:", self.get("TailscaleIPs"))
print("  primaryRoutes:", (self.get("PrimaryRoutes") or self.get("AllowedIPs")))
' 2>/dev/null || true

cat <<EOF

Manual Tailscale admin steps (required):
  1. Open https://login.tailscale.com/admin/machines
  2. Find "${TS_HOSTNAME}" → Edit route settings → enable ${ROUTES}
  3. Disable key expiry on this machine
  4. ACLs: allow your user/devices → tag:lab-gateway (and subnet ${LAB_CIDR})

Suggested ACL snippets (merge into your policy):

  "tagOwners": {
    "tag:lab-gateway": ["autogroup:admin"]
  },
  "autoApprovers": {
    "routes": {
      "${LAB_CIDR}": ["tag:lab-gateway"]
    }
  }

EOF
