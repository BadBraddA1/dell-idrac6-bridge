# Offsite failure drill (lab-gateway)

Run after install, from a phone or laptop **off the lab Wi‑Fi** (cellular / other network), with Tailscale connected.

## Checklist

1. [ ] `tailscale status` shows `lab-gateway` online
2. [ ] Ping a lab LAN IP (e.g. Proxmox or UDM) — proves subnet route
3. [ ] `ssh lab-gateway` works
4. [ ] On Pi: `curl -I http://127.0.0.1:8443` and `/opt/dell-idrac6-bridge/idrac6-bridge power status`
5. [ ] Optional: `ssh -L 8443:127.0.0.1:8443 lab-gateway` → open http://127.0.0.1:8443
6. [ ] Optional: open `https://$CF_IDRAC_HOSTNAME` → Cloudflare Access → iDRAC UI
7. [ ] **Simulate Proxmox Tailscale down**: stop Tailscale on Proxmox (or power host off if safe)
8. [ ] Repeat steps 2–4 — must still succeed via Pi
9. [ ] Restore Proxmox / Tailscale

## Record

| Item | Value |
|------|-------|
| Pi MagicDNS | lab-gateway |
| Lab CIDR | 192.168.1.0/24 (confirm) |
| iDRAC IP | 192.168.1.120 (confirm) |
| CF hostname | |
| Date verified | |
