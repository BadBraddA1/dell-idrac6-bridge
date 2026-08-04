# iDRAC 6 Bridge

Use a **Dell iDRAC 6** from a modern Mac or Linux machine when the browser refuses the old web UI (TLS 1.0, expired cert, weak ciphers) and the Java virtual console no longer runs natively.

Typical hardware: PowerEdge R610, R620, R710, T610, etc. with **iDRAC 6 Enterprise** (firmware ~1.5x).

## What this does

| Feature | Command | Notes |
|---------|---------|-------|
| Web UI proxy | `./idrac6-bridge proxy` | Browser → `http://127.0.0.1:8443` |
| Power control | `./idrac6-bridge power status` | Via IPMI, no browser |
| Text console | `./idrac6-bridge sol` | Serial-over-LAN |
| Graphical KVM | `./idrac6-bridge vnc` | Docker + noVNC (see below) |
| Java KVM (native) | `./idrac6-bridge console` | Best on Intel Mac / Linux |
| Auto-fix SOL | `./idrac6-bridge fix-sol` | SSH + racadm (needs iDRAC SSH) |

**iDRAC port 5900 is not standard VNC.** macOS Screen Sharing cannot connect to it directly.

## Setup

### 1. Clone and install dependencies

```bash
git clone https://github.com/BadBraddA1/dell-idrac6-bridge.git
cd dell-idrac6-bridge
chmod +x idrac6-bridge fix-sol.sh install-deps.sh

# IPMI (required for power, SOL, info)
brew install ipmitool          # macOS
# sudo apt install ipmitool    # Debian/Ubuntu

# Optional: Java KVM on Mac (prompts for password)
./install-deps.sh
```

### 2. Configure credentials

**Do not commit your password.** Use a local env file:

```bash
mkdir -p ~/.config/idrac6-bridge
cp env.example ~/.config/idrac6-bridge/env
chmod 600 ~/.config/idrac6-bridge/env
```

Edit `~/.config/idrac6-bridge/env`:

```bash
IDRAC_HOST=192.168.1.100    # your iDRAC IP
IDRAC_USER=root             # default iDRAC user
IDRAC_PASS=calvin           # change if you changed the default password
```

Or pass per command:

```bash
IDRAC_HOST=10.0.0.50 IDRAC_PASS='secret' ./idrac6-bridge power status
```

### 3. Enable IPMI on the iDRAC (one-time)

If `power` or `sol` fail, enable IPMI in the web UI:

1. `./idrac6-bridge proxy` → open **http://127.0.0.1:8443**
2. Log in → **iDRAC Settings → Network → IPMI Settings** → Enable IPMI over LAN
3. **iDRAC Settings → Serial Communication** → Serial Over LAN → Enabled

### 4. Verify connectivity

```bash
./idrac6-bridge test-tls      # TLS 1.0 handshake to iDRAC HTTPS
./idrac6-bridge power status  # IPMI power state
```

## Web UI (recommended)

```bash
./idrac6-bridge proxy
```

Open **http://127.0.0.1:8443** and log in. The proxy speaks legacy TLS to the iDRAC and plain HTTP to your browser.

```
Browser  --HTTP-->  127.0.0.1:8443  --TLS 1.0-->  <IDRAC_HOST>:443
                         (this tool)              (iDRAC 6)
```

## Power & serial (no browser)

```bash
./idrac6-bridge power status
./idrac6-bridge power on
./idrac6-bridge power cycle
./idrac6-bridge sol              # exit: Ctrl+] then c
./idrac6-bridge boot-bios        # next boot enters BIOS setup
./idrac6-bridge info             # FRU + sensors
```

### SOL troubleshooting

| Symptom | Fix |
|---------|-----|
| **Garbled `????` text** | Baud mismatch. Run `./idrac6-bridge fix-sol` or `./idrac6-bridge sol --baud 57.6` |
| **Blank screen** | BIOS serial redirect off. Run `./idrac6-bridge sol-setup` for manual steps, or `./idrac6-bridge fix-sol` to automate via SSH |
| **Connection refused** | Enable IPMI over LAN (see setup step 3) |

`fix-sol` requires **SSH to the iDRAC** (`ssh root@<IDRAC_HOST>`) and `expect` (preinstalled on macOS). It aligns baud rates to 115200 and schedules BIOS COM2 console redirect.

## Graphical console (Docker / VNC)

Native Java KVM on **Apple Silicon** is unreliable. Use the Docker gateway:

### Prerequisites

```bash
# macOS (Colima — no Docker Desktop required)
brew install colima docker docker-compose
colima start -f

# Or Docker Desktop on Mac/Windows, or docker.io on Linux
```

### Run

```bash
export IDRAC_HOST=192.168.1.100 IDRAC_USER=root IDRAC_PASS=calvin
./idrac6-bridge vnc
# or: docker-compose -f docker-vnc.yml up
```

| Endpoint | URL |
|----------|-----|
| Browser (noVNC) | http://127.0.0.1:5800 |
| VNC client | 127.0.0.1:5901 |

First start downloads KVM jars from your iDRAC (~30s).

**Known limitation:** The bundled `domistyle/idrac6` image may fail certificate validation against some iDRAC SSL certs (`Certificate is not a self signed type`). If that happens, try `racadm sslresetcfg` over SSH to restore the factory cert, or use the experimental `docker-kvm/` image (Ubuntu 20.04 + OpenSSL 1.1):

```bash
cd docker-kvm
docker-compose build   # slow on Apple Silicon (amd64 emulation)
docker-compose up -d
# VNC: 127.0.0.1:5901
```

## Java KVM (native)

iDRAC 6 graphical console is Java. Browsers only download `viewer.jnlp` — they cannot run it.

```bash
./idrac6-bridge bootstrap-jdk   # portable Temurin 8 (no sudo)
./idrac6-bridge console         # try JNLP, then jar fallback
./idrac6-bridge console --mode jar
```

Jars cache to `~/.cache/idrac6-bridge/<IDRAC_HOST>/`. The bundled `idrac6-java.security` re-enables TLS 1.0 for Java.

Your iDRAC user needs **Virtual Console** privilege (iDRAC → Users).

## All commands

```
./idrac6-bridge proxy              # web UI proxy
./idrac6-bridge test-tls           # verify legacy TLS
./idrac6-bridge power <action>     # status|on|off|cycle|soft
./idrac6-bridge sol [--baud 115.2]
./idrac6-bridge sol-setup          # print BIOS redirect steps
./idrac6-bridge fix-sol            # auto-fix via SSH/racadm
./idrac6-bridge boot-bios
./idrac6-bridge info
./idrac6-bridge console [--mode auto|jnlp|jar]
./idrac6-bridge open-jnlp FILE
./idrac6-bridge vnc                # Docker graphical console
./idrac6-bridge bootstrap-jdk
./idrac6-bridge setup-java         # show Java install help
```

Environment variables: `IDRAC_HOST`, `IDRAC_USER`, `IDRAC_PASS`, `IDRAC_PORT`, `IDRAC_PROXY_PORT`, `IDRAC_PROXY_BIND`

## Lab gateway (Pi backup path)

When your Proxmox Tailscale node is down you lose the lab. Run an always-on Pi on the same LAN as a **subnet router + Cloudflare Tunnel + this proxy**.

See **[lab-gateway/README.md](lab-gateway/README.md)** and **[lab-gateway/RECOVERY.md](lab-gateway/RECOVERY.md)** for install, systemd units, and offsite recovery.

```bash
cd lab-gateway
sudo cp env.example /etc/lab-gateway/env   # edit secrets
sudo ./install.sh
sudo ./tailscale/setup-subnet-router.sh
sudo ./cloudflared/setup-tunnel.sh
./scripts/verify.sh
```

## How it works

- **proxy.py** — HTTP reverse proxy; negotiates TLS 1.0 with iDRAC, rewrites HTML links to localhost
- **viewer.py** — Downloads `viewer.jnlp` / KVM jars; launches Java with legacy TLS + native libs (`avctVMAPI_DLL*` required for cert validation)
- **docker-vnc.yml** — Wraps [domistyle/idrac6](https://github.com/DomiStyle/docker-idrac6) with a patched start script for VMAPI jars
- **fix-sol.sh** — Aligns serial baud via racadm and schedules BIOS COM2 redirect

No pip packages required (Python 3.9+ stdlib only).

## Troubleshooting

**Proxy starts but pages hang** — iDRAC 6 web UI is slow; wait 30–60s after boot.

**`test-tls` fails** — Same LAN as iDRAC? Ping works? Port 443 open?

**IPMI auth fails** — Default user is `root`; password is often `calvin` unless changed under **Users**.

**Console won't connect** — Try `console --mode jar` after `bootstrap-jdk`. Needs Temurin 8 + `avctVMAPI_DLLMac64.jar` (auto-downloaded).

**502 from proxy (`Upstream iDRAC error: [SSL] internal error`)** — Python 3.13+ with OpenSSL 3.6+ no longer supports `ssl.PROTOCOL_TLSv1`. Update to the latest `proxy.py` (uses `PROTOCOL_TLS_CLIENT` + `@SECLEVEL=0`), restart the proxy, and run `./idrac6-bridge test-tls`. If that passes but pages still fail, the iDRAC may be rebooting — try `./idrac6-bridge power cycle`.

**502 from proxy (other)** — iDRAC rebooting or HTTPS stuck; try `./idrac6-bridge power cycle`.

## License

MIT — see [LICENSE](LICENSE).
