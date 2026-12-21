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

## Re-apply on the tablet

```bash
cp -r extras/omarchy-tablet/* ~/.local/src/omarchy-tablet/
cd ~/.local/src/omarchy-tablet && ./install.sh --no-deps
hyprctl reload
systemctl --user restart tablet-gestures.service
omarchy-shell -q shell reloadPlugins
```

## Undo on the tablet

```bash
cd ~/.local/src/omarchy-tablet
git checkout -- bin/tablet-gestures hypr/omarchy-tablet.lua shell/plugins/tablet.rail/Main.qml
rm -f bin/tablet-trackpad bin/tablet-trackpad-uinput ~/.local/bin/tablet-trackpad ~/.local/bin/tablet-trackpad-uinput
./install.sh --no-deps
hyprctl reload
systemctl --user restart tablet-gestures.service
omarchy-shell -q shell reloadPlugins
```
