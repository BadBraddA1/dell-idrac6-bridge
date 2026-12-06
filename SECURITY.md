# Security policy

## Supported versions

This project is pre-1.0. **Only the `main` branch is supported.** Older commits and unreleased branches do not receive security fixes.

## Reporting a vulnerability

Please report suspected vulnerabilities to **Hello@Braddcorp.com**. Do not open a public issue for an unpatched vulnerability. Include steps to reproduce and the affected version, and never include real secrets in a report. We aim to acknowledge reports within 7 days (best effort).

## Threat model (summary)

This tool talks to a Dell iDRAC 6 (an out-of-band management interface with power control, serial-over-LAN, and KVM). Anyone who can reach the iDRAC, or the local proxy that fronts it, can often control the server.

- Treat iDRAC credentials as root-equivalent for that machine.
- The web UI, TLS 1.0 proxy, and KVM path are compatibility shims for old firmware, not a hardening layer.

## What this project does

- Credentials are read from `~/.config/idrac6-bridge/env` or the process environment. Example files use placeholders only.
- The local proxy default bind is `127.0.0.1`, not all interfaces.
- `env.example` and lab-gateway examples use generic RFC1918 addresses (for example `192.168.1.100` or `192.168.1.120`), not a real lab host.

## What it does NOT do

- It does not fix iDRAC 6’s outdated TLS or default accounts for you.
- It does not authenticate the local proxy. Anything that can open `127.0.0.1:8443` talks to the iDRAC as the configured user.
- Lab-gateway helpers (Tailscale advertise, Cloudflare Tunnel) are optional and only as safe as the Access policy and auth keys you configure.

## Operator hygiene and hardening

- Never commit `IDRAC_PASS`, Tailscale auth keys, or Cloudflare tunnel tokens. Keep `~/.config/idrac6-bridge/env` at mode `600`.
- Change the iDRAC’s well-known default password (`root` / `calvin` in examples is the factory default, not yours to keep).
- Do not bind the proxy to `0.0.0.0` or port-forward it. If you need remote access, put an authenticating tunnel or VPN in front (Cloudflare Access, Tailscale, SSH).
- Restrict IPMI/iDRAC to a management VLAN.
- Run a secret scanner (gitleaks or trufflehog) over your fork before publishing it.
