# Experimental KVM container (Ubuntu 20.04 + OpenSSL 1.1)

Use when `docker-vnc.yml` / `domistyle/idrac6` fails with
`Certificate is not a self signed type` (Dell native lib vs OpenSSL 3).

```bash
export IDRAC_HOST=192.168.1.100 IDRAC_USER=root IDRAC_PASS=calvin
docker-compose build    # amd64; slow on Apple Silicon
docker-compose up -d
```

VNC: **127.0.0.1:5901** (no web UI — use Screen Sharing or a VNC client).
