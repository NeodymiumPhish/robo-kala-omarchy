# TW220 Pacman Repository & Automated Kernel Updates

All TW220 customizations for Omarchy 4.6 (`aarch64`) are packaged into a custom pacman repository (`[tw220]`) hosted on GitHub Releases (`NeodymiumPhish/robo-kala-omarchy`):

| Package | Contents |
|---|---|
| `linux-tw220` | Patched Linux kernel (`vmlinuz`), `sc8280xp-ntmer-tw220.dtb`, stripped modules, and out-of-tree `v4l2loopback` |
| `tw220-support` | Hardware overlays (UCM2, PipeWire speaker tuning, libcamera IPA YAMLs, WirePlumber camera rule, systemd units, udev rules, `90-tw220.conf`, display scale hook, `tw220-rebuild-uki`, `tw220-mok-init`, `95-tw220-uki.hook`) |
| `tw220-sensors` | Qualcomm SSC sensor daemon (`hexagonrpc` + SSC-enabled `iio-sensor-proxy` at `/usr/lib/tw220/iio-sensor-proxy`, using system `libssc`) |
| `wvkbd-mobintl` | Wayland on-screen keyboard (`mobintl` layout) for `omarchy-tablet` |
| `omaface-tw220` | `L0adn9/omaface` patched with `omaface-tw220-mplane.patch` + verified models + automatic OpenCV rebuild hook |
| `tw220-keyring` | PGP public keyring for verifying `[tw220]` packages and repository metadata |

### Why UKIs are assembled & signed on-device

1. **Proprietary firmware stays local:** The slim initramfs bundles Windows-extracted Qualcomm ADSP firmware (`qcadsp8280.mbn`, `.jsn`) from `/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/`, which cannot be redistributed in public UKIs.
2. **Per-device MOK Secure Boot:** TW220 enforces Secure Boot. On every `linux-tw220` upgrade, `95-tw220-uki.hook` runs `tw220-rebuild-uki` to assemble the slim initramfs + UKI and sign it with the tablet's local MOK (`/etc/tw220/keys/MOK.{key,crt}`).
3. **260 MiB ESP safety & rollback:** Before writing the new UKI to `/efi/EFI/Linux/tw220-omarchy-internal.efi`, `tw220-rebuild-uki` checks ESP free space, rotates the previous working UKI into `tw220-omarchy-previous.efi` (selectable in `systemd-boot` if a new kernel regresses), and SHA-256 verifies the written file.
4. **Accurate `omarchy update` reboot prompts:** Because `linux-tw220` owns `/usr/lib/modules/<kver>/modules.builtin` (while omitting `pkgbase` so stock `mkinitcpio` hooks stay out of the way), `omarchy-update-restart` prompts for a kernel reboot *only* when `linux-tw220` actually upgraded.

---

## For Users: Migrating an Existing TW220 Install

If your tablet was installed before `[tw220]` packaging was introduced, run the one-time migration script on the tablet:

```bash
sudo bash scripts/tw220-migrate-to-repo.sh
```

Useful flags:
- `--testing` — subscribe to `repo-testing-aarch64` instead of `repo-stable-aarch64`
- `--local-repo /path/to/repo/aarch64` — install from a locally built repository directory
- `--mok-dir /path/to/keys` — import an already-enrolled `MOK.key` + `MOK.crt` into `/etc/tw220/keys`

### Setting up on-device MOK signing (one-time)

- **If you already enrolled your build host's MOK during initial bring-up (fastest):**
  Copy `MOK.key` and `MOK.crt` temporarily onto the tablet and import them:
  ```bash
  sudo tw220-mok-init --import /path/to/keys
  sudo tw220-rebuild-uki
  ```
- **Or generate a fresh per-device MOK on the tablet:**
  ```bash
  sudo tw220-mok-init
  ```
  Enroll `/efi/EFI/tw220/TW220-LOCAL-MOK.cer` once in MokManager on reboot, then run `sudo tw220-rebuild-uki`.

After that, routine updates are simply:

```bash
omarchy update
```

### Rolling back a kernel update

If a new `linux-tw220` release fails to boot:
1. Select **`tw220-omarchy-previous.efi`** (the previous kernel entry) in `systemd-boot`.
2. Downgrade `linux-tw220` from `/var/cache/pacman/pkg/` (e.g. `sudo pacman -U /var/cache/pacman/pkg/linux-tw220-<old>.pkg.tar.zst`), which triggers `tw220-rebuild-uki` automatically.

---

## For Maintainers: Publishing & Automating Updates

### 1. One-time GPG repo signing key setup

```bash
bash pkg/init-repo-key.sh
```

This generates an Ed25519 signing key under `~/rk/keys/repo-gpg/` (never commit the private key!) and writes the public keyring into `pkg/tw220-keyring/`. Commit `pkg/tw220-keyring/` and upload the two GitHub Actions secrets printed by the script:

```bash
gh secret set TW220_GPG_FPR --body '<FPR>'
gh secret set TW220_GPG_PRIVATE_KEY < ~/rk/keys/repo-gpg/tw220-repo-private.asc
```

### 2. Automated upstream kernel tracking

- **`.github/workflows/upstream-kernel-check.yml`** runs daily (`scripts/check-upstream-kernel.py` against `kernel.org/releases.json`):
  - **Same `KERNEL_SERIES` (e.g. `7.4` -> `7.4.1`, `7.4.2`):** applies `kernel/patches/*.patch` and cross-compiles `Image`, `modules`, `sc8280xp-ntmer-tw220.dtb`, and `v4l2loopback`.
    - Clean build -> opens a PR bumping `kernel/VERSION` and `pkg/linux-tw220/PKGBUILD`.
    - Patch/compile failure -> opens an issue with the failing patch and build log.
  - **New major series (e.g. `7.5`):** runs a patch dry-run and opens a tracking issue listing which patches need rebasing or can be dropped.

### 3. Building & promoting `testing` -> `stable`

- **`.github/workflows/build-repo.yml`** builds `linux-tw220`, `tw220-support`, `tw220-keyring`, `tw220-sensors`, `wvkbd-mobintl`, and `omaface-tw220` on pushes to `main` and publishes them to the **`repo-testing-aarch64`** GitHub Release.
- Boot-test the update on TW220 hardware (`testing` channel).
- Run **`.github/workflows/promote-stable.yml`** (`workflow_dispatch`, typing `promote`) to copy the verified packages and signed DB to **`repo-stable-aarch64`**.

### 4. Building packages locally in WSL/Linux

```bash
sudo env BUILD_USER=$USER RK=$HOME/rk \
  bash pkg/build-all-pkgs.sh "$HOME/rk/linux/out" "$HOME/rk/rootfs-omarchy" "$HOME/rk/repo/aarch64"
```
