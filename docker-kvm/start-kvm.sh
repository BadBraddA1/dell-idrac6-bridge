#!/bin/sh
set -eu

: "${IDRAC_HOST:?IDRAC_HOST required}"
: "${IDRAC_USER:?IDRAC_USER required}"
: "${IDRAC_PASSWORD:?IDRAC_PASSWORD required}"
IDRAC_PORT="${IDRAC_PORT:-443}"

mkdir -p /app/lib
cd /app

fetch() {
  url="$1" out="$2"
  [ -f "$out" ] || wget -O "$out" "$url" --no-check-certificate
}

fetch "https://${IDRAC_HOST}:${IDRAC_PORT}/software/avctKVM.jar" avctKVM.jar
fetch "https://${IDRAC_HOST}:${IDRAC_PORT}/software/avctKVMIOLinux64.jar" lib/avctKVMIOLinux64.jar
fetch "https://${IDRAC_HOST}:${IDRAC_PORT}/software/avctVMLinux64.jar" lib/avctVMLinux64.jar
fetch "https://${IDRAC_HOST}:${IDRAC_PORT}/software/avctVMAPI_DLLLinux64.jar" lib/avctVMAPI_DLLLinux64.jar

cd lib
jar -xf avctKVMIOLinux64.jar
jar -xf avctVMLinux64.jar
jar -xf avctVMAPI_DLLLinux64.jar
cd /app

Xvfb :99 -screen 0 1280x1024x24 &
sleep 1
fluxbox &
x11vnc -display :99 -forever -nopw -shared -rfbport 5900 &
sleep 1

exec java -cp avctKVM.jar \
  -Djava.security.properties=/app/java.security \
  -Djava.library.path=/app/lib \
  com.avocent.idrac.kvm.Main \
  ip="${IDRAC_HOST}" kmport=5900 vport=5900 \
  user="${IDRAC_USER}" passwd="${IDRAC_PASSWORD}" \
  apcp=1 version=2 vmprivilege=true \
  "helpurl=https://${IDRAC_HOST}:${IDRAC_PORT}/help/contents.html"
