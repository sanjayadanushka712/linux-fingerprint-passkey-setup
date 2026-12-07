#!/usr/bin/env bash
# Install and configure linux-id: a TPM2-backed virtual FIDO2 token that uses
# fprintd for WebAuthn user verification (fingerprint passkeys).
#
# Run as your normal user (NOT root). It will call yay and systemctl --user.
#
# Usage:
#   ./scripts/install-webauthn.sh
#
# Requirements:
#   * yay (AUR helper) or paru
#   * fprintd working, with at least one enrolled finger
#   * /dev/tpmrm0 and /dev/uhid accessible (linux-id ships the udev rule)
set -Eeuo pipefail

if [[ $EUID -eq 0 ]]; then
  echo "Run as your normal user, not root (it uses systemctl --user)." >&2
  exit 1
fi

info() { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }

if ! command -v fprintd-list >/dev/null 2>&1; then
  echo "fprintd is not installed. Install it first: sudo pacman -S fprintd" >&2
  exit 1
fi

if ! command -v tpm2_getcap >/dev/null 2>&1; then
  warn "tpm2-tools not installed; TPM presence will not be checked."
fi

if [[ -e /dev/tpmrm0 ]]; then
  info "TPM2 resource manager found: /dev/tpmrm0"
else
  echo "/dev/tpmrm0 not found. This machine has no usable TPM2; linux-id needs one." >&2
  exit 1
fi

if ! fprintd-list "$USER" 2>/dev/null | grep -qE '[-#][0-9]+:'; then
  warn "No fingerprint enrolled for $USER. Passkeys will fail user verification."
  warn "Enroll first: fprintd-enroll -f right-index-finger"
fi

info "Installing linux-id (AUR)"
if pacman -Q linux-id >/dev/null 2>&1; then
  info "linux-id already installed: $(pacman -Q linux-id)"
elif command -v yay >/dev/null 2>&1; then
  yay -S --needed --noconfirm linux-id
elif command -v paru >/dev/null 2>&1; then
  paru -S --needed --noconfirm linux-id
else
  echo "No AUR helper (yay/paru) found. Install linux-id manually, then re-run." >&2
  exit 1
fi

info "Configuring the user service to use fprintd"
OVERRIDE_DIR="$HOME/.config/systemd/user/linux-id.service.d"
mkdir -p "$OVERRIDE_DIR"
cat > "$OVERRIDE_DIR/override.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=/usr/bin/linux-id --auth fprintd
EOF

systemctl --user daemon-reload
systemctl --user enable linux-id.service
systemctl --user restart linux-id.service

info "Waiting for the virtual token"
TOKEN=""
for _ in $(seq 1 20); do
  TOKEN="$(
    grep -l 'HID_NAME=linux-id' /sys/class/hidraw/hidraw*/device/uevent 2>/dev/null \
      | head -n1 || true
  )"
  [[ -n "$TOKEN" ]] && break
  sleep 0.5
done

if [[ -z "$TOKEN" ]]; then
  echo "The linux-id token did not appear. Check the service:" >&2
  systemctl --user status linux-id.service --no-pager >&2 || true
  exit 1
fi

info "Virtual token ready: $TOKEN"
grep -H -E 'HID_NAME|HID_ID' "$TOKEN" | sed 's/^/    /'

echo
echo "==> Done."
echo
echo "Test in Chrome:"
echo "  1. Restart Chrome if it was already running."
echo "  2. Open https://webauthn.io"
echo "  3. Register a passkey, choose 'security key'."
echo "  4. Touch the enrolled finger when Chrome asks."
echo
echo "Service: systemctl --user status linux-id.service"
echo "Token:   grep -l HID_NAME=linux-id /sys/class/hidraw/hidraw*/device/uevent"
echo "Rollback: ./scripts/rollback.sh --webauthn"
