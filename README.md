# Robo & Kala — Omarchy

Reproducible Linux kernel, rootfs, Unified Kernel Image (UKI), and Secure Boot ESP build pipeline for the **Robo & Kala / Ntmer TW220** (`sc8280xp` / Snapdragon 8cx Gen 3) tablet, targeting **Omarchy 4.6 (`aarch64`)** by default (with optional openSUSE Tumbleweed KDE and Arch Linux ARM targets).

## Hardware Support Status (Omarchy 4.6)

| Subsystem | Status | Implementation Notes |
|---|---|---|
| Internal OLED + touch + brightness | Working | Dual-DSI panel & `atmel_mxt_ts` touch; `1.33333x` seeded scale + `tw220-apply-monitor-scales` (`1x`, `1.25x`, `1.33333x`, `1.6x`, `2x`) |
| GPU (Adreno 690) & video decode | Working | Native `msm` + Vulkan Freedreno + `qcdxkmsuc8280.mbn` / `qcvss8280.mbn` + `clk_ignore_unused`/`pd_ignore_unused` omitted for AOSD deep sleep |
| Wi-Fi & Bluetooth (`WCN6855`) | Working | `ath11k` `TW220` board variant (`qmi-board-id=255`) generated alongside `board-2.bin` |
| USB-C, PD, Alt-Mode DP & battery | Working | Early ADSP (`qcadsp8280.mbn` + `.jsn`) in slim initramfs + `pmic_glink` / `qcom_battmgr` |
| Speakers & internal mics | Working | AudioReach topology + kernel patch `0052` (WSA883x PA <= `23` / Digital <= `84`), UCM2 `TW220.conf` (`PA=21`/`Digital=84`), PipeWire `ntmer-tw220` tuning (`lsp-plugins-lv2` 140 Hz LR4 HPF + `+3 dB` into `-1.0 dBFS` limiter) |
| Compute DSP (`CDSP`) | Working | `qccdsp8280.mbn` started after root mount by `tw220-cdsp.service` (patch `0044`); excluded from initramfs |
| Sensors (`SLPI` SSC) | Working | `qcslpi8280.mbn` + `hexagonrpc` + `libssc` + SSC `iio-sensor-proxy` (`3.9`) + `sensors-rootfs` registry via `tw220-slpi.service` & `hexagonrpcd-sdsp.service` |
| Front IR camera (`ov9234`) & face unlock | Working | `tw220-ir-camera.service` (resets stale media links before routing IR) + PM8350C `ov9234-ir` flood LED + patched `L0adn9/omaface` (`omaface-tw220-mplane.patch`) |
| Front (`gc5035`) & back (`ov13b10`) RGB cameras | Working | Kernel patch `0053` (`camcc-sc8280xp` `clk_rcg2_shared_ops` + orphan parent fix; prevents `titan_top_gdsc` `-110` power-cycle hang) + kernel patch `0054` (`gc5035` even X crop offsets for `SGRBG10` Bayer phase) + kernel patch `0055` (`ov13b10` 30 fps default VTS for full 33.5 ms exposure ceiling and 1.0x default digital gain) + `v4l2loopback` (`v0.15.4`, built by `kernel/build.sh`) + full-FOV 4:3 on-demand relays (`/dev/video50` `Front Camera` `1280x960` on `gc5035` `1296x972` via `omarchy-camera-tuning`, `/dev/video51` `Back Camera` `1600x1200` on `ov13b10` `2104x1560` via `tw220-back-camera-relay.service`) with `ntmer-tw220` CCM/black-level/gamma tuning for Monologue/V4L2/PipeWire apps |
| Tablet mode & detachable keyboard | Working | `cryptob1/omarchy-tablet` + `wvkbd-mobintl` + `ydotool` (`ydotoold-virtual-device` pinned to US QWERTY) + `KB051` pogo dock ID (`3499:1001`) |

---

## Repository Layout

- [`build-all.sh`](build-all.sh) — End-to-end WSL/Linux build orchestrator (`kernel` -> `rootfs` + `initramfs` -> signed `UKI` -> `ESP` -> `.img` / optional `.img.xz`).
- [`kernel/`](kernel/) — Version manifest (`VERSION`), kernel configs (`tw220.config`, `tw220-debug.config`), patch series (`patches/`), `apply-patches.sh`, and `build.sh`.
- [`pkg/`](pkg/) — Arch ARM packaging suite (`linux-tw220`, `tw220-support`, `tw220-sensors`, `wvkbd-mobintl`, `omaface-tw220`, `tw220-keyring`) and `[tw220]` repository builder (`build-all-pkgs.sh`, `build-repo.sh`, `init-repo-key.sh`).
- [`scripts/`](scripts/) — Existing-tablet migration script (`tw220-migrate-to-repo.sh`) and upstream `kernel.org` release checker (`check-upstream-kernel.py`).
- [`.github/workflows/`](.github/workflows/) — Automated daily upstream kernel checker, `testing` repo builder, and manual `testing` -> `stable` promoter.
- [`boot/`](boot/) — MOK generation (`make-mok.sh`), UKI assembly/signing (`make-uki.sh`), ESP layout + single-signature shim trimming (`make-esp.sh`, `shim-keep-signature.py`), USB writer (`write-usb.ps1`), and internal ESP installer (`install-internal-esp.ps1`).
- [`rootfs/`](rootfs/) — Image builder (`make-image.sh`), distro rootfs builders (`prepare-rootfs-omarchy.sh`, `prepare-rootfs-opensuse.sh`, `prepare-rootfs.sh`), hardware overlay (`overlay/`), and Omarchy overlay (`omarchy-overlay/`).
- [`firmware/collect-tw220-firmware.ps1`](firmware/collect-tw220-firmware.ps1) — Read-only Windows collector for Qualcomm `.mbn`/`.jsn` firmware and `sensors-rootfs/` SSC sensor data (placed into git-ignored `firmware/tw220/`).
- [`docs/UPDATES.md`](docs/UPDATES.md) — `[tw220]` pacman repository, on-device MOK-signed UKI updates, existing-tablet migration, and maintainer release guide.
- [`OMARCHY.md`](OMARCHY.md) — Omarchy 4.6 build details, first-boot setup, internal NVMe install, and TW220-specific features.
- [`BRINGUP.md`](BRINGUP.md) — Hardware bring-up runbook, TW220 UEFI Secure Boot notes (`db` / 2023 CA, shim single-signature quirk), and individual manual build steps.

---

## Prerequisites

### Build Host (x86_64 WSL2 Debian/Ubuntu or Linux)
Install cross-compilation, emulation, image, and UEFI signing tools:

```bash
sudo apt-get update && sudo apt-get install -y \
  arch-install-scripts bc bison build-essential curl dosfstools e2fsprogs \
  flex gcc-aarch64-linux-gnu git kmod libarchive-tools libelf-dev \
  libssl-dev parted python3 qemu-user-static binfmt-support sbsigntool \
  systemd-ukify xz-utils openssl patch zstd
```

*(Note: verify `systemd-ukify` provides `ukify` on your distro release.)*

---

## Quick Start

### 1. Collect Firmware & Check Secure Boot (On the TW220 in Windows)
1. **Back up your BitLocker recovery key** (`aka.ms/myrecoverykey`) before modifying EFI boot settings.
2. Run [`firmware/collect-tw220-firmware.ps1`](firmware/collect-tw220-firmware.ps1) from an **elevated** PowerShell on the tablet:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\collect-tw220-firmware.ps1 -Dest $HOME\Desktop\tw220-fw
   ```
   This is strictly read-only on Windows. It extracts `.mbn`/`.jsn` firmware from `DriverStore`, extracts TW220 SSC sensor JSON configs, `socinfo`, `sns_reg.conf`, and Windows FastRPC sensor registry files into `sensors-rootfs\`, writes `MANIFEST.txt`, and reports Secure Boot `db` CA status and BitLocker state.
3. Verify the output shows `db contains 'Microsoft UEFI CA 2023': True` (or `Microsoft Corporation UEFI CA 2011: True`). Stock TW220 firmware often lacks the 2023 CA and rejects Windows' servicing task; see [`BRINGUP.md`](BRINGUP.md#a-on-the-tablet-in-windows-do-this-first) for adding `Microsoft UEFI CA 2023` to `db`.
4. Copy the collected `tw220-fw` folder to your build host at `firmware/tw220/` (git-ignored).

### 2. Stage UEFI Loader Binaries (`$EFIDL`)
[`boot/make-uki.sh`](boot/make-uki.sh) and [`boot/make-esp.sh`](boot/make-esp.sh) expect ARM64 `systemd-boot` and openSUSE `shim` 16.1 binaries under `$RK/dl/efi` (default `~BUILD_USER/rk/dl/efi`, override with `EFIDL=...`):

- `$EFIDL/sd/usr/lib/systemd/boot/efi/linuxaa64.efi.stub`
- `$EFIDL/sd/usr/lib/systemd/boot/efi/systemd-bootaa64.efi`
- `$EFIDL/suse/usr/share/efi/aarch64/shim-opensuse.efi` (signed by `Microsoft UEFI CA 2023` at Authenticode signature index `1`; [`boot/shim-keep-signature.py`](boot/shim-keep-signature.py) strips extra signatures because TW220 UEFI checks only the first signature)
- `$EFIDL/suse/usr/share/efi/aarch64/MokManager.efi`

Extract `linuxaa64.efi.stub` + `systemd-bootaa64.efi` from an Arch/systemd `aarch64` `systemd-boot-efi` package into `$EFIDL/sd`, and `shim-opensuse.efi` + `MokManager.efi` from openSUSE Tumbleweed `aarch64` `shim` into `$EFIDL/suse`. `build-all.sh` validates all four files before starting the build.

### 3. Build the Image
`build-all.sh` defaults to `DISTRO=omarchy` and `TW220_USER=tw220`, auto-detects `BUILD_USER`, generates a MOK in `$KEYDIR` (`$RK/keys`) if absent, clones mainline Linux `v7.4-rc7` into `$RK/linux` if absent, downloads `ArchLinuxARM-aarch64-latest.tar.gz` if absent, and clones `hexagonrpc`, `libssc`, and `iio-sensor-proxy` (`3.9`) if absent.

Set a login/sudo password hash and/or SSH public key (SSH password login is disabled; root login is locked):

```bash
mkdir -p ~/rk/keys
openssl passwd -6 > ~/rk/keys/tw220-user.pwhash
```

Then run the full build as root (inside WSL2 or Linux):

```bash
sudo env PWHASH_FILE="$HOME/rk/keys/tw220-user.pwhash" PUBKEY="$HOME/.ssh/id_ed25519.pub" \
  bash /path/to/robo-kala-omarchy/build-all.sh
```

Useful environment overrides:
- `DISTRO` — `omarchy` (default), `opensuse`, or `arch`
- `TW220_USER` — tablet login username (default `tw220` for `omarchy` and `opensuse`)
- `BUILD_USER` — host user owning `$RK` (default auto-detected via `SUDO_USER` or first regular user)
- `IMG_SIZE` — image size (default auto `>=16G` for Omarchy, `12G` openSUSE, `8G` Arch)
- `EXPORT` — optional output path for compressed `.img.xz`

### 4. Write USB Drive & Install Internal ESP
The TW220 UEFI does not boot directly from USB media; `shim` + `systemd-boot` must live on the internal ESP (`EFI\tw220\` and `EFI\Linux\`) and chain-load the USB root (`PARTLABEL=tw220-root`).

1. Flash the USB drive from an **elevated** Windows PowerShell (`Get-Disk` shows `<n>`):
   ```powershell
   powershell -ExecutionPolicy Bypass -File boot\write-usb.ps1 -DiskNumber <n> -Image \\wsl.localhost\<wsl-distro>\home\<user>\rk\tw220-omarchy.img
   ```
2. Copy `$RK/esp-omarchy` (or `$RK/esp` for `opensuse`/`arch`) onto the tablet, suspend BitLocker briefly, and install the ESP files from an **elevated** PowerShell:
   ```powershell
   Suspend-BitLocker -MountPoint C: -RebootCount 2
   powershell -ExecutionPolicy Bypass -File boot\install-internal-esp.ps1 -Stage .\esp-omarchy -LinuxFirst
   ```
3. Reboot with the USB drive plugged in. Enroll `EFI\tw220\TW220-MOK.cer` in MokManager (verify its serial and SHA-1 fingerprint against `openssl x509 -in ~/rk/keys/MOK.crt -noout -serial -fingerprint -sha1`), then pick **Omarchy** in `systemd-boot`.

### 5. First Boot & Optional Internal NVMe Install
See [`OMARCHY.md`](OMARCHY.md) for completing live-session setup (`tw220-omarchy-firstboot`) and promoting the install to the internal NVMe (`sudo tw220-install-to-internal`).

---

## Optional Post-Install Personal Tweaks
The image intentionally avoids personal workstation settings. On the booted tablet you can configure as desired:
- **Timezone:** `sudo timedatectl set-timezone Region/City`
- **Touchpad natural scroll or custom physical keyboard layout (e.g. Dvorak):** edit `~/.config/hypr/input.lua` (note that `prepare-rootfs-omarchy.sh` already appends a `hl.device({ name = "ydotoold-virtual-device", ... })` block pinning `omarchy-tablet`'s virtual keyboard to US QWERTY so on-screen key injection still works cleanly with alternate physical layouts).
- **IPv6 mDNS SSH delay:** if `ssh tw220.local` stalls on link-local IPv6, connect with `ssh -4 <user>@tw220.local`.
