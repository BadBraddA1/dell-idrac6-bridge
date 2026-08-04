# Lab gateway (Pi backup path)

Always-on Raspberry Pi on the **same LAN as Proxmox / iDRAC** that keeps remote access alive when the Proxmox Tailscale node is down.

Stack:

1. **Tailscale subnet router** — advertise lab CIDR(s)
2. **Cloudflare Tunnel** — `idrac.<domain>` → local iDRAC proxy (Access required)
3. **iDRAC 6 bridge** — legacy TLS web proxy + IPMI (`idrac6-proxy.service`)

Leave the UDM stock. Do not put this only on Proxmox.

## Quick start

```bash
sudo mkdir -p /etc/lab-gateway
sudo cp env.example /etc/lab-gateway/env
sudo chmod 600 /etc/lab-gateway/env
# edit: IDRAC_*, LAB_CIDR, CF_IDRAC_HOSTNAME, TS_AUTHKEY and/or CF_TUNNEL_TOKEN
sudo ./install.sh
sudo ./tailscale/setup-subnet-router.sh
sudo ./cloudflared/setup-tunnel.sh
./scripts/verify.sh
```

Full recovery / offsite steps: [RECOVERY.md](./RECOVERY.md)

## Layout

| Path | Role |
|------|------|
| `install.sh` | Packages, Docker, Tailscale, cloudflared, bridge, systemd |
| `env.example` | Template for `/etc/lab-gateway/env` |
| `systemd/idrac6-proxy.service` | Always-on localhost proxy |
| `systemd/idrac6-kvm.service` | On-demand Docker KVM (not enabled at boot) |
| `tailscale/setup-subnet-router.sh` | Advertise `LAB_CIDR` |
| `cloudflared/setup-tunnel.sh` | Token or named tunnel → `:8443` |
| `scripts/verify.sh` | Health checks + failure-drill reminder |

## Security defaults

- Proxy binds **127.0.0.1 only** (never LAN `0.0.0.0`)
- Cloudflare hostname must sit behind **Access**
- Prefer Tailscale day-to-day; Cloudflare is the alternate path
