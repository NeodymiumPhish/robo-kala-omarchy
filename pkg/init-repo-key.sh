#!/usr/bin/env bash
# Maintainer one-time helper: generate a GPG signing key for the [tw220] pacman repo,
# export the public keyring into pkg/tw220-keyring/, and print the base64 private key
# to store as GitHub Actions secret TW220_GPG_PRIVATE_KEY.
#
# Usage: pkg/init-repo-key.sh [output-private-key-dir]
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
PRIV_DIR=${1:-$HOME/rk/keys/repo-gpg}
PUB_DIR="$HERE/tw220-keyring"
NAME=${TW220_GPG_NAME:-"TW220 Omarchy Repo Signing Key"}
EMAIL=${TW220_GPG_EMAIL:-"tw220-repo@users.noreply.github.com"}

mkdir -p "$PRIV_DIR" "$PUB_DIR"
chmod 700 "$PRIV_DIR"

export GNUPGHOME="$PRIV_DIR/gnupg"
mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"

if ! gpg --list-secret-keys --with-colons | grep -q '^sec:'; then
	echo "==> Generating Ed25519 GPG key for [tw220] pacman repository..."
	gpg --batch --passphrase '' --quick-generate-key "$NAME <$EMAIL>" ed25519 sign 5y
fi

FPR=$(gpg --list-secret-keys --with-colons | awk -F: '$1=="fpr"{print $10; exit}')
[ -n "$FPR" ] || { echo "ERROR: failed to read GPG fingerprint" >&2; exit 1; }

gpg --export "$FPR" > "$PUB_DIR/tw220.gpg"
printf '%s:4:\n' "$FPR" > "$PUB_DIR/tw220-trusted"
: > "$PUB_DIR/tw220-revoked"

gpg --export-secret-keys --armor "$FPR" > "$PRIV_DIR/tw220-repo-private.asc"
gpg --export-secret-keys "$FPR" | base64 -w0 > "$PRIV_DIR/tw220-repo-private.b64"
chmod 600 "$PRIV_DIR/tw220-repo-private.asc" "$PRIV_DIR/tw220-repo-private.b64"

echo
echo "==> Public keyring written to:"
echo "    $PUB_DIR/tw220.gpg"
echo "    $PUB_DIR/tw220-trusted"
echo "    (Commit these files to git so tw220-keyring and users trust your repo.)"
echo
echo "==> Fingerprint: $FPR"
echo "==> Private key saved (DO NOT COMMIT): $PRIV_DIR/tw220-repo-private.asc (+ .b64)"
echo
echo "To enable signed CI releases on GitHub Actions, set these repository secrets:"
echo "  gh secret set TW220_GPG_FPR --body '$FPR'"
echo "  gh secret set TW220_GPG_PRIVATE_KEY < '$PRIV_DIR/tw220-repo-private.b64'"
