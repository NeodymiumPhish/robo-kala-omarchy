# TW220 bring-up runbook

Goal of phase 1: boot our kernel with its root filesystem **on a USB drive**,
with SSH, then bring up the internal display and backlight. **Status
2026-12-15: done.** The console and login prompt show on the internal panel,
and brightness control is accepted.

Windows' partitions are not modified. The TW220 firmware can't boot from USB, so
the boot files (shim, MokManager, systemd-boot, UKI) go on the internal EFI
partition next to Windows' (section C). The changes to the tablet are: one
certificate added to Secure Boot db, one MOK certificate, one firmware boot
entry, and the files under `EFI\tw220`, `EFI\Linux` and `loader` on the EFI partition.

Build host: a WSL2 or Linux x86_64 host (work dir `~/rk`).
Device: Robo & Kala / Ntmer TW220 (Snapdragon 8cx Gen 3, SC8280XP).

---

## A. On the tablet, in Windows (do this first)

1. **Save the BitLocker recovery key** if BitLocker is on (aka.ms/myrecoverykey,
   or print it). Changing boot paths can trigger a recovery prompt.
2. Copy `firmware/collect-tw220-firmware.ps1` to the tablet. Run it from an
   **elevated** PowerShell:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\collect-tw220-firmware.ps1 -Dest $HOME\Desktop\tw220-fw
   ```
   It is read-only. It copies 5 `.mbn` firmware files (+ `.jsn` maps) plus TW220 SSC sensor files into `sensors-rootfs\` and prints:
   - `Secure Boot enabled: True`
   - `db contains 'Microsoft UEFI CA 2023'`. The openSUSE shim we use is signed by
     **both** the 2011 and 2023 Microsoft UEFI CAs, so either one being `True` is enough.
     If **both** are `False` (the TW220 ships this way: db holds only the
     Windows PCA 2011, and Secure Boot can't be turned off), the Microsoft UEFI
     CA 2023 has to be added to db.

     **Windows' own servicing task won't do it on this tablet.** With
     `AvailableUpdates = 0x1000`, the Secure-Boot-Update task (`TpmTasks.dll`)
     applies known issue KI_10 to 8cx-family Snapdragon chips. It skips every db
     update when the firmware variable `UefiSecAppVersionRT` is missing, and the
     TW220 doesn't have it. It also logs event 1803 (no OEM-signed KEK).

     What worked on 2026-12-15 was writing Microsoft's own signed, KEK-authenticated update
     (`DBUpdate3P2023`, the same payload the task would have used) by hand, with
     BitLocker suspended first:
     ```powershell
     Suspend-BitLocker -MountPoint C: -RebootCount 3
     Set-SecureBootUEFI -Name db -Time 2010-03-06T19:17:21Z -ContentFilePath content -SignedFilePath sig.p7 -AppendWrite
     ```
     Back up PK/KEK/db/dbx first (`Get-SecureBootUEFI -Name db -OutputFilePath …`).
     The risk is that the Qualcomm firmware writes the variable wrongly; it didn't
     here, and the change survived reboots. This can't be undone from Windows:
     removing a db entry needs a KEK-signed update.
3. Copy the `tw220-fw` folder to the desktop as
   `robo-kala-omarchy\firmware\tw220\`. Don't commit it to git: it's
   Qualcomm/vendor firmware, and `firmware/tw220/` is git-ignored.

## B. On the desktop (build)

One command, from Windows (it rebuilds only what changed):

```powershell
wsl -d <wsl-distro> -u root -- bash /path/to/robo-kala-omarchy/build-all.sh
```

It defaults to **Omarchy 4.6** (`DISTRO=omarchy`) into `~/rk/tw220-omarchy.img` (auto-sized `>=16G`).
`DISTRO=opensuse` builds **openSUSE Tumbleweed with KDE Plasma** into `~/rk/tw220-suse.img` (`12G`), and `DISTRO=arch`
builds the earlier Arch Linux ARM test system into `~/rk/tw220-usb.img` (`8G`).
Set `EXPORT=/mnt/c/.../file.img.xz` to also write a compressed copy.

openSUSE specifics (`rootfs/prepare-rootfs-opensuse.sh`):
- Starts from openSUSE's `openSUSE-Tumbleweed-ARM-KDE.aarch64-rootfs.aarch64.tar.xz`
  (download from download.opensuse.org/ports/aarch64/tumbleweed/appliances/ into
  `~/rk/dl/opensuse/` and check its `.sha256`).
- Removes and locks `kernel-default`: only our MOK-signed UKI (kernel + TW220 DTB)
  can boot under Secure Boot.
- Login user defaults to `tw220` (`TW220_USER`; wheel; sudo asks for your own password). Give the password
  as a SHA-512 crypt hash: `openssl passwd -6 > ~/rk/keys/tw220-user.pwhash`,
  then `PWHASH_FILE=$HOME/rk/keys/tw220-user.pwhash`. Root is locked;
  SSH is key-only.
- The dracut initramfs holds only the USB-C/ADSP chain (about 24 MB). Without
  that, the UKI outgrows the 260 MB internal EFI partition.
- Patch `0044` fixes `CDSP` boot via `cx`/`mxc` proxy power domains and `tw220-cdsp.service` starts it once `/` is mounted; keep `qccdsp8280.mbn` and `qcslpi8280.mbn` out of the initramfs, and keep `tw220-slpi.service` disabled unless `hexagonrpcd` + sensor registry are configured (otherwise `SLPI` blocks `AOSD`).
- `rootfs/overlay` also loads `system_heap` (`/etc/modules-load.d/tw220-camera.conf`), sets `/dev/dma_heap/system` `0660` group `video` (`/etc/udev/rules.d/60-tw220-dma-heap.rules`) for `libcamera`, and enables all `DISPLAY_PORT_RX_0/1` + `HiFi` ALSA UCM routing in `HiFi.conf`.

```powershell
wsl -d <wsl-distro> -u root -- env PWHASH_FILE=/home/<user>/rk/keys/tw220-user.pwhash PUBKEY=/mnt/c/<path>/id_ed25519.pub bash /path/to/robo-kala-omarchy/build-all.sh
``` **Rerun it after copying the
firmware to `firmware\tw220\`:** the ADSP firmware goes into the initramfs,
because VBUS and orientation on the USB-C ports (where the root drive sits)
run through the ADSP (`pmic_glink`).

The individual steps, if you need them, all in WSL (`wsl -d <wsl-distro>`), with the project at `/path/to/robo-kala-omarchy` (`$P`):

```bash
P=/path/to/robo-kala-omarchy
# kernel (v7.4-rc7 cloned into ~/rk/linux)
bash $P/kernel/apply-patches.sh ~/rk/linux       # idempotent
bash $P/kernel/build.sh ~/rk/linux                # Image + modules + dtb -> ~/rk/linux/out
# rootfs + initramfs (as root; reruns are incremental)
sudo bash $P/rootfs/prepare-rootfs.sh ~/rk/rootfs ~/rk/linux/out ~/.ssh/id_ed25519.pub
# UKI + ESP + image
KVER=$(cat ~/rk/linux/out/kernelrelease)
bash $P/boot/make-uki.sh ~/rk/linux/out ~/rk/rootfs/boot/initramfs-$KVER.img ~/rk/tw220-$KVER.efi
bash $P/boot/make-esp.sh ~/rk/esp ~/rk/tw220-$KVER.efi
sudo bash $P/rootfs/make-image.sh ~/rk/tw220-usb.img ~/rk/esp ~/rk/rootfs 8G
```
(Use `wsl -u root` instead of sudo if sudo prompts for a password.)

Write the image to a USB drive (8 GB+ for Arch, 12 GB+ for openSUSE, 16 GB+ for Omarchy) with `boot\write-usb.ps1` from
an **elevated** PowerShell (`Get-Disk` shows the disk number; only USB disks
are accepted, and it asks you to type ERASE):
```
powershell -ExecutionPolicy Bypass -File boot\write-usb.ps1 -DiskNumber <n> -Image \\wsl.localhost\<wsl-distro>\home\<user>\rk\tw220-omarchy.img
powershell -ExecutionPolicy Bypass -File boot\write-usb.ps1 -DiskNumber <n> -Image \\wsl.localhost\<wsl-distro>\home\<user>\rk\tw220-omarchy.img -VerifyOnly
```
It writes the uncompressed image with the
partition table last, then reads the drive back and compares. The log is in
`Downloads\tw220-write-usb.log`. Rufus and Etcher failed with a write error on
2026-12-15: once the image's EFI partition is on the stick, Windows mounts it
and blocks raw writes to it. The `.xz` in Downloads is for flashing from
another machine.
A USB-C drive, or a hub with Ethernet, works best: the pogo keyboard dock uses
the pogo port, not USB-C. If the drive doesn't appear without the ADSP firmware,
use a **self-powered** USB-C hub (USB 2 data works without the ADSP).

## C. First boot

### What this firmware does (TW220 firmware 6.0.230710, found 2026-12-15)

- **It doesn't boot from USB.** A boot entry pointing at the stick, and the
  stick in the firmware boot menu, are both ignored: the measured-boot log
  (`C:\Windows\Logs\MeasuredBoot\*.log`) shows no USB access at all. The
  Windows "Use a device" option never appears.
- **It ignores BootNext** (`bcdedit /bootsequence`). Only BootOrder counts.
- **It checks only the first Authenticode signature.** openSUSE's shim 16.1 has
  three (MS UEFI CA 2011, MS UEFI CA 2023, openSUSE); the first is the 2011 one,
  which isn't in db, so the shim is rejected silently and Windows boots.
  `boot/make-esp.sh` keeps only the 2023 signature
  (`boot/shim-keep-signature.py <in> <out> 1`). The signed hash is unchanged.

So the boot files live on the **internal** EFI partition, and only the root
filesystem is on USB (the kernel finds it by `PARTLABEL=tw220-root`).

### Steps

1. Build (section B) and write the USB drive; plug it into the tablet.
2. Copy the ESP staging folder (`~/rk/esp` in WSL) to the tablet, and run from
   an **elevated** Windows PowerShell:
   ```powershell
   Suspend-BitLocker -MountPoint C: -RebootCount 2
   powershell -ExecutionPolicy Bypass -File install-internal-esp.ps1 -Stage .\esp -LinuxFirst
   ```
   It copies `EFI\tw220\` (shim, MokManager, systemd-boot as `grub.efi`, the
   MOK certificate), `EFI\Linux\*.efi` and `loader\loader.conf` with hash
   checks, creates the "TW220 Linux" firmware entry for
   `\EFI\tw220\shimaa64.efi`, and puts it first in BootOrder. Windows' own
   files are not touched. The entry id is saved in
   `%USERPROFILE%\tw220-secureboot-backup\linux-boot-entry-id.txt`.
3. Reboot. shim starts; because our MOK isn't enrolled yet, it opens **MokManager**:
   *Enroll key from disk → (EFI partition) → EFI → tw220 → TW220-MOK.cer → Continue → Yes → Reboot*.
   MokManager displays the certificate's serial and **SHA-1** fingerprint; verify them
   against your generated `~/rk/keys/MOK.crt` using:
   `openssl x509 -in ~/rk/keys/MOK.crt -noout -serial -fingerprint -sha1`
4. systemd-boot shows the TW220 UKI and **Windows 11** (10 s timeout). Linux is
   the default; pick Windows there to boot Windows.
5. Network: a USB-C Ethernet dongle gets DHCP automatically (NetworkManager). For
   Wi-Fi: `nmcli dev wifi connect <SSID> --ask` on the console.
6. Find the tablet's IP on the router (hostname `tw220`), then from the desktop:
   `ssh -i ~/.ssh/id_ed25519 <user>@<ip>` (or `alarm@<ip>` on the minimal `DISTRO=arch`
   image; Omarchy and openSUSE use `TW220_USER`, default `tw220`). Password login
   over SSH is off (`/etc/ssh/sshd_config.d/10-tw220.conf`). If testing the bare
   `DISTRO=arch` image, the default password for `alarm` is `alarm`: **change it** with `passwd`.

To make Windows the default again: `bcdedit /set {fwbootmgr} displayorder {bootmgr} /addfirst`.

## D. Display bring-up loop

On the tablet: `sudo tw220-diag` (or `sudo tw220-diag --bl-test` once the panel lights up).
Copy the tarball back (`scp`), and the next kernel/DT iteration is built from it.
Decision tree (research/README.md §1.5):

| Symptom | First thing to try |
|---|---|
| Everything looks fine (DSI bound, rails and GPIOs up, backlight registered) but the panel stays black | With `qcom,sync-dual-dsi`, msm drops commands sent on DSI0 and sends both links on the DSI1 call: the panel driver must send each command to dsi[0] **then** dsi[1] (`mipi_dsi_dual*` helpers). This was the TW220's bug, fixed in patch 0020. |
| `devices_deferred` lists the panel/DSI | Missing supply or GPIO: check `regulators.txt`, then the DT |
| DCS writes fail `-110` | Power order or LP/HS: check panel rails on, and the reset pin is 109 |
| Panel lights, only half the screen | The gaokun 7.2.8 dual-DSI PLL regression (see research/README.md §1.4) |
| Panel stays dark, no errors | Enable `vreg_panel_aux` (PMIC GPIO 9) in the display dtsi |
| Flicker when changing brightness | Make sure patch 0010 (gaokun DSI link-clock fix) is applied |

To iterate on just the DTB or panel module, rebuild only those parts
(`kernel/build.sh ~/rk/linux qcom/sc8280xp-ntmer-tw220.dtb modules`), then rerun
`make-uki.sh` and copy the new UKI to the **internal** ESP (`EFI\Linux\`),
with `install-internal-esp.ps1` from Windows or by mounting the internal EFI
partition from Linux. For the panel module alone, copying the `.ko` to
`/lib/modules/$(uname -r)/kernel/drivers/gpu/drm/panel/` and rebooting is enough.

## E. Internal install next to Windows (done 2026-12-16)

The TW220 now runs openSUSE from the internal NVMe; the USB stick is only a fallback.

| # | Partition | Size | Notes |
|---|---|---|---|
| p1 | Microsoft reserved | 16 MiB | |
| p2 | EFI system (shared) | 260 MiB | shim, MokManager, systemd-boot, both UKIs; ~20 MiB free |
| p3 | Windows recovery | 1000 MiB | |
| p4 | C: (BitLocker) | 275.7 GiB | shrunk by 200 GiB |
| p5 | `tw220-linux`, Linux root (ARM-64), ext4 | 200 GiB | openSUSE |

Steps taken:

1. **Windows, over SSH:** `powercfg /h off`, `diskpart` `shrink querymax` (331 GB available), then
   `shrink desired=204800`. After that, `powercfg /h on` and `Repair-Volume -DriveLetter C -Scan` (no errors).
   BitLocker stayed on throughout. Have the recovery key available somewhere else first.
2. **Linux, booted from the stick:** `sgdisk -n 5:0:0 -t 5:8305 -c 5:tw220-linux /dev/nvme0n1`, then
   `mkfs.ext4 -L tw220-linux`, then `rsync -aHAXx --numeric-ids / /mnt/int/`. Then edit the copy's `fstab`: root
   becomes `PARTLABEL=tw220-linux`, and `/efi` becomes the internal ESP by UUID.
3. **Boot:** `build-all.sh` also writes `~/rk/tw220-<kver>-internal.efi` (`root=PARTLABEL=tw220-linux`). Copy it to
   `EFI\Linux\tw220-opensuse-internal.efi` and set `default tw220-opensuse-internal.efi` in `loader\loader.conf`.
   The stick UKI (`tw220-opensuse.efi`) stays as the fallback entry.
4. The initramfs **must** include `phy_qcom_qmp_pcie`: the NVMe sits behind PCIe and the PHY is a module.
   Without it the internal boot hangs on a blank screen waiting for root.
5. Swap is zram (`zram-generator`, `/etc/systemd/zram-generator.conf`, needs `CONFIG_ZRAM`).
6. KDE stores Wi-Fi passwords per user. Tick "All users may connect" and "Store password for all users", or
   the tablet only joins Wi-Fi after login.

Updating the kernel: run `build-all.sh`, then copy both UKIs to the internal ESP. The ESP is too small for a
temporary copy, so overwrite in place. Copy `rootfs-suse/usr/lib/modules/<kver>` to `/usr/lib/modules` on the tablet.

Undo: delete p5 (`sgdisk -d 5`), extend C: from Windows Disk Management, delete
`tw220-opensuse-internal.efi`, and set `loader.conf` back to `default tw220-opensuse.efi`.

## Undo

- Remove the MOK: boot shim → MokManager → *Delete MOK*, or from Linux:
  `mokutil --delete TW220-MOK.cer` and confirm at the next boot.
- Windows first again: `bcdedit /set {fwbootmgr} displayorder {bootmgr} /addfirst`.
- Remove Linux's boot files and entry (elevated): `mountvol S: /S`, delete
  `S:\EFI\tw220`, `S:\EFI\Linux` and `S:\loader`, `mountvol S: /D`, then
  `bcdedit /delete <id from linux-boot-entry-id.txt>`.
- The db certificate (Microsoft UEFI CA 2023) stays; it's the same one
  Microsoft is rolling out to all PCs.
