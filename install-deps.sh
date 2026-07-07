#!/bin/bash
# One-time deps for iDRAC 6 bridge. Needs your Mac password for Java installers.
set -euo pipefail

echo "Installing ipmitool (if missing)..."
brew install ipmitool

echo "Installing Temurin 8 (Java for iDRAC KVM — may prompt for Rosetta on Apple Silicon)..."
if [[ "$(uname -m)" == "arm64" ]] && ! /usr/bin/pgrep -q oahd 2>/dev/null; then
  echo "Rosetta 2 not detected; installing (one-time)..."
  softwareupdate --install-rosetta --agree-to-license
fi
brew install --cask temurin@8

echo "Installing OpenWebStart (runs viewer.jnlp)..."
brew install --cask openwebstart

echo ""
echo "Done. Verify:"
echo "  ipmitool -V"
echo "  /Library/Java/JavaVirtualMachines/temurin-8.jdk/Contents/Home/bin/java -version"
echo ""
echo "Launch KVM:"
echo "  cd ~/idrac6-bridge && ./idrac6-bridge console"
