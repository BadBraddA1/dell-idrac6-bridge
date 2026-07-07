#!/bin/sh
# Patched domistyle/idrac6 startapp: VMAPI native lib + legacy Java TLS for iDRAC 6.
set -u

GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

cd /app
mkdir -p lib

download() {
    url="$1"
    out="$2"
    if [ ! -f "$out" ]; then
        echo "Downloading $out"
        wget -O "$out" "$url" --no-check-certificate || return 1
    fi
}

download "https://${IDRAC_HOST}:${IDRAC_PORT}/software/avctKVM.jar" avctKVM.jar
download "https://${IDRAC_HOST}:${IDRAC_PORT}/software/avctKVMIOLinux64.jar" lib/avctKVMIOLinux64.jar
download "https://${IDRAC_HOST}:${IDRAC_PORT}/software/avctVMLinux64.jar" lib/avctVMLinux64.jar
download "https://${IDRAC_HOST}:${IDRAC_PORT}/software/avctVMAPI_DLLLinux64.jar" lib/avctVMAPI_DLLLinux64.jar

cd lib
jar -xf avctKVMIOLinux64.jar 2>/dev/null || true
jar -xf avctVMLinux64.jar 2>/dev/null || true
jar -xf avctVMAPI_DLLLinux64.jar 2>/dev/null || true
cd /app

JAVA_SEC="/app/java.security"
if [ ! -f "$JAVA_SEC" ]; then
    cat > "$JAVA_SEC" <<'SEC'
jdk.tls.disabledAlgorithms=SSLv3, RC4, DES, MD5withRSA, DH keySize < 1024, EC keySize < 224, anon, NULL
jdk.certpath.disabledAlgorithms=MD2
jdk.jar.disabledAlgorithms=MD2, MD5, RSA keySize < 1024
SEC
fi

echo "${GREEN}Starting KVM (iDRAC 6 TLS 1.0 + VMAPI)${NC}"
exec java -cp avctKVM.jar \
    -Djava.security.properties="$JAVA_SEC" \
    -Djava.library.path="./lib" \
    com.avocent.idrac.kvm.Main \
    ip="${IDRAC_HOST}" kmport=5900 vport=5900 \
    user="${IDRAC_USER}" passwd="${IDRAC_PASSWORD}" \
    apcp=1 version=2 vmprivilege=true \
    "helpurl=https://${IDRAC_HOST}:443/help/contents.html"
