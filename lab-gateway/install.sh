#!/usr/bin/env bash
# Bootstrap Raspberry Pi / Debian as lab-gateway:
#   Tailscale subnet router + cloudflared + iDRAC 6 bridge proxy
#
# Usage (on the Pi, as a sudo-capable user):
#   sudo ./install.sh
#   # or with a filled env file:
#   sudo LAB_GATEWAY_ENV=/etc/lab-gateway/env ./install.sh
#
# Safe to re-run (idempotent where practical).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${LAB_GATEWAY_ENV:-/etc/lab-gateway/env}"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

if [[ ! -f "${ENV_FILE}" ]]; then
  mkdir -p /etc/lab-gateway
  cp "${SCRIPT_DIR}/env.example" "${ENV_FILE}"
  chmod 600 "${ENV_FILE}"
  echo "Created ${ENV_FILE} from env.example — edit IDRAC_PASS / LAB_CIDR / CF_* then re-run." >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a && source "${ENV_FILE}" && set +a

HOSTNAME_SET="${LAB_GATEWAY_HOSTNAME:-lab-gateway}"
BRIDGE_DIR="${BRIDGE_DIR:-/opt/dell-idrac6-bridge}"
IDRAC_HOST="${IDRAC_HOST:?IDRAC_HOST required}"
IDRAC_USER="${IDRAC_USER:-root}"
IDRAC_PASS="${IDRAC_PASS:?IDRAC_PASS required}"
IDRAC_PORT="${IDRAC_PORT:-443}"
IDRAC_PROXY_PORT="${IDRAC_PROXY_PORT:-8443}"
IDRAC_PROXY_BIND="${IDRAC_PROXY_BIND:-127.0.0.1}"
LAB_CIDR="${LAB_CIDR:?LAB_CIDR required}"
RUN_USER="${SUDO_USER:-${RUN_USER:-pi}}"

echo "==> Hostname ${HOSTNAME_SET}"
hostnamectl set-hostname "${HOSTNAME_SET}" || true
if grep -qE '^127\.0\.1\.1' /etc/hosts; then
  sed -i "s/^127\\.0\\.1\\.1.*/127.0.1.1\t${HOSTNAME_SET}/" /etc/hosts
else
  echo -e "127.0.1.1\t${HOSTNAME_SET}" >> /etc/hosts
fi

echo "==> Packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y \
  curl ca-certificates gnupg lsb-release \
  git python3 ipmitool \
  apt-transport-https

if ! command -v docker >/dev/null 2>&1; then
  echo "==> Docker"
  curl -fsSL https://get.docker.com | sh
  usermod -aG docker "${RUN_USER}" || true
  systemctl enable --now docker
fi

if ! command -v tailscale >/dev/null 2>&1; then
  echo "==> Tailscale"
  curl -fsSL https://tailscale.com/install.sh | sh
fi

if ! command -v cloudflared >/dev/null 2>&1; then
  echo "==> cloudflared"
  ARCH="$(dpkg --print-architecture)"
  case "${ARCH}" in
    arm64|amd64) ;;
    *) echo "Unsupported arch for cloudflared package: ${ARCH}" >&2; exit 1 ;;
  esac
  curl -fsSL -o /tmp/cloudflared.deb \
    "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${ARCH}.deb"
  dpkg -i /tmp/cloudflared.deb
  rm -f /tmp/cloudflared.deb
fi

echo "==> Bridge checkout at ${BRIDGE_DIR}"
if [[ -d "${BRIDGE_DIR}/.git" ]]; then
  git -C "${BRIDGE_DIR}" pull --ff-only || true
elif [[ "${REPO_ROOT}" == "${BRIDGE_DIR}" ]]; then
  :
else
  # Prefer local copy if install.sh is run from a cloned repo
  if [[ -f "${REPO_ROOT}/idrac6-bridge" ]]; then
    mkdir -p "$(dirname "${BRIDGE_DIR}")"
    if [[ "${REPO_ROOT}" != "${BRIDGE_DIR}" ]]; then
      rm -rf "${BRIDGE_DIR}"
      cp -a "${REPO_ROOT}" "${BRIDGE_DIR}"
    fi
  else
    git clone https://github.com/BadBraddA1/dell-idrac6-bridge.git "${BRIDGE_DIR}"
  fi
fi
chmod +x "${BRIDGE_DIR}/idrac6-bridge" "${BRIDGE_DIR}/fix-sol.sh" || true
chmod +x "${BRIDGE_DIR}/lab-gateway/"*.sh \
  "${BRIDGE_DIR}/lab-gateway/tailscale/"*.sh \
  "${BRIDGE_DIR}/lab-gateway/cloudflared/"*.sh \
  "${BRIDGE_DIR}/lab-gateway/scripts/"*.sh 2>/dev/null || true

echo "==> iDRAC env for user ${RUN_USER}"
USER_HOME="$(getent passwd "${RUN_USER}" | cut -d: -f6)"
mkdir -p "${USER_HOME}/.config/idrac6-bridge"
cat > "${USER_HOME}/.config/idrac6-bridge/env" <<EOF
IDRAC_HOST=${IDRAC_HOST}
IDRAC_USER=${IDRAC_USER}
IDRAC_PASS=${IDRAC_PASS}
IDRAC_PORT=${IDRAC_PORT}
IDRAC_PROXY_PORT=${IDRAC_PROXY_PORT}
IDRAC_PROXY_BIND=${IDRAC_PROXY_BIND}
EOF
chmod 600 "${USER_HOME}/.config/idrac6-bridge/env"
chown -R "${RUN_USER}:${RUN_USER}" "${USER_HOME}/.config/idrac6-bridge"

# Root also needs the env for systemd (runs as root or dedicated user)
mkdir -p /root/.config/idrac6-bridge
cp "${USER_HOME}/.config/idrac6-bridge/env" /root/.config/idrac6-bridge/env
chmod 600 /root/.config/idrac6-bridge/env

echo "==> systemd units"
install -m 644 "${SCRIPT_DIR}/systemd/idrac6-proxy.service" /etc/systemd/system/idrac6-proxy.service
install -m 644 "${SCRIPT_DIR}/systemd/idrac6-kvm.service" /etc/systemd/system/idrac6-kvm.service
# Substitute install path
sed -i "s|/opt/dell-idrac6-bridge|${BRIDGE_DIR}|g" /etc/systemd/system/idrac6-proxy.service
sed -i "s|/opt/dell-idrac6-bridge|${BRIDGE_DIR}|g" /etc/systemd/system/idrac6-kvm.service
systemctl daemon-reload
systemctl enable --now idrac6-proxy.service
systemctl disable idrac6-kvm.service 2>/dev/null || true

echo "==> IP forwarding (subnet router)"
cat >/etc/sysctl.d/99-lab-gateway-tailscale.conf <<'EOF'
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
EOF
sysctl --system >/dev/null

echo
echo "Base install complete."
echo "Next:"
echo "  1) Reserve a static DHCP lease for this Pi on the UDM"
echo "  2) sudo ${BRIDGE_DIR}/lab-gateway/tailscale/setup-subnet-router.sh"
echo "  3) sudo ${BRIDGE_DIR}/lab-gateway/cloudflared/setup-tunnel.sh"
echo "  4) ${BRIDGE_DIR}/lab-gateway/scripts/verify.sh"
echo "  5) Read ${BRIDGE_DIR}/lab-gateway/RECOVERY.md"
