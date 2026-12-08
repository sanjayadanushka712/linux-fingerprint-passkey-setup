# Full setup record

This is the exact sequence used on the reference machine. Every command is
copy-pasteable on Arch Linux. Values that depend on the machine are in
`<angle brackets>` or set as variables at the top.

Verified: **2026-12-07**.

---

## 0. Baseline checks

```bash
cat /sys/class/dmi/id/product_name          # VivoBook_ASUSLaptop X512JP_X512JP
grep PRETTY_NAME /etc/os-release            # Arch Linux
uname -r                                    # 7.3.6-zen1-2-zen
pacman -Q plasma-desktop kscreenlocker sddm # 6.8.3 / 6.8.3 / 0.21.0

# Sensor and TPM
ls /sys/bus/spi/devices/ | grep -i ELAN     # spi-ELAN7001:00
cat /sys/bus/spi/devices/spi-ELAN7001:00/modalias   # acpi:ELAN7001:
ls /dev/tpmrm0 /dev/uhid
```

The sensor is an **ELAN7001** on SPI with HID `04F3:3087`, sensor id `6`
(eFSA96SA, 96×96). HID is only the power-button/notification node; the image
path is SPI.

---

# Part A — One-touch fingerprint

The stock `libfprint` `elanspi` driver treats this area sensor as a swipe strip,
caps frames at 43 rows, and rejects a normal press. The fix is a patched
`libfprint` from the [elanspi-press](https://github.com/sanjayadanushka712/elanspi-press)
project.

## A.1 Install the patched library (AUR)

```bash
yay -S libfprint-elanspi-press-git
```

This does **not** replace the distro package. It:

- installs `libfprint-2.so.2.0.0` to `/opt/elanspi-press/lib/`;
- adds `/usr/lib/systemd/system/fprintd.service.d/90-elanspi-press.conf`:

  ```ini
  [Service]
  Environment="LD_LIBRARY_PATH=/opt/elanspi-press/lib"
  ```

- restarts `fprintd` so it loads the patched library.

Verify:

```bash
pacman -Q libfprint-elanspi-press-git
systemctl show fprintd -p Environment --value
# LD_LIBRARY_PATH=/opt/elanspi-press/lib

fprintd-list "$USER"
# ... (press)   ← must say "press", not "swipe"
```

## A.2 udev rule for the SPI device

The sensor must be bound to `spidev` with group `input` so `fprintd` can open it.
`/etc/udev/rules.d/99-elan-fingerprint.rules`:

```udev
SUBSYSTEM=="spi", ATTRS{modalias}=="acpi:ELAN7001:", ENV{DRIVER_OVERRIDE}="spidev"
SUBSYSTEM=="spidev", ATTRS{modalias}=="acpi:ELAN7001:", MODE="0660", GROUP="input"
```

```bash
sudo tee /etc/udev/rules.d/99-elan-fingerprint.rules >/dev/null <<'EOF'
SUBSYSTEM=="spi", ATTRS{modalias}=="acpi:ELAN7001:", ENV{DRIVER_OVERRIDE}="spidev"
SUBSYSTEM=="spidev", ATTRS{modalias}=="acpi:ELAN7001:", MODE="0660", GROUP="input"
EOF
sudo chmod 0644 /etc/udev/rules.d/99-elan-fingerprint.rules
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=spi
```

Check the binding:

```bash
readlink -f /sys/bus/spi/devices/spi-ELAN7001:00/driver
# /sys/bus/spi/drivers/spidev
```

## A.3 Enroll and test

Old swipe-based prints do not match press images — delete and re-enroll.

```bash
fprintd-delete "$USER"
fprintd-enroll -f right-index-finger     # press & hold 1-2 s, repeat 8 times
fprintd-verify -f right-index-finger     # single press
# Verify result: verify-match (done)
```

Only `right-index-finger` is enrolled on the reference machine. Enroll more
fingers if you want redundancy:

```bash
fprintd-enroll -f left-index-finger
fprintd-enroll -f right-thumb-finger
```

Rollback driver layer:

```bash
sudo pacman -R libfprint-elanspi-press-git
sudo systemctl restart fprintd
```

---

# Part B — Boot login, lock screen, resume

## B.1 Boot login (SDDM)

Arch's stock `/etc/pam.d/sddm` is password-only. Add a fingerprint step at the
top of the auth stack:

```pam
#%PAM-1.0
auth       sufficient pam_fprintd.so timeout=4 max-tries=1
auth        include     system-login
# ... rest unchanged
```

`sufficient` means: a matching finger returns success immediately and the
password is skipped. If the sensor fails/times out, PAM falls through to the
password — so it can never lock you out.

**Why the timeout options matter.** PAM is a *serialised* stack. While
`pam_fprintd.so` waits for a finger, the password module has not run yet, so a
typed password appears to "wait". The module's default timeout is **30
seconds**; `timeout=4 max-tries=1` caps that wait at 4 seconds and stops after
one scan attempt. The password you typed during those 4 seconds is still used as
soon as PAM reaches `pam_unix` — you do not have to retype it.

```bash
sudo install -d /var/backups
sudo cp -a /etc/pam.d/sddm "/var/backups/sddm.pam.$(date +%Y%m%d)"
sudo sed -i '0,/^auth/s//auth       sufficient pam_fprintd.so timeout=4 max-tries=1\n&/' /etc/pam.d/sddm
```

> The `sed` above inserts before the first `auth` line. The helper script
> `scripts/configure-desktop.sh` does this safely and idempotently, and updates
> an existing line if it lacks the timeout. Override the timeout with
> `FPRINTD_TIMEOUT=2` / `FPRINTD_MAX_TRIES=1` in the environment.

**Important:** fingerprint and password cannot run *simultaneously* in one PAM
stack. `pam_fprintd(8)` says so explicitly:

> The PAM stack is by design a serialised authentication, so it is not possible
> for pam_fprintd to allow authentication through passwords and fingerprints at
> the same time. It is up to the application using the PAM services to implement
> separate PAM processes and run separate authentication stacks separately.

SDDM uses a single stack (`sddm`), so the short timeout is the best it can do.
The KDE lock screen runs two stacks in parallel (see B.2), so it does not have
this limitation. A display manager that forks separate PAM workers (GDM does)
is the only way to get true zero-wait parallel auth with PAM.

**How to use it on this laptop:** the McSur-dark SDDM theme hides the login
arrow until you type something. Leave the password field **empty** and press
**Enter**, then touch the sensor. (Or make the arrow always visible — see
B.4.)

## B.2 KDE lock screen

Plasma 6.8's `kscreenlocker` ships a native fingerprint authenticator. It runs
the regular password PAM stack **and** an implicit fingerprint PAM stack in
parallel:

| Authenticator | PAM service | File |
| --- | --- | --- |
| Regular (password) | `kde` | `/usr/lib/pam.d/kde` |
| Fingerprint | `kde-fingerprint` | `/usr/lib/pam.d/kde-fingerprint` |

The vendor `kde-fingerprint` service already contains `pam_fprintd`:

```pam
#%PAM-1.0
auth       required                    pam_shells.so
auth       requisite                   pam_nologin.so
auth       requisite                   pam_faillock.so      preauth
-auth      required                    pam_fprintd.so
auth       optional                    pam_permit.so
auth       required                    pam_env.so
# ...
```

**The one rule:** `pam_fprintd` must appear in **exactly one** of these stacks.
If the Regular `kde` stack also calls `pam_fprintd`, both stacks open the sensor
at once, one wins, the other times out, and the lock screen reports
`verify-no-match` while staying on the password view.

Check and fix:

```bash
grep -rn pam_fprintd /etc/pam.d/kde /etc/pam.d/kde-fingerprint \
  /usr/lib/pam.d/kde /usr/lib/pam.d/kde-fingerprint
```

- If `/etc/pam.d/kde` exists **and** contains `pam_fprintd`, remove that line
  (back it up first). `/etc/pam.d/kde` shadows the vendor file.
- If `/etc/pam.d/kde-fingerprint` exists **without** `pam_fprintd`, add it.
- If neither `/etc` file exists, you need to do nothing — the vendor files are
  correct.

Recommended final state: no custom `/etc/pam.d/kde*` files at all; let
`kscreenlocker` own them. An older guide had created them with a plain
`system-auth` stack, which is why they existed here.

`scripts/configure-desktop.sh` enforces the safe state:
it strips `pam_fprintd` from `/etc/pam.d/kde` and ensures
`/etc/pam.d/kde-fingerprint` has it.

> You do **not** need to switch the lock screen to a "Fingerprint" authenticator
> in the UI. The implicit fingerprint worker runs in the background; touching the
> sensor unlocks even while the password view is shown.

## B.3 Lock on resume

By default, a KDE Wayland session does not necessarily lock when waking from
suspend. Enable it:

```bash
kwriteconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume true
```

Result (`~/.config/kscreenlockerrc`):

```ini
[Daemon]
LockOnResume=true
```

Note: on this laptop the fingerprint sensor is **not** a wakeup source. You wake
the machine normally (keyboard/power button), the lock screen appears, then you
use the finger.

## B.4 SDDM theme repair (optional, McSur-dark)

On this machine the third-party `McSur-dark` theme used QML APIs removed from
Qt 6.8, so SDDM printed:

```text
Main.qml:316:9: VirtualKeyboardLoader is not a type
Fallback to embedded theme
```

Fix in `/usr/share/sddm/themes/McSur-dark/Main.qml`:

- `VirtualKeyboardLoader {` → `VirtualKeyboard {`
- `showHide()` → `toggle()`
- symlink the two keyboard components from the Breeze theme:

```bash
sudo ln -sfn /usr/share/sddm/themes/breeze/VirtualKeyboard.qml    /usr/share/sddm/themes/McSur-dark/VirtualKeyboard.qml
sudo ln -sfn /usr/share/sddm/themes/breeze/QtVirtualKeyboard.qml  /usr/share/sddm/themes/McSur-dark/QtVirtualKeyboard.qml
```

Takes effect at the next logout/reboot.

---

# Part C — Chrome / WebAuthn passkeys

See **[WEBAUTHN.md](WEBAUTHN.md)** for the full explanation. Short version:

## C.1 Install linux-id

```bash
yay -S linux-id
```

`linux-id` emulates a USB HID FIDO2 authenticator through `/dev/uhid` and keeps
credential keys in the TPM2. The package installs
`/usr/lib/udev/rules.d/60-linux-id-fido-tpm.rules`:

```udev
KERNEL=="uhid",   SUBSYSTEM=="misc",   TAG+="uaccess"
KERNEL=="tpmrm0", SUBSYSTEM=="tpmrm",  TAG+="uaccess"
```

which grants the logged-in user access to `/dev/uhid` and `/dev/tpmrm0`.

## C.2 Use the fingerprint for user verification

The AUR package's user service defaults to `pinentry` (presence only, no UV).
Override it to `fprintd`:

```bash
mkdir -p ~/.config/systemd/user/linux-id.service.d
cat > ~/.config/systemd/user/linux-id.service.d/override.conf <<'EOF'
[Service]
ExecStart=
ExecStart=/usr/bin/linux-id --auth fprintd
EOF

systemctl --user daemon-reload
systemctl --user enable --now linux-id.service
```

The empty `ExecStart=` is required to clear the packaged value before setting
the new one.

## C.3 Verify the virtual token

```bash
systemctl --user status linux-id --no-pager

for f in /sys/class/hidraw/hidraw*/device/uevent; do
  grep -H -E 'HID_NAME|HID_ID' "$f"
done
```

Expected line:

```text
HID_ID=0003:000015D9:00000A37
HID_NAME=linux-id
```

`0x15d9` / `0x0a37` is the virtual token. It only exists while the user service
runs — after a reboot it is re-created automatically because the service is
enabled.

## C.4 Test in Chrome

1. Restart Chrome once after the service starts.
2. Open <https://webauthn.io> (or
   <https://demo.yubico.com/webauthn-technical/registration>).
3. Register a passkey → choose **security key / this device**.
4. Chrome shows a "touch your security key" prompt; `linux-id` asks `fprintd`
   for user verification.
5. Touch the **enrolled** finger. Registration completes.
6. Sign out and authenticate with the same passkey + finger.

No Chrome flags, policies, or `--enable-features` switches are needed. Chrome
enumerates the HID device automatically.

After success you can inspect the stored credential:

```bash
jq 'length' ~/.config/linux-id/creds.json   # number of resident credentials
```

(Do not publish the file.)

---

# File inventory

Files changed or created on the reference machine.

| Path | Purpose | Package-owned? |
| --- | --- | --- |
| `/opt/elanspi-press/lib/libfprint-2.so.2.0.0` | patched libfprint | AUR pkg |
| `/usr/lib/systemd/system/fprintd.service.d/90-elanspi-press.conf` | point fprintd at patched lib | AUR pkg |
| `/etc/udev/rules.d/99-elan-fingerprint.rules` | bind ELAN7001 to spidev, group input | no |
| `/etc/pam.d/sddm` | `auth sufficient pam_fprintd.so timeout=4 max-tries=1` | yes (modified) |
| `/etc/pam.d/kde` | password-only Regular stack (no fprintd) | no |
| `/etc/pam.d/kde-fingerprint` | fingerprint stack with pam_fprintd | no |
| `~/.config/kscreenlockerrc` | `LockOnResume=true` | user |
| `~/.config/systemd/user/linux-id.service.d/override.conf` | `--auth fprintd` | user |
| `~/.config/linux-id/creds.json` | TPM-backed passkey handles | user |
| `/usr/share/sddm/themes/McSur-dark/Main.qml` | QML 6.8 fix (optional) | theme |

---

# Verification checklist

Run `./scripts/verify.sh`, or manually:

```bash
# 1. driver
pacman -Q libfprint-elanspi-press-git
systemctl show fprintd -p Environment --value | grep /opt/elanspi-press
fprintd-list "$USER" | grep '(press)'

# 2. sensor works
fprintd-verify -f right-index-finger          # verify-match

# 3. boot login PAM
grep -n pam_fprintd /etc/pam.d/sddm

# 4. lock screen: exactly one stack
grep -rn pam_fprintd /etc/pam.d/kde* /usr/lib/pam.d/kde* 2>/dev/null

# 5. lock on resume
kreadconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume

# 6. webauthn token
systemctl --user is-active linux-id
grep -l 'HID_NAME=linux-id' /sys/class/hidraw/hidraw*/device/uevent
```

---

# Known limitations

- Only `right-index-finger` was enrolled. Press the same finger, flat and firm,
  for 1–2 s.
- **SDDM authenticates serially.** `pam_fprintd` runs before `pam_unix`, so a
  typed password waits up to the configured timeout (4 s here, not the 30 s
  default) before the password check runs. True parallel password+fingerprint
  needs a display manager with separate PAM workers (GDM); the KDE lock screen
  already does this.
- The ELAN sensor is not a wakeup source; it cannot wake the laptop from S3.
- `linux-id`'s token is a **software** authenticator backed by the TPM. It is
  not a hardware security key: malware running as your user while the service is
  active could theoretically ask it to sign. The fingerprint UV prompt is the
  guard.
- `fprintd` may log `<init/otp> timed out waiting for vcom detection` on the
  first attempt after boot. It is harmless; the scan still works.
- `fprint-notify` / "touch the sensor" popups were deliberately **not** used.
  They are unnecessary for SDDM and the lock screen and add noise.
