# TW220 `omarchy-tablet` Customizations

Customized overlay files for [`omarchy-tablet`](https://github.com/cryptob1/omarchy-tablet) (based on commit `090c4bf`) deployed to `nic@tw220.local`:

1. **Flat `Omarchy` (`theme`) look full bottom band (`shell/plugins/tablet.rail/Main.qml`)**
   - Enables the workspace pager, contextual key strip (`Esc`, `Tab`, `⇧Tab`, `Ctrl C`, `← ↑ ↓ →`, etc.), Wi-Fi/Bluetooth shortcuts, clock (tap to peek top bar), and CPU/MEM/DISK/BATT/DRAW load meters in the default flat `Omarchy` (`theme`) look (`hasBand`), rendered as a floating Omarchy card matching the rails.
2. **Split thumb keyboard upgrades (`shell/plugins/tablet.rail/Main.qml`)**
   - Adds a one-shot **`Alt`** modifier (`KEY_LEFTALT`) next to `Ctrl` on the left thumb block.
   - Expands the middle block to 11 columns with an **inverted-T `↑ ↓ ← →` D-pad**, **`Del`**, and one-shot **`Sup`** (`Super`) without dropping any existing symbols.
3. **Native Quickshell on-screen trackpad**
   - `bin/tablet-trackpad-uinput`: persistent `/dev/uinput` virtual pointer daemon (zero per-event subprocess overhead; auto-releases held buttons on exit).
   - `bin/tablet-trackpad`: CLI controller (`show|hide|toggle|status`).
   - `shell/plugins/tablet.rail/Main.qml`: rail toggle button (`󰍽`, or long-press the keyboard button in portrait), floating draggable pad (`omarchy-tablet-trackpad` overlay) with speed (`1.0×`/`1.5×`/`2.2×`) & size (`S`/`L`) toggles, 1-finger relative move/tap/double-tap-drag, 2-finger natural scroll & right-click tap, and Left / Drag-Lock / Mid / Right buttons. Automatically pauses the terminal touch shield while open and hides when the hardware keyboard is attached.
   - `bin/tablet-gestures` & `hypr/omarchy-tablet.lua`: ignore gestures on `omarchy-tablet-trackpad` and `omarchy-tablet-band`, and configure overlay stacking + glassy blur.
4. **Seamless screensaver → lock-on-wake → suspend (`shell/plugins/tablet.screenoff/Main.qml`)**
   - Paired with `idle.screensaver = 300` (5 min) and `idle.lock = 630` (10.5 min fallback) in `~/.config/omarchy/shell.json`:
     - **5 min (`300s`)**: Omarchy starts the native `omarchy-screensaver`.
     - **7.5 min (`450s`)**: `lockArmMonitor` arms lock-on-dismiss **without interrupting the screensaver**; any touch/key between 7.5 min and 10 min immediately triggers `omarchy-system-lock` and `omarchy-shell lock scanFace` so face unlock runs automatically.
     - **10 min (`600s`)**: On battery (`Discharging`), suspends directly via `systemctl suspend` (`omarchy-sleep-lock` locks before `s2idle`); on AC power, blanks the OLED (`dpms off`) and locks silently with a 2 s post-blank grace window (`blankGraceMs`) + `wakeMonitor` so the compositor bounce doesn't re-light the lock screen (and re-checks every 5 min so unplugging later still suspends). Waking from DPMS blank or suspend calls `omarchy-shell lock wake` to start face unlock automatically.
     - **20 s locked-screen timeout (`lockedTimeoutSeconds`)**: Manual locks or accidental lock-screen wakes blank promptly (and suspend 5 min later on battery).
   - Respects Wayland inhibitors, D-Bus `org.freedesktop.ScreenSaver` inhibitors, `stay-awake`, `suspend-off`, and `omarchy-sleep-disabled`.
5. **Auto-reapply `omaface` wake auto-scan after updates (`hooks/post-update.d/z-omaface-autoscan`)**
   - Installed to `~/.config/omarchy/hooks/post-update.d/z-omaface-autoscan` so it runs right after `post-update.d/omaface` whenever `omarchy update` triggers an `omaface sync` rebuild.
   - Idempotently re-applies `faceAutoScanOnSecure`, `lock.wake()` auto-scan, `lock.scanFace()`, and `lockIdleMonitor` wake to `~/.config/omarchy/plugins/io.github.l0adn9.omaface/Service.qml`, restarts `omarchy-shell`, and verifies `omarchy-shell lock scanFace` (rolling back to `Service.qml.bak.pre-autoscan` on any mismatch or IPC failure).

## Re-apply on the tablet

```bash
cp -r extras/omarchy-tablet/* ~/.local/src/omarchy-tablet/
install -m 0755 extras/omarchy-tablet/hooks/post-update.d/z-omaface-autoscan ~/.config/omarchy/hooks/post-update.d/z-omaface-autoscan
cd ~/.local/src/omarchy-tablet && ./install.sh --no-deps
hyprctl reload
systemctl --user restart tablet-gestures.service
omarchy-shell -q shell reloadPlugins
bash ~/.config/omarchy/hooks/post-update.d/z-omaface-autoscan
```

## Undo on the tablet

```bash
cd ~/.local/src/omarchy-tablet
git checkout -- bin/tablet-gestures hypr/omarchy-tablet.lua shell/plugins/tablet.rail/Main.qml shell/plugins/tablet.screenoff/Main.qml
rm -f bin/tablet-trackpad bin/tablet-trackpad-uinput ~/.local/bin/tablet-trackpad ~/.local/bin/tablet-trackpad-uinput ~/.config/omarchy/hooks/post-update.d/z-omaface-autoscan
./install.sh --no-deps
hyprctl reload
systemctl --user restart tablet-gestures.service
omarchy-shell -q shell reloadPlugins
```
