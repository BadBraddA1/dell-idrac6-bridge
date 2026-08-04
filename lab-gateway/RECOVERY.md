# Lab gateway recovery

Short ops note for when Proxmox (or its Tailscale node) is down and you need the lab / iDRAC.

## What this Pi is

Hostname: `lab-gateway` (MagicDNS: `lab-gateway` on your tailnet)

Always-on services:

| Service | Purpose |
|---------|---------|
| Tailscale subnet router | Advertise `LAB_CIDR` (default `192.168.1.0/24`) so offsite devices reach lab LAN IPs |
| `idrac6-proxy.service` | Legacy TLS proxy → iDRAC web UI on `http://127.0.0.1:8443` |
| `cloudflared` | Public hostname → that proxy, **behind Cloudflare Access** |
| `idrac6-kvm.service` | Optional Docker noVNC KVM — **manual start only** |

Not on the UDM. Leave UniFi stock.

## First-time install (on the Pi)

```bash
git clone https://github.com/BadBraddA1/dell-idrac6-bridge.git
cd dell-idrac6-bridge/lab-gateway
sudo mkdir -p /etc/lab-gateway
sudo cp env.example /etc/lab-gateway/env
sudo chmod 600 /etc/lab-gateway/env
sudo nano /etc/lab-gateway/env   # IDRAC_PASS, LAB_CIDR, CF_IDRAC_HOSTNAME, TS_AUTHKEY / CF_TUNNEL_TOKEN
sudo ./install.sh
sudo ./tailscale/setup-subnet-router.sh
sudo ./cloudflared/setup-tunnel.sh
./scripts/verify.sh
```

UDM: DHCP reservation for the Pi MAC. Tailscale admin: approve routes + **disable key expiry**. Cloudflare Zero Trust: Access app on `CF_IDRAC_HOSTNAME`.

## Reach iDRAC when away

**Preferred — Tailscale**

```bash
# SSH to the Pi, then use the local proxy / IPMI
ssh lab-gateway
curl -I http://127.0.0.1:8443
/opt/dell-idrac6-bridge/idrac6-bridge power status
```

Or tunnel the proxy to your laptop:

```bash
ssh -L 8443:127.0.0.1:8443 lab-gateway
# open http://127.0.0.1:8443
```

**Alternate — Cloudflare**

Open `https://<CF_IDRAC_HOSTNAME>` → complete Access login → iDRAC UI via proxy.

**Power without browser**

```bash
ssh lab-gateway '/opt/dell-idrac6-bridge/idrac6-bridge power status'
ssh lab-gateway '/opt/dell-idrac6-bridge/idrac6-bridge power on'
ssh lab-gateway '/opt/dell-idrac6-bridge/idrac6-bridge power cycle'
```

**Graphical KVM (heavy on Pi; amd64 image)**

```bash
ssh lab-gateway
sudo systemctl start idrac6-kvm
# then: ssh -L 5800:127.0.0.1:5800 lab-gateway → http://127.0.0.1:5800
sudo systemctl stop idrac6-kvm
```

## Failure drill

1. From offsite Tailscale: ping Proxmox LAN IP (subnet route via Pi).
2. Confirm iDRAC via SSH tunnel or Cloudflare Access.
3. Stop Tailscale on Proxmox (or power host off if safe): Pi path must still reach LAN + iDRAC.
4. Bring Proxmox back via iDRAC power / console if needed.

## Common breakage

| Symptom | Fix |
|---------|-----|
| Lab IPs unreachable offsite | Tailscale admin → enable advertised route; check `ip_forward`; Pi online |
| `idrac6-proxy` down | `sudo systemctl restart idrac6-proxy`; check `/etc/lab-gateway/env` |
| Cloudflare 502 | Proxy down, or tunnel service stopped: `systemctl status cloudflared idrac6-proxy` |
| Cloudflare open to world | Add Access application on the hostname immediately |
| Tailscale node expired | Re-auth on Pi; disable key expiry |
| IPMI fails | Enable IPMI over LAN on iDRAC (see main README) |

## Secrets

- `/etc/lab-gateway/env` — gateway + tunnel tokens (root, mode 600)
- `~/.config/idrac6-bridge/env` — iDRAC password (mode 600)
- Never commit either file
