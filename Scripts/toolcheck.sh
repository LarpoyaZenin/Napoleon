#!/bin/zsh
# Toolchain environment probe for Napoleon development.
set -u
echo "=== xcodebuild ==="
xcodebuild -version
echo "=== swift ==="
swift --version
echo "=== SDKs ==="
xcodebuild -showsdks | grep -i macosx
echo "=== rosetta ==="
/usr/bin/pgrep -x oahd >/dev/null 2>&1 && echo "Rosetta: running" || echo "Rosetta: not running"
