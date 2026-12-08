# linux-fingerprint-passkey-setup

A complete, reproducible record of turning an **ASUS VivoBook X512JP** fingerprint
reader into a first-class Linux authenticator on **Arch Linux + KDE Plasma 6**:

- **One-touch fingerprint** at boot (SDDM), on the lock screen, and after resume.
- **Chrome / WebAuthn passkeys** that use the same fingerprint sensor, via a
  TPM2-backed FIDO2 token (`linux-id`).
- No replacement of the distro `libfprint` package; everything is isolated and
  reversible.

This repo exists because the information is scattered across kernel drivers,
AUR comments, KDE PAM services, and browser flags. It is written down here so it
can be reused on another machine — or by future me after a reinstall.

> **Status:** working end-to-end on the machine described below.
> Tested dates: 2026-12-07.

---

## The machine

| Item | Value |
| --- | --- |
| Laptop | ASUS VivoBook X512JP (`X512JP`) |
| OS | Arch Linux, kernel `7.3.6-zen1-2-zen` |
| Desktop | KDE Plasma `6.8.3`, Wayland |
| Display manager | SDDM `0.21.0` |
| Fingerprint sensor | ELAN7001 on SPI, HID `04F3:3087`, eFSA96SA, **96×96** |
| TPM | Intel TPM 2.0 (`/dev/tpmrm0`) |
| Browser | Google Chrome `158` |

The sensor is an **area/press** sensor. Stock `libfprint` models it as a
**swipe** sensor and fails. See the companion driver repo:
[elanspi-press](https://github.com/sanjayadanushka712/elanspi-press).

---

## What works

| Feature | Path |
| --- | --- |
| Console/login fingerprint | `/etc/pam.d/sddm` → `pam_fprintd.so` |
| KDE lock-screen fingerprint | kscreenlocker `kde-fingerprint` PAM service |
| Auto-lock after wake | `LockOnResume=true` |
| Chrome passkeys / WebAuthn | `linux-id` virtual FIDO2 token → `fprintd` |
| No distro packages replaced | patched lib lives in `/opt/elanspi-press` |

> **SDDM tip:** PAM is serial, so the fingerprint module is tried before the
> password. This setup caps the scan at 4 s (`timeout=4 max-tries=1`) so typing
> a password falls through quickly instead of waiting 30 s. The KDE lock screen
> runs the password and fingerprint stacks in parallel and has no such wait.

---

## Two independent layers

It helps to think of this as two separate things that happen to share a sensor.

```
                         ┌─────────────────────────────┐
  boot / lock / sudo ───▶│  PAM  →  pam_fprintd.so     │
                         │         ↓                   │
                         │  fprintd  →  libfprint      │──▶ ELAN7001 (SPI)
                         │         ↑                   │
  Chrome WebAuthn ──────▶│  linux-id (virtual FIDO2)   │
                         │  via /dev/uhid + TPM2       │
                         └─────────────────────────────┘
```

1. **PAM layer** — `pam_fprintd.so` asks `fprintd` to verify a finger. Used by
   SDDM (login) and the KDE lock screen.
2. **WebAuthn layer** — `linux-id` presents a virtual USB HID FIDO2 authenticator
   to the browser. When Chrome requests *user verification*, `linux-id` calls
   `fprintd` for the fingerprint and uses the TPM to protect the credential keys.

Both need the same thing: a working `fprintd` with an enrolled finger.

---

## Quick start

```bash
git clone https://github.com/sanjayadanushka712/linux-fingerprint-passkey-setup.git
cd linux-fingerprint-passkey-setup

# 1. Fingerprint driver (one-touch press mode)
yay -S libfprint-elanspi-press-git
fprintd-delete "$USER"
fprintd-enroll -f right-index-finger     # press & hold ~1-2 s, 8 times
fprintd-verify -f right-index-finger     # one press

# 2. Boot + lock-screen + resume integration
sudo ./scripts/configure-desktop.sh

# 3. Chrome / WebAuthn passkeys
./scripts/install-webauthn.sh

# 4. Check everything
./scripts/verify.sh
```

Full walkthrough: **[docs/SETUP.md](docs/SETUP.md)**
Chrome / passkeys: **[docs/WEBAUTHN.md](docs/WEBAUTHN.md)**
Problems and fixes: **[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)**

---

## Repository layout

```
README.md
CHANGELOG.md
docs/
  SETUP.md            step-by-step record of every change
  WEBAUTHN.md         Chrome passkeys, TPM2, linux-id internals
  TROUBLESHOOTING.md  every failure met, and the fix
scripts/
  install-webauthn.sh   linux-id + fprintd user service
  configure-desktop.sh  SDDM PAM, lock-screen PAM, lock-on-resume
  verify.sh             read-only health check
  rollback.sh           undo any layer
```

---

## Rollback

Each layer is removable on its own:

```bash
./scripts/rollback.sh --webauthn     # remove linux-id token
./scripts/rollback.sh --desktop      # restore password-only PAM
./scripts/rollback.sh --fingerprint  # remove patched libfprint
./scripts/rollback.sh --all
```

---

## Security notes

- `linux-id` stores credential key handles in `~/.config/linux-id/creds.json`.
  The private keys never leave the TPM; the file holds key handles and seeds.
  Back it up only to encrypted storage.
- Passkeys created with `--auth fprintd` set the WebAuthn **UV** flag, so sites
  can require biometric verification. Anyone who can press your enrolled finger
  can use the passkey.
- This setup was validated for a single user and a single enrolled finger
  (`right-index-finger`). Enroll a second finger before relying on it.
- Do not publish `/etc/shadow`, `creds.json`, or PAM backups.

---

## Credits

- [goodix-fp-linux-dev/libfprint](https://github.com/goodix-fp-linux-dev/libfprint)
  — SIGFM fork the ELAN press patch is based on.
- [matejsmycka/linux-id](https://github.com/matejsmycka/linux-id) — TPM2 FIDO2
  token with CTAP2 and fingerprint user-verification.
- KDE `kscreenlocker` — native `kde-fingerprint` PAM authenticator (Plasma 6.8+).

## License

MIT — see [LICENSE](LICENSE).
