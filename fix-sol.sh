#!/usr/bin/env bash
# Auto-fix iDRAC 6 SOL baud mismatch + schedule BIOS serial redirect via SSH/racadm.
set -euo pipefail

ENV_FILE="${HOME}/.config/idrac6-bridge/env"
[[ -f "$ENV_FILE" ]] && source "$ENV_FILE"

HOST="${IDRAC_HOST:?Set IDRAC_HOST in ~/.config/idrac6-bridge/env (see env.example)}"
USER="${IDRAC_USER:-root}"
PASS="${IDRAC_PASS:?Set IDRAC_PASS in ~/.config/idrac6-bridge/env}"

if ! command -v expect >/dev/null; then
  echo "expect is required (macOS: preinstalled)" >&2
  exit 1
fi

run_racadm() {
  local cmd="$1"
  expect <<EOF
set timeout 45
log_user 1
spawn ssh -o StrictHostKeyChecking=no ${USER}@${HOST}
expect "password:"
send "${PASS}\r"
expect "/admin1->"
send "${cmd}\r"
expect "/admin1->"
send "exit\r"
expect eof
EOF
}

echo "== Align iDRAC serial + SOL baud to 115200 =="
run_racadm "racadm config -g cfgSerial -o cfgSerialBaudRate 115200"
run_racadm "racadm config -g cfgIpmiSerial -o cfgIpmiSerialBaudRate 115200"
run_racadm "racadm config -g cfgIpmiSol -o cfgIpmiSolBaudRate 115200"

echo "== Schedule BIOS COM2 serial redirect =="
run_racadm "racadm jobqueue delete --all"
run_racadm "racadm set BIOS.SerialCommSettings.SerialComm OnConRedirCom2"
run_racadm "racadm set BIOS.SerialCommSettings.ExtSerialConnector Serial2"
run_racadm "racadm set BIOS.SerialCommSettings.FailSafeBaud 115200"
run_racadm "racadm set BIOS.SerialCommSettings.RedirAfterBoot Enabled"
run_racadm "racadm jobqueue create BIOS.Setup.1-1 -r pwrcycle -s TIME_NOW"

echo "Done. Server is rebooting to apply BIOS settings."
echo "In ~3 min: ./idrac6-bridge sol"
echo "Or graphical: ./idrac6-bridge vnc  →  http://127.0.0.1:5800"
