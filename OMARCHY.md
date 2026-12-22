# Omarchy 4.6 on the Robo & Kala / Ntmer TW220

This documents the pre-configured **Omarchy 4.6 (`stable`, `aarch64`)** build for the TW220 (`sc8280xp`), integrating:

- **Kernel `7.4.0-rc7-tw220+` + DTB:** USB-C PD/Alt-Mode, dual-DSI OLED panel/touch/backlight, Adreno 690 GPU (`qcdxkmsuc8280.mbn`) + video codec (`qcvss8280.mbn`), `WCN6855` Wi-Fi (`board-2.bin` with `TW220` variant), AudioReach + UCM2 `TW220.conf` + kernel patch `0052` (WSA883x PA gain cap `<= 23` / `RX Digital <= 84`, UCM defaults `PA=21`/`Digital=84`), `ntmer-tw220` PipeWire speaker tuning (`lsp-plugins-lv2` 140 Hz LR4 HPF + `+3 dB` into `-1.0 dBFS` limiter), `CDSP` (`tw220-cdsp.service`), `SLPI` SSC sensors (`hexagonrpc` + `libssc` + `iio-sensor-proxy` `3.9` + Windows `sensors-rootfs`), kernel patch `0053` (`camcc-sc8280xp` `clk_rcg2_shared_ops` + orphan `DT_SLEEP_CLK`/`DT_BI_TCXO_AO` parent fix + `camcc_sleep_clk` kept enabled via `critical_cbcrs` + `CLK_IGNORE_UNUSED` instead of `CLK_IS_CRITICAL`, preventing `titan_top_gdsc` `-110` camera power-cycle hangs without pinning `mmcx` across `s2idle`), kernel patch `0054` (`gc5035` even crop X offsets so all modes match `SGRBG10`), kernel patch `0055` (`ov13b10` defaults binned `2104x1560`/`2080x1170` modes to `OV13B10_VTS_30FPS` for a 33.5 ms exposure ceiling and sets `OV13B10_DGTL_GAIN_DEFAULT=1024` / 1.0x to eliminate indoor grain), out-of-tree `v4l2loopback` (`v0.15.4`, built by `kernel/build.sh`), and front `ov9234` IR camera + PM8350C `ov9234-ir` flood LED (`tw220-ir-camera.service`).
- **RGB cameras & Monologue / V4L2 apps:** `v4l2loopback` exposes `/dev/video50` (`Front Camera`, `gc5035`, `1280x960` 4:3 from `1296x972`, natively managed by `omarchy-camera-tuning`, `omarchy-camera`, and the `omarchy.camera` bar panel) and `/dev/video51` (`Back Camera`, `ov13b10`, `1600x1200` 4:3 from `2104x1560`, managed by `tw220-back-camera-relay.service` + `tw220-back-camera-guard.service`). Both use full-FOV 4:3 relay defaults to avoid `ov13b10`'s cropped `1364x768_120fps` mode (8.25 ms exposure cap) and `DebayerEGL`'s non-centered 16:9 crop on `gc5035`. Both run on-demand via `V4L2_EVENT_PRI_CLIENT_USAGE` (0% idle CPU) with `ntmer-tw220` software ISP IPA YAMLs (`gc5035.yaml`, `ov13b10.yaml`: `blackLevel: 4096`, two-illuminant `3000 K`/`6500 K` sRGB CCM, `gamma=2.0`, `contrast=1.05`, `saturation=1.15`), `TAG+="uaccess"` on `/dev/dma_heap/system`, and `/etc/wireplumber/wireplumber.conf.d/50-tw220-cameras.conf` disabling WirePlumber's raw `monitor.libcamera` and `platform-ac5a000.camss` nodes so V4L2 apps (like Monologue) and `omaface` IR coexist cleanly. `tw220-ir-camera prepare` resets stale media links (`media-ctl -r`) before enabling IR routes. *(Note: because `mkinitcpio`'s `90-tw220.conf` bundles `drivers/clk/*`, updating `camcc-sc8280xp.ko` on an existing install requires rebuilding the initramfs and MOK-signed UKI on `/efi/EFI/Linux/`. Sensor modules such as `gc5035.ko` and `ov13b10.ko` are not in the initramfs.)*
- **Display scaling (`1.33333x` default + curated presets):** `~/.local/state/omarchy/monitors/settings` is seeded with `1.33333` for `DSI-1`, `tw220-apply-monitor-scales` sets the Omarchy display scale presets to `1x`, `1.25x`, `1.33333x`, `1.6x`, and `2x`, and `/etc/pacman.d/hooks/95-tw220-monitor-scales.hook` reapplies those presets after Omarchy package updates.
- **[`cryptob1/omarchy-tablet`](https://github.com/cryptob1/omarchy-tablet):** staged offline for `TW220_USER` (default `tw220`) with `wvkbd-mobintl`, `ydotool`, TW220 detachable keyboard `KB051` USB ID (`3499:1001`) in `~/.config/tablet-mode/keyboards`, and `ydotoold-virtual-device` pinned to US QWERTY in `~/.config/hypr/input.lua`. In tablet mode, the left rail buttons map to: `<` (lower-left) = App Back (hold = App Forward), `←` (under volume rocker) = previous workspace, and `→` (below scroll strip) = next workspace.
- **[`L0adn9/omaface`](https://github.com/L0adn9/omaface):** pre-built with `omaface-tw220-mplane.patch` (`V4L2_CAP_VIDEO_CAPTURE_MPLANE` + `1296x734` `Y16` + `/usr/local/bin/tw220-ir-camera` media pipeline setup), `/etc/omaface/config`, `omaface@.service.d/10-tw220.conf`, and verified ONNX/TFLite models.
- **Safe package filtering & `[tw220]` repository:** Stock Arch/Omarchy kernels, `limine`, and Qualcomm first-boot hooks that overwrite UKIs, pass `clk_ignore_unused`/`pd_ignore_unused`, or blacklist `qcom_q6v5_pas` are intentionally omitted and blocked via `IgnorePkg`. All TW220 customizations (`linux-tw220`, `tw220-support`, `tw220-sensors`, `wvkbd-mobintl`, `omaface-tw220`, `tw220-keyring`) are packaged for the `[tw220]` pacman repository with automatic on-device MOK-signed UKI rebuilds and ESP rollback (`95-tw220-uki.hook` -> `tw220-rebuild-uki`). See [`docs/UPDATES.md`](docs/UPDATES.md).

---

## Option A — Test from a USB drive first (safe, non-destructive)

1. Flash the built image (`tw220-omarchy.img`) to a USB flash drive or USB-C SSD using [`boot/write-usb.ps1`](boot/write-usb.ps1):
   ```powershell
   powershell -ExecutionPolicy Bypass -File boot\write-usb.ps1 -DiskNumber <n> -Image \\wsl.localhost\<wsl-distro>\home\<user>\rk\tw220-omarchy.img
   ```
   Remember: TW220 UEFI does **not** boot directly from USB media; `systemd-boot` on the internal ESP (`/dev/nvme0n1p2`) loads any UKI in `EFI\Linux\*.efi` on the internal ESP, and the USB UKI (`ROOT=PARTLABEL=tw220-root`) mounts the USB root partition.
   - Use [`boot/install-internal-esp.ps1`](boot/install-internal-esp.ps1) on a fresh setup, or check free space on `/efi` first (`df -h /efi`) before copying `tw220-7.4.0-rc7-tw220+-omarchy-usb.efi` manually because the internal ESP is 260 MiB.
2. Boot the USB Omarchy entry in `systemd-boot` (`Omarchy (TW220, 7.4.0-rc7-tw220+)`), log in via `greetd` as `<user>` (default `tw220`, or whatever `TW220_USER` you built with), open Ghostty, and finish the live-session wiring once:

```bash
tw220-omarchy-firstboot
```

That script enables `ydotool.service`, runs `~/.local/src/omarchy-tablet/install.sh --no-deps`, starts `tablet-gestures`, `tablet-mode-watch`, and `tablet-rotate`, enables TW220 speaker tuning (`omarchy-audio-tuning on`) and Front/Back camera relays (`omarchy-camera-tuning on`, `tw220-back-camera-relay.service`, `tw220-back-camera-guard.service`), verifies `ov9234` via `omaface-engine probe`, runs `omaface setup`, installs `L0adn9/omaface-widget`, and prompts to run `omaface enroll`.

---

## Option B — Install onto internal NVMe (`PARTLABEL=tw220-linux`)

Once tested from USB (or directly from the live USB session), shrink Windows `C:` if needed and create the `tw220-linux` partition as described in [`BRINGUP.md`](BRINGUP.md#e-internal-install-next-to-windows), then promote the installation onto `/dev/nvme0n1p5` (`PARTLABEL=tw220-linux`):

```bash
sudo tw220-install-to-internal
```

What `tw220-install-to-internal` does:
1. Refuses to run if `/` is already on `/dev/nvme0n1*`.
2. Formats `PARTLABEL=tw220-linux` (`ext4`, label `tw220-linux`) and rsyncs the running Omarchy root filesystem onto it.
3. Writes `/etc/fstab` with `PARTLABEL=tw220-linux` for `/` and the internal ESP UUID for `/efi`.
4. Backs up any existing `/efi/EFI/Linux/*.efi` files to `/root/efi-backup-*` on the new internal root, removes them from `/efi/EFI/Linux/` so the 260 MiB ESP stays well under capacity, writes `/etc/tw220/uki.conf` for `PARTLABEL=tw220-linux`, and installs + SHA256-verifies `tw220-omarchy-internal.efi` (never touching `EFI\Microsoft`, `EFI\Boot`, or `EFI\tw220`).

After it finishes: `sudo reboot`, unplug the USB drive, and select `Omarchy internal` in `systemd-boot`.

To enable automatic on-device signed kernel updates on future `omarchy update` runs, import your enrolled MOK (or generate a per-device MOK) as described in [`docs/UPDATES.md`](docs/UPDATES.md).

---

## Optional Post-Install Tweaks

- **Timezone:** `sudo timedatectl set-timezone Region/City`
- **Touchpad natural scrolling / physical keyboard layout:** edit `~/.config/hypr/input.lua` (`prepare-rootfs-omarchy.sh` already pins `ydotoold-virtual-device` to US QWERTY so virtual keyboard input stays unaffected if you switch physical layouts).
- **Monologue back camera preview mirror:** Monologue's single global preview mirror toggle (`M` or the bottom-right icon) mirrors both cameras in live preview (recordings stay unmirrored). Press `M` when using `Back Camera` so the preview is unmirrored.
- **IPv6 mDNS SSH workaround:** use `ssh -4 <user>@tw220.local` if local IPv6 resolution stalls.
