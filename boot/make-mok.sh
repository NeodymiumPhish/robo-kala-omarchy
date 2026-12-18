#!/usr/bin/env bash
# Create the Machine Owner Key (MOK) used to sign systemd-boot and the UKIs.
# The private key stays OUTSIDE the project folder (default ~/rk/keys, mode 600).
# Usage: boot/make-mok.sh [keydir]
set -euo pipefail

KEYDIR=${1:-$HOME/rk/keys}
mkdir -p "$KEYDIR"
chmod 700 "$KEYDIR"
cd "$KEYDIR"

if [ -f MOK.key ]; then
	echo "MOK already exists in $KEYDIR, not overwriting."
else
	umask 077
	openssl req -new -x509 -newkey rsa:2048 -sha256 -nodes -days 3650 \
		-subj "/CN=TW220 Linux MOK/" \
		-addext "extendedKeyUsage=codeSigning" \
		-keyout MOK.key -out MOK.crt
	openssl x509 -in MOK.crt -outform DER -out MOK.cer
	chmod 600 MOK.key
fi

openssl x509 -in MOK.crt -noout -subject -fingerprint -sha256
echo "Private key: $KEYDIR/MOK.key (never copy this to the tablet or the ESP)"
echo "Enroll this: $KEYDIR/MOK.cer"
