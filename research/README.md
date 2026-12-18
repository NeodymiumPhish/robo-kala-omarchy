# Robo & Kala (Ntmer TW220): Linux bring-up research

Status as of 2026-12-15. Upstream repo cloned at `../upstream/robo-kala-ntmer-tw220`
(HEAD `173b470`). Upstream kernel files used for comparison are in `kernel-ref/`
(torvalds/linux master, 7.4-rc7).

Nothing here has been run on hardware yet. Every claim below is labeled as one of:
**[firmware]** (read from the TW220 ACPI/AEOB dumps), **[upstream]** (read from
mainline Linux source/git), or **[guess]** (inference, needs testing).

---

## 0. Corrections to the Gemini summary

| Gemini said | What the sources show |
|---|---|
| "SC8280XP DSI support landed in Linux 7.1" | Partly. The DT nodes landed (commit `2f4c5dea9a28`, applied March 2026). But the commit message itself says *"DSI won't work properly for now until we submit dispcc fixes"*. The dispcc and DSI clock fixes landed later (`0b151a630720`, `5285b0467578`, `6cd33b6f4155` Jul 2026, `2028280686f4` Sep 2026). **Target 7.3+ / 7.4, not 7.1.** [upstream] |
| "panel-raydium-rm69380 already supports the Robo & Kala Sharp panel" | No. Upstream only matches `lenovo,j716f-edo-rm69380`, with a different init sequence and 90 Hz. The TW220 panel needs a new variant. [upstream] |
| "Find out whether it's single DSI, bonded, or DSC" | Answered by the firmware: **bonded dual-DSI, 4 lanes per link, video mode, RGB888, no DSC, 2560x1600@60.** [firmware] |
| "Find the brightness DCS format" | Answered: `0x51`, **2-byte big-endian, range 27..4095** (Windows: `millinits / 92`, clamped to `0x1B..0xFFF`; 0 = off). [firmware, `\_SB.GPU0.BLCP`] |
| "Backlight is solved once the display works" | Correct. On this AMOLED panel, brightness is DCS over DSI, and the panel driver registers `/sys/class/backlight/*`. |

---

## 1. Display + backlight (primary goal)

### 1.1 What the firmware says

From the panel XML embedded in the DSDT (`\_SB.GPU0._ROM`, extracted to
`dsdt-panel-rom.xml` with `extract_rom.py`). The DSDT holds two configs,
`RM69380` and `RM69380_600NITS`. They differ only in name. `_ROM` always returns
the first one. [firmware]

- Timings: H 2560 / FP 32 / BP 38 / sync 12; V 1600 / FP 20 / BP 8 / sync 4; 60 Hz. Pixel clock about 258.7 MHz total (about 776 Mbps per lane).
- `InterfaceType 8` = DSI video; `DSITrafficMode 1` = non-burst with sync events; `DSIControllerMapping 00 01` = dual DSI.
- Init commands go out in LP mode (`DSIPacketTransferHS False`). The sequence starts with `FD 03` (send to both links) and a 50 ms wait.
- Reset: `DSI_PANEL_RESET` = TLMM GPIO **109** (from `GPU0._CRS`), active low, 8 ms.
- Panel power-up order (display PEP, `aeob/qcdxkmext8280_QRD_part2`): LDO3B 1.2 V, LDO6B 0.88 V, LDO2B 1.8 V, then **TLMM 55 high, 15 ms, TLMM 25 high, 5 ms**, then PMC8280_1 GPIO 9 and GPIO 8 (Windows indices 8 and 7). Power-down runs in reverse.
- Brightness (`BLCP`): `FD 03` (both links), `FE 00` (user command page), then `39 51 HI LO`.

### 1.2 Why the repo's `display/` attempt can't work as-is

`display/generated_panel.c` and `display/panel.dtsi` have these problems. Each one
alone is enough to stop the panel:

1. **It does not compile.** There's a missing `;` after `gpiod_set_value_cansleep(ctx->avdd_gpio, 1)`.
2. **It attaches to only one DSI host.** In bonded mode msm needs a DSI device attached to *both* hosts, or the slave link never comes up. Upstream rm69380 registers the second device through `of_graph` port@1. The generated driver doesn't. [upstream]
3. **The mode is half-width (1280).** In bonded mode msm halves the horizontal timings per link itself (`dsi_timing_setup`), so the panel must report the full 2560. [upstream]
4. **The power order is reversed.** The driver pulses reset *before* enabling the panel rails (avdd/avee). Windows powers the rails first, then resets.
5. **The "backlight" GPIOs are driven to 0 when powering on.** Both `blen` and `blreg` are set to 0 in `prepare()`.
6. **The max brightness is 6000.** The panel caps at 4095, so the top third of the slider would do nothing.
7. **The DT references `vreg_l2b`, but the TW220 DTS never defines LDO2B.** The pinctrl states `disp_reset_n` and `disp_reg_en` are also missing, and `panel.dtsi` isn't included from the board DTS at all.
8. **It uses an out-of-tree DSI patch.** That patch is obsolete now that `sc8280xp.dtsi` has `mdss0_dsi0/1` and the PHYs upstream. The patch also had the wrong PHY `dsi_pll` region size (0x27c vs upstream 0x280) and no `refgen-supply`.

### 1.3 Proposed fix (drafts in `display/`)

- `display/panel-raydium-rm69380.c` and `display/0001-drm-panel-rm69380-add-tw220-sharp-n1-variant.patch`.
  These extend the **upstream** rm69380 driver with per-panel data instead of adding a new driver (upstream maintainers prefer that). The TW220 variant:
  - reuses upstream's dual-DSI handling;
  - enables the supplies in order: `vddio` (L2B), `avdd` (TLMM 55) + 15 ms, `avee` (TLMM 25) + 5 ms;
  - resets per the XML (8 ms + 50 ms) and runs the exact Windows init and terminate sequences;
  - uses a 2560x1600@60 mode, `MIPI_DSI_MODE_VIDEO` (non-burst), brightness 0..4095 with a floor of 27, and no brightness readback.
  - **Not compiled yet.** It needs a kernel tree to build against.
- `display/sc8280xp-ntmer-tw220-display.dtsi`: DT for the upstream DSI nodes. It adds LDO2B, the TLMM 55/25 fixed regulators, the reset pinctrl, both DSI links (bonded, DSI1 clocked from the DSI0 PLL), and PHY/vdda supplies from the firmware's regulator votes.
- Binding work for upstreaming: add the compatible to `raydium,rm69380.yaml`, plus an optional `avee-supply`. The compatible string `ntmer,tw220-sharp-rm69380` is a placeholder. Use `sharp,<model>` once the panel part number is known (for example, read it from the panel's flex cable).

### 1.4 Reference device: Huawei MateBook E Go ("gaokun3")

The gaokun3 uses the same SoC with **dual-DSI, 1600x2560, no DSC**, and its display works today with community patches. This is the closest working example. [upstream / community]

- Panel DT patch (Pengyu Luo, Jun 2026): <https://ratatoskr.run/lkml/2026/06/17191230/t>. It uses the same `qcom,dual-dsi-mode` / `master` / `sync` and slave-clock layout as our fragment.
- Kernel/patch set: <https://github.com/right-0903/linux-gaokun> (`patch sets/recommended`), packaged as AUR `linux-gaokun3`.
- **Known regression:** on 7.2.8 and 7.2.9, half the panel stays black on dual-DSI. One user traced it to a rework of the `dsi_phy_7nm` PLL enable count: <https://github.com/mdlvnn/gaokun3-msm-dsi-fix>. Upstream also has `44784327815b Revert "drm/msm: dsi: fix PLL init in bonded mode"` (Jul 2026). **If only half the TW220 screen lights up, this is the first thing to check.**

### 1.5 Bring-up procedure

1. **Boot loop first.** Get the repo's shim + MOK + signed UKI boot working (README §Secure boot). Script `make Image dtbs modules`, then `ukify build`, then `sbsign`, then copy to the ESP. Keep a known-good UKI as a second systemd-boot entry, because a bad DTB means a black screen.
2. **Headless access.** The current `simple-framebuffer` (efifb) console disappears once msm takes over. Use Wi-Fi (works) with `sshd` enabled, or a USB-C Ethernet dongle.
3. **Kernel:** 7.4-rc (or 7.3 + right-0903's drm/msm patches). Config: `CONFIG_DRM_MSM=m`, `CONFIG_DRM_MSM_DSI=y`, `CONFIG_DRM_MSM_DSI_7NM_PHY=y`, `CONFIG_DRM_PANEL_RAYDIUM_RM69380=m`.
4. **Cmdline for the first boots:** `clk_ignore_unused pd_ignore_unused drm.debug=0x1e log_buf_len=16M`. The first two stop the kernel from switching off the clocks and power domains the efifb panel depends on before msm probes. Drop them once DSI works.
5. **Check, in order:**
   - `dmesg | grep -iE 'dsi|rm69380|dpu|panel'`. Both DSI hosts should bind. Look for `-EPROBE_DEFER` loops; the usual cause is a missing supply or the panel failing to register DSI1.
   - `cat /sys/kernel/debug/regulator/regulator_summary`: vreg_l2b, panel_avdd and panel_avee should be on.
   - `cat /sys/kernel/debug/clk/clk_summary | grep -iE 'byte|pclk'`: the byte clock should be about 97 MHz per link (776 Mbps / 8). The pclk should be about 129 MHz per link.
   - Errors to look for: `-110` timeouts on DCS writes (check power order, LP vs HS, lane count), `dsi_err_worker`/FIFO errors (timing rounding), or "half the panel black" (see 1.4).
6. **If the panel still stays dark:** enable `vreg_panel_aux` in the fragment (PMC8280_1 GPIO 9 always-on), then GPIO 8. That tells us whether these PMIC GPIOs actually matter on this board.
7. **Backlight:** `echo N > /sys/class/backlight/*/brightness` for N in 0, 27, 1000, 4095. Check for smooth dimming and no flicker. Then check `brightnessctl` from Hyprland/Omarchy.
8. Test `systemctl suspend` with DSI up. A panel that won't come back after resume is the next likely bug (`unprepare` and `prepare` both run on resume).

### 1.6 Open questions (need the device)

- What the PMC8280_1 GPIO 8/9 actually do (the PEP's `IOCTL_PM_GPIO_CONFIG_DIGITAL_OUTPUT` fields don't clearly show the level). Probe with a multimeter, or toggle them from userspace with `gpioset` while the panel is running on efifb.
- Voltages behind TLMM 55/25 (likely an external AMOLED PMIC; the voltage only matters as a label for regulator-fixed).
- Physical panel size (`width_mm`/`height_mm`) and the Sharp part number.
- Whether burst mode or continuous clock works better than what Windows uses (worth trying if you see flicker).
- Whether 90/120 Hz is possible. `FE A0 / 40 3C` is the 60 Hz register; the same IC runs at 90 Hz on the Lenovo panel.

---

## 2. Other unsupported features (research notes, ordered by value)

### 2.1 Suspend battery drain ("works, but battery drains")
- On sc8280xp, s2idle drain usually means **CX/system power collapse is never reached**. A common cause is a block left on that the X13s DTs handle: USB, PCIe, display, remoteprocs, or an always-on regulator.
- Things to check first [guess, based on the X13s experience]:
  - The DTS marks several rails `regulator-always-on` (`vreg_l6b` "because of dsi", `vreg_s10b`, `vreg_l2c`, `vreg_misc_3p3`, `vreg_wsa`, `vreg_bob`). Once DSI works, L6B should no longer need to be always-on.
  - **The display is still efifb.** With no msm display driver, the MDSS GDSC and clocks stay in their boot state. That alone can block the deepest sleep. **Fixing the display is likely a prerequisite for fixing suspend.**
  - Measure: `cat /sys/kernel/debug/qcom_stats/*` (look for `cxsd`/`aosd` counts going up across a suspend), `/sys/kernel/debug/pm_genpd/pm_genpd_summary`, and the discharge rate over 1 hour.
  - Compare against Johan Hovold's X13s wip branches (see aarch64-laptops wiki), which hold sc8280xp PM fixes.
- **Measured 2026-12-15** (msm display up, kernel 7.4-rc7, on charger + USB Ethernet, `rtcwake -m freeze -s 120`):
  - Suspend/resume itself works (s2idle only; Wi-Fi re-initialises on resume).
  - Before the fix: `cxsd`/`aosd` count 0, DDR stayed at 1555 MHz. Cause: the GPI DMA controllers failed
    (`missing 'gpii-mask'`, -22), because upstream moved `dma-channel-mask` from sc8280xp.dtsi to the boards in
    2026 and the TW220 DT never got it. spi22 (touchscreen) deferred forever, so interconnect, rpmhpd and gcc
    `sync_state()` never ran and every boot-time vote stayed at max. Fixed by patch 0023 (mask 0x3 per DSDT
    `\_SB.QGP0/1/2`, which list the first two GPII interrupts). Side effect: **the touchscreen now works**.
  - After the fix: interconnects/rpmhpd synced, DDR drops to 200 MHz in suspend, but `cxsd`/`aosd` still 0.
    gcc and gpu_cc stay unsynced, waiting on `3d6a000.gmu` (no driver ever binds the GMU node).
  - Dropping `clk_ignore_unused pd_ignore_unused` and adding `fw_devlink.sync_state=timeout`: still 0, and the
    kernel crashed ~15 s into boot 3 times out of 4 (Bluetooth -110 on the boot that worked). Not the blocker.
  - **CDSP hangs the SoC when started** (`Booting fw image qcom/.../qccdsp8280.mbn`, then watchdog reset), on
    both kernels. The CDSP firmware loads at 0x89f00000-0x8bd00000, the DT region is 0x8a100000-0x8bf00000; the
    ADSP/SLPI firmware has the same -2 MiB offset and starts fine (relocatable), so the offset alone doesn't
    explain it. The CDSP firmware is now kept out of the rootfs and initramfs. A never-booted CDSP may be what
    holds CX up.
  - Measured 2026-12-16 on openSUSE (kernel with patches 0023+0024), on battery, SSH over Wi-Fi, USB-C dongle
    and the root USB stick still attached: `rtcwake -m freeze -s 1800` took `energy_now` from 40402 to
    40356 mWh, about **0.09 W** (≈0.23 %/h, ~18 days from full). The ADSP slept the whole 30 min; DDR at 200 MHz;
    `cxsd`/`aosd` still 0. A 2-minute run showed ~0.5 W, dominated by entry/exit. Awake idle draws 7-9 W.
  - Same test on the **internal install** (root on NVMe, nothing on USB but the keyboard cover, 2026-12-16
    11:57-12:27): 41780 to 41362 mWh, about **0.84 W**. `cxsd`/`aosd` were still 0, so USB was not what blocked CX.
    ASPM is already `powersupersave`, with L1.2 enabled on the NVMe and Wi-Fi links. Suspect (unproven):
    `pcie-qcom` turns a controller's resources off in suspend only when no device on it is active, and the NVMe
    holding root keeps controller 0002 (and maybe CX) up. Next: an overnight sleep from KDE, then the NVMe
    suspend path (`nvme_suspend` simple vs host-managed) and `qcom_pcie_suspend_noirq`.
  - **Trace results (2026-12-16, kernel with `CONFIG_FTRACE`).** `icc_set_bw` events up to `machine_suspend`
    show USB, display and the bwmon votes (tag 3, active-only) all drop. Both PCIe controllers keep
    `icc_set_bw(icc_mem, 0, 1 kBps)`, the "keep the data path alive" branch of `qcom_pcie_suspend_noirq`. Their DT
    paths use tag 0 (all buckets), so the vote stays in the RPMh sleep set and DDR/CX cannot collapse.
  - **Why the links stay up.** With `pci-driver.c` dyndbg the endpoints (NVMe, ath11k) reach D3hot, but both root
    ports log `PCI PM: Sleep power state: D0 / Skipped`. The NVMe driver already does a full shutdown, because
    pcie-qcom sets `broken_l1ss_resume`. `pci_bridge_d3_possible()` refuses D3 for a root port whose slot reports
    hotplug (`is_pciehp`) unless `pciehp_is_native()` is true, and with `CONFIG_ACPI=y` that needs
    `CONFIG_HOTPLUG_PCI_PCIE=y`. The arm64 defconfig leaves it off. Distro kernels, openSUSE's included, turn it on.
  - **With `CONFIG_HOTPLUG_PCI_PCIE=y` (kernel #8)**, both root ports reach D3hot and the controllers power off.
    - The Wi-Fi controller (1c00000) logs a harmless "Timeout waiting for L2 entry" and resumes fine (Gen2 x1
      link up).
    - Resuming the **NVMe controller (1c20000) resets the board** at the wake moment. It reproduced 3 of 3
      times: with Wi-Fi absent, with Wi-Fi present, and with AOSS `prevent_cx/ddr_collapse` and
      `prevent_aoss_sleep` set to 1.
    - So the cause is the NVMe controller power-down/resume path, not waking from collapse. A reset rather than
      a hang (panic=0) points to an unclocked register access trapped by firmware.
    - Interim: `rootfs/overlay/etc/udev/rules.d/80-tw220-nvme-no-d3cold.rules` clears `d3cold_allowed` on the
      NVMe endpoint. Its root port then stays in D0, the old behaviour, while the Wi-Fi controller still powers
      off. Verified safe after a reboot. `cxsd` is still 0 in that state, because the NVMe vote remains.
  - **Debug kernel #9 (2026-12-16).** Adds `CONFIG_PM_DEBUG`, `PM_SLEEP_DEBUG` and pstore/ramoops, plus kernel
    patch 0025, a 2 MiB ramoops region at 0x840000000. Results with the NVMe link allowed to power off:
    - `pm_test=devices`: OK.
    - `pm_test=platform`: OK. Both controllers power off in noirq and come back ("Gen.3 x4 link up"), and the
      NVMe works. So the pcie-qcom and NVMe resume code is fine.
    - Real s2idle with both links off: board reset. ramoops was empty afterwards, so RAM did not survive.
    - Real s2idle with the NVMe link off and the Wi-Fi link kept up (`d3cold_allowed=0` on ath11k): OK.
  - **Conclusion.**
    - The reset happens when **no device keeps a DDR (ebi) vote in the RPMh sleep set**. The 1 kBps PCIe vote
      was masking it. DDR/MC low-power entry or exit fails on this board, consistent with the lost RAM.
    - The AOSS `prevent_ddr_collapse` QMP knob did not prevent it.
    - An X13s user repo reports the same reset when the NVMe link powers down in suspend, with the cause
      unknown (github.com/ericsandu/x13s-omarchy).
    - The udev rule keeps the NVMe link up, which stays safe even on boots where Wi-Fi lost its link race.
  - **Which vote the firmware needs (kernel #10-#12, 2026-12-16 afternoon).**
    - Patch 0026 makes the PCIe GDSCs `PWRSTS_OFF_ON`, as Armada did for SM8550 (armada-os/armada#746). On its own
      it does not stop the reset.
    - Making the USB GDSCs `PWRSTS_OFF_ON` didn't help either, and it killed xHCI on resume, so it was reverted.
    - Debug patch 0027 enables the interconnect debugfs `test_client`. Each run below had both PCIe controllers
      fully off and held one 1 kBps tag-0 vote:

      | Vote | BCMs | Result |
      |---|---|---|
      | `llcc_mc` -> `ebi` | MC0, ACV | reset |
      | `qnm_pcie` -> `qns_llcc` | SH0 | reset |
      | `xm_pcie3_2a` -> `ebi` | PCI0, SH0, MC0, ACV | resumes |
      | `xm_pcie3_2a` -> `qns_pcie_gem_noc` | **PCI0 only** | **resumes; `ddr` counts the whole sleep** |

    - So the firmware needs the **PCIe NoC BCM (PCI0)** voted whenever the system-level state is entered. It does
      not need DDR. The unused controllers 2b/3a/3b are off, so the PCIe-side dependency is still unidentified.
      Candidates: the PCIe SF TBU (`gcc_ddrss_pcie_sf_tbu_clk`) or the aggre NoC PCIe clocks.
    - The reset happens in firmware at the wake moment. A 120 s sleep reset at 120 s. `pm_test=platform`
      always resumes.
    - Stopgap: `tw220-pci0-vote.service` (overlay `usr/local/sbin/tw220-pci0-vote`) sets that vote at boot
      through the test client. The NVMe udev rule was removed, because with patch 0026 a link kept up would lose
      power.
    - Power with the PCI0 vote, `ddr` in low power for 100 % of the sleep and `cxsd` still 0: a 30 min sleep
      measured about 1.0 W, with the USB Ethernet dongle and keyboard cover attached. The ADSP slept the whole
      time, and CDSP/SLPI are offline. The extra drain is probably off-SoC (dongle VBUS, board rails).
    - Without the dongle (keyboard cover on): about 0.96 W awake with the screen off, and about 0.5 W in a
      12.6 min sleep, which a USB PHY wake (`dp_hs_phy_3`) ended early.
    - The PCI0 vote is needed only in the **wake** set. With tag 3 (active + wake, zero in the sleep set) the
      board still resumes, and `ddr` still counts. The stopgap script now uses tag 3.
  - **Why CX never collapses (`cxsd` 0), late 2026-12-16.**
    - An rpmh trace across a 20 s s2idle shows the flush writes sleep/wake values only for the BCMs (MC0, SH0,
      SH2, SN0, MM0, CN0, PCI0, ACV, all zero in the sleep set). There is no write to `cx.lvl` (0x30000) at all,
      so CX's sleep corner equals its active corner. rpmhpd's sleep corner for CX equals its active corner
      unless the vote is active-only.
    - genpd shows `cx` at perf 256 (nominal). The votes come from the three USB glue devices (`a4f8800` MP with
      the keyboard cover, `a6f8800`, `a8f8800`) and the two PCIe controllers, all at 256 from `required-opps =
      <&rpmhpd_opp_nom>`. The BT UART `988000.serial` votes 128.
    - PCIe drops its vote in s2idle (`dev_pm_opp_set_opp(NULL)` in `qcom_pcie_suspend_noirq`). The UART
      drops its vote too, because `pm_runtime_force_suspend` goes through `genpd_runtime_suspend`.
    - The USB glue does not. genpd drops a device's performance vote only on runtime suspend, and dwc3
      forbids runtime PM in host mode, so every controller stays at nominal. A generic genpd fix ("Drop/restore
      performance state votes for devices at system PM", Ulf Hansson, 2021) was never merged because of
      regulator concerns.
    - Kernel patch 0028 drops the dwc3-qcom-legacy glue's performance vote at system suspend, after its clocks
      and interconnect votes are off, and restores it from `required-opps` on resume. Wakeup stays on the PHY
      interrupts through the PDC.
    - Kernels #13-#18 (evening of 2026-12-16), with debug patch 0029 logging every genpd performance-state change
      and rpmhpd corner vote through dynamic debug:
      - 0028 works: all three USB glue devices drop to 0 in suspend. CX still stayed at 256, because the PCIe
        controllers also hold it. sc8280xp gives them a bare `required-opps` with no OPP table, so
        `use_pm_opp` is false and pcie-qcom never drops the vote.
      - Patch 0030 drops the genpd vote in pcie-qcom when there is no OPP table. CX then falls, but only to
        corner 2 (low SVS). rpmhpd never votes below its "enable corner" while the cx genpd is on: cx.lvl's
        levels are 0/16(ret)/64/128/…, retention is skipped, so the enable corner is 64.
      - CX reaches 0 only if the cx genpd powers off. That needs every cx subdomain off. The unused
        `ufs_phy`/`ufs_card` and eight `hlos1_vote_*_mmu_tbu` GDSCs stay on, because gcc never reaches
        sync_state and the command line has `pd_ignore_unused`.
      - Forcing gcc's sync turns them off, the cx genpd then powers off in suspend (confirmed with
        `pm_test=platform`), and **the board resets** in the real sleep.
      - Isolation with debug switches in rpmhpd (0031 `keep_cx_wake`, 0032 `cx_allow_off`):
        - GDSCs off but cx power-off refused: resumes. So the reset needs an actual CX collapse.
        - Keeping CX's active/wake vote at low SVS (sleep set 0): still resets.
        - Keeping the hlos1 TBU votes on (0033, `ALWAYS_ON` + `NO_PARENT`): still resets.
        - Without the wake vote and with the TBU votes on: still resets.
      - The DT has only the deepest cluster state (`0x4100c344`, AOSS sleep). Konrad Dybcio's 2023 series adds
        `CX_OFF` (`0x41002344`) and `APSS_OFF` (`0x41000044`).
      - Bjorn Andersson (lkml, 2026-01): on sc8280xp the PCIe link can't be held without CX (no MX
        retention for PCIe). So 0030 must drop the CX vote only when the link is down.
  - **Kernel #19, retention and A/B results (2026-12-16 evening):**
    - CX retention in the sleep set (0034 `cx_sleep_corner=1`, with forced gcc sync so cx powers off)
      resumes cleanly: `cx.lvl: corner 0 -> active 2 sleep 1`. cxsd/aosd still never count.
    - Dongle-free A/B on battery, 30 min each, same charge:
      - A, CX held at low SVS (no forced sync, `cx_allow_off=N`): 225 mWh in 1669 s = **0.49 W**. DDR in
        low power for 1199.5 s (4 entries).
      - B, CX retention: 310 mWh in 1804 s = **0.62 W**, but DDR **never** entered low power.
    - DDR stayed awake in every sleep after B until a reboot, whatever the CX setting. After the reboot DDR
      sleeps with all combinations (no sync, gpu_cc-only sync, gcc sync, retention, held). A 2000 s sleep
      with the dongle attached slept DDR for 1997 s (7 entries, ~285 s each) and ADSP for the whole sleep.
      So the setting isn't the cause. Not reproduced yet. Suspects: that boot came straight after a
      CX-collapse reset, and the dongle was unplugged. Watch `qcom_stats/ddr` and `adsp` in future runs.
    - With the Wi-Fi driver (ath11k_pci) unbound, the 0006 link still fails L2 entry
      (`Timeout waiting for L2 entry! LTSSM: 0x11`). The link stays up in every suspend, which matches
      Bjorn's PCIe/CX note and is the prime suspect for the collapse resets.
    - The awake baseline at the SDDM greeter without the dongle is ~1.2 W.
  - **Kernel #20, XO shutdown and AOSD out of the box (2026-12-17):**
    - Kernel #19 tracing (`Test 1` with USB wakeups disabled, `Test 5` with USB wakeups enabled)
      proved `bi_tcxo` (`xo.lvl`, `0x300c0`) stayed prepared across `s2idle` for two reasons:
      1. `drivers/gpu/drm/msm/dsi/phy/dsi_phy.c` used `pm_clk_add(dev, "iface")`, preparing
         `disp0_cc_mdss_ahb_clk` once at probe (`clk_branch2_ops`), while `pm_clk_suspend()` only
         disabled without unpreparing it.
      2. All 10 QCOM USB PHYs (`phy-qcom-snps-femto-v2`, `phy-qcom-qmp-usb`, `phy-qcom-qmp-combo`)
         lacked system-sleep PM ops while `device_prepare()`'s runtime PM reference prevented
         `dwc3_suspend_common()`'s `phy_pm_runtime_put_sync()` from runtime-suspending them;
         `qcom_snps_hsphy_suspend()` also never unprepared its clocks.
    - **Patches `0036`–`0039` (in `kernel/patches/` and WSL `~/rk/linux` branch `tw220-refold`, verified
      with `kernel/apply-patches.sh`):**
      - `0036`: `drm/msm/dsi/phy` switches `"iface"` to `devm_clk_get()` +
        `clk_disable_unprepare()`/`clk_prepare_enable()` across runtime and system suspend.
      - `0037`: `phy-qcom-snps-femto-v2` gates clocks via `pm_runtime_force_{suspend,resume}`;
        `phy-qcom-qmp-usb` and `phy-qcom-qmp-combo` gate `pipe_clk` and bulk clocks directly in
        `suspend_late`/`resume_early` without enabling autonomous mode (calling
        `enable_autonomous_mode()` triggered 61–75 spurious level-high `ss_phy_*` PDC IRQs on
        unlinked SuperSpeed ports and woke `aosd` after ~8 ms on `ss_phy_1`).
      - `0038`: `drm/msm/adreno` registers a minimal `adreno-gmu` platform driver
        (`.driver_managed_dma = true`) for `3d6a000.gmu`, so `gcc` and `gpucc` reach
        `sync_state()` automatically at boot (`ufs_phy_gdsc`/`ufs_card_gdsc` off, GMU v3.1.10
        loads cleanly).
      - `0039`: `rpmhpd` defaults `cx_sleep_corner = 1` (retention `0x10`, parameter stays
        writable). Isolation test `K20-6` (`cx_sleep_corner=0`, `prevent_aoss_sleep=1`, USB
        wakeups disabled) proved `cx=0` survives sleep entry (SSH timed out at +49 s into a 60 s
        sleep) and resets only on wakeup (~60 s, empty `ramoops`), whereas `cx_sleep_corner=1`
        enters `AOSD` and resumes cleanly.
    - **Verified on Kernel #20 (`K21-1`, out-of-the-box after fresh reboot):** zero manual sysfs
      tweaks, all 6 USB wakeups `enabled`, AC `Full 100%` + USB-C Ethernet + KB051:
      `rtcwake -m freeze -s 60` slept the full 60 s and woke via `pm8xxx_rtc_alarm` (IRQ 242),
      zero `ss_phy_*` / `dp_hs_phy_*` / `dm_hs_phy_*` interrupts, `qcom_stats/aosd` `0 -> 7`
      (`550,184,960` ticks, ~28.66 s), `ddr` `21` entries (58.68 s), `adsp` +12 entries (+64.25 s),
      `cxsd = 0`; KB051, RTL8153 Ethernet, Wi-Fi, and GPU/GMU all resumed cleanly.
    - **30-minute unplugged battery test (`2026-12-17 10:47–11:18 ET`, `/root/batt-aosd.sh 1800`):**
      dongle-free, keyboard cover `KB051` attached, all 6 USB wakeups `enabled`, Kernel #20
      defaults (`state_synced` 1, `cx_sleep_corner=1`).
      - `energy_now` dropped `40286 -> 40232 mWh` (`54 mWh`) in `1805 s` = **0.108 W**
        (~0.27 %/h, ~15 days standby on the 40.3 Wh battery; `capacity` 99 -> 99%, `voltage_now`
        `8751 -> 8792 mV`). Caveat: started at 99% SoC right after unplugging from full; an
        overnight run starting mid-charge will tighten coulomb-counter error bars.
      - `qcom_stats`: `aosd` +23 entries (`1194.78 s`, **66.2%**, last stretch 295 s straight until
        RTC wake), `ddr` +71 entries (`1794.93 s`, **99.4%**), `adsp` +54 entries (`1798.30 s`,
        **99.6%**), `cxsd = 0`.
      - Woke cleanly at 30 min on `pm8xxx_rtc_alarm` (IRQ 242), `boot_id` unchanged, zero
        `ss_phy_*` interrupts (0 on all 4 lines), `KB051` and USB-C Ethernet re-attached cleanly.
    - **Kernel #21, `bcm_pci0` keepalive replaces stopgap (2026-12-17):**
      - Patch `0040` (`interconnect: qcom: sc8280xp: mark PCI0 BCM keepalive`) sets
        `bcm_pci0.keepalive = true` on `qns_pcie_gem_noc`, so `bcm_aggregate()` holds `PCI0` = 1 in
        the active and wake sets while leaving the sleep set `0` (`bcm-voter.c`).
      - Dropped debug patch `0027` (`#undef INTERCONNECT_ALLOW_WRITE_DEBUGFS`,
        `/sys/kernel/debug/interconnect/test_client` absent) and removed
        `tw220-pci0-vote.service` / `/usr/local/sbin/tw220-pci0-vote` from both `rootfs/overlay/`
        and the tablet.
      - Verified out-of-the-box on Kernel `#21` (`boot_id ebdc5faa-a196-47bf-bc15-2f764f3d9211`,
        battery 95% Discharging with USB-C RTL8153 Ethernet dongle and KB051):
        - `K22-1` (60 s `rtcwake -m freeze`, early after boot): slept `60.37 s` continuous (`ddr`
          `0 -> 1`, `adsp` `10 -> 11`), woke cleanly on `pm8xxx_rtc_alarm` (IRQ 280), no reset,
          though `aosd` stayed `0`.
        - `K22-2` (20 s `rtcwake -m freeze` with `rpmh_send_msg` + `clk` trace): `aosd` `0 -> 1`
          (`392,399,872` ticks = `20.44 s`), `ddr` `1 -> 2` (`+20.44 s`), `bi_tcxo` unprepared
          with `0x300c0 -> 0x0`, `pm_wakeup_irq=280`.
        - `K22-3` (60 s `rtcwake -m freeze`, no tracing): `aosd` `1 -> 2` (`1,162,885,120` ticks =
          `60.57 s` continuous), `ddr` `2 -> 3` (`60.57 s`), `adsp` `+65.98 s`, `cxsd = 0`, zero
          `ss_phy_*` IRQs, `pm_wakeup_irq=280`, unchanged `boot_id`, KB051 and Ethernet resumed.
    - **Kernel #22, release patch cleanup & smoke verification (2026-12-17):**
      - Cleaned WSL `~/rk/linux` (`tw220-refold`) and `kernel/patches/` (verified from scratch on
        a `v7.4-rc7` worktree via `kernel/apply-patches.sh`, 20 patches total `0001`–`0040`):
        - Dropped debug/experimental patches `0025` (ramoops DT), `0029` (pmdomain debug logs),
          `0032` (`cx_allow_off`), and `0033` (`hlos1_vote_*_mmu_tbu` `ALWAYS_ON | NO_PARENT`).
        - Consolidated `0031`, `0034`, and `0039` into
          `0031-tw220-pmdomain-qcom-rpmhpd-sc8280xp-cx-retention.patch` (dedicated
          `sc8280xp_cx`/`sc8280xp_cx_ao` with `keep_wake_on_off = true`, `sleep_ret_corner = 1`,
          no debug module params, other SoCs untouched).
        - Refined `0030` (`PCI: qcom`) so `qcom_pcie_drop_perf_vote()` /
          `qcom_pcie_restore_genpd_vote()` only run in the `pcie->pci->suspended` branch, leaving
          active links powered.
      - Moved tracing/PM-debug/pstore options out of `kernel/tw220.config` into optional
        `kernel/tw220-debug.config` (retaining `CONFIG_HOTPLUG_PCI_PCIE=y`); cleared default
        `DEBUG_ARGS` (`drm.debug=0x1e log_buf_len=16M`) in `boot/make-uki.sh`.
      - Verified out-of-the-box on Kernel `#22` (`boot_id 5fcd929e-2883-4979-94e2-9c20078cbe2b`,
        battery 91% Discharging with USB-C RTL8153 Ethernet dongle + KB051):
        - Boot & smoke check: clean cmdline without debug args, no `rpmhpd` debug params, no
          ramoops region, `state_synced=1` on `gcc`/`gpucc`/`rpmhpd`, `ufs_*_gdsc` and all 8
          `hlos1_vote_*_mmu_tbu*_gdsc` `off-0` with zero SMMU errors, DSI display (`card1-DSI-1`
          `connected`, backlight `615/4095`), GPU/GMU, Wi-Fi (`wlP6p1s0`), Bluetooth (`hci0`
          WCN6855), audio (`SC8280XP-NTMER-TW220` playback/capture), Goodix touchscreen, and
          `KB051` all working cleanly.
        - `K22rel-1` (60 s `rtcwake -m freeze`, first sleep after boot): `aosd` `0 -> 1`
          (`1,165,981,696` ticks = **60.73 s** continuous), `ddr` `0 -> 1` (**60.73 s**),
          `adsp` `7 -> 9` (`+66.11 s`), `cxsd = 0`, woken by `pm8xxx_rtc_alarm` (IRQ 245 `0 -> 1`),
          zero `ss_phy_*`/`dp_hs_phy_*`/`dm_hs_phy_*` IRQs, unchanged `boot_id`, zero resume errors.
    - **Clean UKI cmdline without `clk_ignore_unused` / `pd_ignore_unused` (`s1-clean` UKI `84269f1a...`, cmdline `root=PARTLABEL=tw220-linux rw rootwait console=tty0 arm64.nopauth efi=noruntime`):**
      - Boots cleanly across two separate boots with `state_synced=1` on all 5 clock controllers, zero new errors in `dmesg -l err,crit,alert,emerg`, `ae90000`/`ae98000`/`aa00000` `suspended`, and continuous `AOSD` on settled 20 s `rtcwake -m freeze -s 20` runs: **`20.38 s`** (`391,328,768` ticks, `ddr` `20.38 s`, `adsp` `22 -> 23`, `cxsd = 0`) on boot `a3a1eeab...`, and **`20.49 s`** (`393,439,232` ticks, `ddr` `20.49 s`, `adsp` `29 -> 30`, `cxsd = 0`, zero `ss_phy_*` IRQs) after a clean reboot (`f1a391a1...`; an early-boot check at ~`72.5 s` uptime / `load average 3.05` hit `ddr 0 -> 1` `20.96 s` before settling, matching the earlier `K22-1` pattern). Updated `boot/make-uki.sh` in both repos so `IGNORE_UNUSED` defaults to empty.
  - **Next:**
    - Prepare distro-agnostic fork of `miasvanklei/robo-kala-ntmer-tw220` (de-hardcode local
      paths/users, document minimal initramfs/ESP setup for any distro, switch UCM to DMI
      matching, optionally run overnight battery soak & test `clk_ignore_unused` removal).
  - **Wi-Fi link race (seen on 3 of 5 boots of kernels #7/#8).** "Device not found" on 0006 at ~5 s, because link
    training ran before the WCN6855 was powered.
    - Remove the root port and rescan to recover, if the link has trained by then.
    - With pciehp, the empty port runtime-suspends and the slot can't be powered from sysfs ("No such device").
      A reboot is then the only fix.
    - **Must be fixed deterministically before this project counts as complete** (Nic, 2026-12-16). Wi-Fi has to
      come up on every boot, never depending on a retry or a reboot.
    - **Root cause (2026-12-16):** not a link-training race. On the 2 failed boots out of 16 on kernels
      #10-#19, Bluetooth failed too (`Reading QCA version information failed (-110)`), so the whole WCN6855 was
      dead.
      - `VCC_WLAN_3R9` (PMR735A GPIO1) feeds the chip, but its only consumer is qcom-pcie's `vddpe-3v3`.
      - qcom-pcie defers until `pwrseq-qcom-wcn` and `pci-pwrctrl-pwrseq` (modules on the rootfs) are bound. It
        made ~14 attempts per boot, and each one enabled and then disabled the rail.
      - The same DT layout is in upstream's X13s, gaokun3 and arcata DTs.
    - **Fix:**
      - Patch 0035 makes `VCC_WLAN_3R9` `regulator-always-on`; the PMU enable GPIOs still power the chip down.
      - Both modules are now in the initrd (`drivers=` in `prepare-rootfs-opensuse.sh`), cutting the attempts
        to 2-3, with the link up at ~2-3.7 s.
    - **Verified:** 30 of 30 automated reboots had the link, ath11k and Bluetooth up (log in the scratchpad,
      `bootloop.txt`). Before the fix ~1 in 8 boots failed, so 30 clean boots by chance is ~2% likely.
    - Not yet separated: which of the two changes is sufficient on its own. The rail toggling is gone either
      way. Not yet measured: whether the always-on rail costs anything in suspend.

### 2.2 DP Alt Mode over USB-C (`AUX -> ret=-110` -> upstream `7d79650` backport)
- `-110` on the first DPCD read means the AUX lines never reach the sink. The repo's patch adds a Pericom PI3USB102 `gpio-sbu-mux` for each port (TLMM 101/164 and 48/47).
- The DSDT panel configs for external ports say `DPAUXPolarity 0` and `DPEnableSSC 1` [firmware]. Check the SBU mux select polarity against this (try inverting `select-gpios`), and check whether `enable-gpios` is really active low.
- The DSDT has a USB4 router (`UBF0`) that the X13s doesn't have. Check whether a retimer or redriver needs configuring. No I2C retimer device was obvious in the DSDT. More work needed: decompile `URS0/URS1` `_DSM`/`PHYC`.
- Debug: watch `/sys/kernel/debug/usb/ucsi/*` and `typec` mode/orientation events while plugging in, and probe the SBU pins.
- **Update (2026-12-17, Patch `0041`, backported from upstream `miasvanklei` commit `7d79650`):**
  - Upstream commit `7d79650` drove the missing SBU mux `control-pins` high with `bias-pull-up` (`gpio167` on `usb0_sbu_default`, `gpio50` on `usb1_sbu_default`, `drive-strength = <2>`) and added `data-lanes = <0 1 2 3>` plus `link-frequencies = /bits/ 64 <1620000000 2700000000 5400000000 8100000000>` on `&mdss0_dp0_out` / `&mdss0_dp1_out`.
  - Patch `0041-arm64-dts-qcom-sc8280xp-ntmer-tw220-enable-dp-alt-mode.patch` (WSL `tw220-refold` `3b4056075`) backports only those DT changes onto Kernel `#22` (DTB rebuilt and MOK-signed UKI repacked as `d8efb05275b1396730372b21011b4a9ddcc3fbd8244aa609e2eb4d981f1477d0`).
  - Verified live on the TW220 (`boot_id 33ecc9da-f924-478b-a11a-037a29d91f01`): `/proc/device-tree` exposes `usb0` `gpio167`, `usb1` `gpio50`, `data-lanes = (0, 1, 2, 3)` (16 B), and `link-frequencies = (1620000000, 2700000000, 5400000000, 8100000000)` (32 B) on both `displayport-controller@ae90000` and `@ae98000`; `card1-DSI-1`, `wlP6p1s0`, `hci0`, and audio came up cleanly; and a 20 s `rtcwake -m freeze -s 20` slept cleanly (`aosd` `0 -> 1` = `20.60 s` continuous, `ddr` `0 -> 1` = `20.60 s`, `adsp` `8 -> 9`, `cxsd = 0`, RTC wake IRQ 247, zero `ss_phy_*`/`dp_hs_phy_*`/`dm_hs_phy_*` IRQs). Physical external DP monitor video output remains to be tested (`card1-DP-1`/`DP-2` were `disconnected` during testing).
- **Update (2026-12-17, Patch `0041` amended with `mode-switch;`, live external DP + `AOSD` verified):**
  - Root cause of the `dp1` (`d8efb052...`) external-HDMI crash and input freeze: missing `mode-switch;` on `&usb_0_qmpphy` (`88eb000.phy`) and `&usb_1_qmpphy` (`8903000.phy`) prevented `typec_mux_match` / `qmp_combo_typec_mux_set()` from switching out of 2-lane `QMPPHY_MODE_USB3DP` while `0041` advertised 4 lanes, causing `msm_dp_ctrl_link_train_1_2` failure (`ret=-110`, `rc=-104`), DPU encoder `enc40` `vblank timeout`, and Xorg/SDDM input freeze until reboot.
  - Fix: amended `kernel/patches/0041-arm64-dts-qcom-sc8280xp-ntmer-tw220-enable-dp-alt-mode.patch` (WSL `tw220-refold` `4b468f2ba`, adding `mode-switch;` to `&usb_0_qmpphy` and `&usb_1_qmpphy`, matching upstream commit `4529922` and `sc8280xp-lenovo-thinkpad-x13s.dts`), rebuilt `sc8280xp-ntmer-tw220.dtb`, and repacked MOK-signed Kernel `#22` UKI (`944467bcbbd87ce930aa17571ce656af68536029f05d5f56aadbabc2bef08285`, pre-DP backup intact at `/root/tw220-opensuse-internal-k22-predp.efi`).
  - Live external monitor verification on the TW220 (`boot_id abc13b44-d46c-4f42-9fae-74ce65db0efe`): external Dell monitor over USB-C -> HDMI on Port 1 (`card1-DP-2`, `ae98000.displayport-controller`, `crtc-1`) came up `connected enabled` at `2560x1440@60` (`810 MHz` HBR3 link clock, `202.5 MHz` link interface clock, `120.75 MHz` pixel clock; EDID also advertised 4-lane `2560x1440@120` 10bpc) alongside internal `card1-DSI-1` (`2560x1600@60`, `crtc-0`) with zero `link training`, `vblank timeout`, or `dpu error` lines in `dmesg`. Goodix touchscreen, `KB051`, Wi-Fi (`wlP6p1s0`), Bluetooth (`hci0`), and USB-C Ethernet (`enu1u4`) remained healthy.
  - Post-unplug `AOSD` verification: after unplugging HDMI (`card1-DP-1`/`DP-2` `disconnected disabled`), `4 / 4` settled 20 s `rtcwake -m freeze -s 20` sleeps (silent output + `0.2–1 s` settle delay before freeze, including 2 consecutive clean runs with all `dynamic_debug` off) entered `AOSD` continuously (`aosd` `0 -> 1 -> 2 -> 3 -> 4`: `20.50 s`, `20.58 s`, `20.49 s`, `21.34 s` alongside `ddr` and `adsp`, `cxsd = 0`, woken by `pm8xxx_rtc_alarm`, zero `ss_phy_*` IRQs, unchanged `boot_id`). Sleeps triggered synchronously over active `enu1u4` USB-C Ethernet SSH without a pre-suspend settle pause (`0 / 6`) stayed in `ddr` sleep without entering `AOSD`, confirming `0041` does not regress `AOSD`. (Secondary awake-only quirk noted: `ae98000.displayport-controller` stays `runtime_status=active` while awake after HDMI hot-unplug, though `pm_runtime_force_suspend` still gates it cleanly during `s2idle`.)
- **Update (2026-12-17, Patches `0042` & `0043` + UCM2 DP audio):**
  - Patch `0042` (`df3096456`) adds `dp0-dai-link` and `dp1-dai-link` (`DISPLAY_PORT_RX_0`/`1` <-> `&mdss0_dp0`/`&mdss0_dp1`) matching `sc8280xp-lenovo-thinkpad-x13s.dts` and switches `qcom,calibration-variant` from `"TW220"` to `"NTM_TW220"` (which matches stock upstream `linux-firmware` / openSUSE `board-2.bin.xz` out of the box). ALSA UCM2 `HiFi.conf` adds `HDMI0` (`hw:${CardId},4`, `MultiMedia5`, `DP0 Jack`) and `HDMI1` (`hw:${CardId},5`, `MultiMedia6`, `DP1 Jack`) reusing the stock X13s AudioReach topology, keeping `DISPLAY_PORT_RX_0/1 Audio Mixer MultiMedia5/6 = 1` enabled in `SectionVerb` so PipeWire's ACP probe opens `hw:0,4`/`hw:0,5` without `-EINVAL` and exposes all 4 UCM devices (`Speaker`, `Mic`, `HDMI0`, `HDMI1`) cleanly.
  - Patch `0043` (`7dae7a1da`, `drivers/gpu/drm/msm/dp/dp_display.c`) balances `pm_runtime_resume_and_get()`/`pm_runtime_put_sync()` across repeated `msm_dp_hpd_plug_handle()` and `msm_dp_bridge_detect()` calls via `was_plugged` under `plugged_lock`.
  - Verified live on the TW220: `/sys/firmware/devicetree/base/.../qcom,calibration-variant = NTM_TW220` (`wlP6p1s0` up cleanly), `dp0-dai-link`/`dp1-dai-link` present, `aplay -l` lists `MultiMedia5`/`MultiMedia6` (`dev 4`/`5`), `amixer -c 0 contents` exposes `DP0 Jack`/`DP1 Jack` & mixers, `alsaucm -c hw:0 set _verb HiFi list _devices` returns `Speaker`, `Mic`, `HDMI0`, `HDMI1` (`rc=0`), and `ae90000`/`ae98000` return to `runtime_status=suspended`.

### 2.3 Video acceleration (`qcom-iris`, verified 2026-12-17)
- `devicetree/002-sc8280xp-describe-venus.patch` adds Venus. To test: `v4l2-ctl --list-devices`, then `gst-launch-1.0 ... v4l2h264dec` or `ffmpeg -c:v h264_v4l2m2m`. You need the Venus firmware copied from the Windows DriverStore (check the file name in `devicetree/002-*` / the venus `firmware-name`). Probably a quick win.
- **Verified live (`s1-compat` UKI `0e1b3096...`):** `&iris` loads `qcvss8280.mbn` cleanly and exposes `/dev/video0` (`Iris Decoder`: `NV12`/`Q08C`/`P010`/`Q10C` <- `H264`/`HEVC`/`VP90`) and `/dev/video1` (`Iris Encoder`: `NV12`/`Q08C` -> `H264`/`HEVC`). `ffmpeg -nostdin ... -c:v vp9_v4l2m2m` hardware-decoded 60 frames of `1280x720` VP9 at `22.5x` (`rc=0`, zero kernel/SMMU errors; openSUSE OSS `ffmpeg` omits patent-encumbered `h264_v4l2m2m`). `aa00000.video-codec` autosuspended back to `runtime_status=suspended`, and a subsequent 20 s `rtcwake -m freeze -s 20` hit continuous `AOSD` (`21.23 s`, `407,520,256` ticks, `ddr` `21.23 s`, `adsp` `8 -> 9`, `cxsd = 0`).

- **Verified (2026-12-17, Stage 2):**
  - Patch `0044-remoteproc-qcom-q6v5_pas-enable-cx-and-mxc-proxy-pds-for-sc8280xp-nsp0.patch` adds `proxy_pd_names = { "cx", "mxc" }` to `sc8280xp_nsp0_resource`. With `qccdsp8280.mbn` (`3,571,712` B) + `cdspr.jsn` installed under `/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/` (and excluded from initramfs), `remoteproc2` (`cdsp`) boots cleanly via `tw220-cdsp.service`, creates `/dev/fastrpc-cdsp` and `/dev/fastrpc-cdsp-secure`, and sleeps in `qcom_stats/cdsp` across `AOSD` deep sleep (`+27.73 s` continuous on `s2d`).

### 2.4 Sensors (`SLPI` + SSC userspace verified 2026-12-17)
- SLPI boots. What's missing is the userspace: `hexagonrpcd` + `libssc` / `iio-sensor-proxy` with the SSC config from Windows (`aeob/` has no sensor registry). Needed for auto-rotate on a tablet. Follow the postmarketOS sc8280xp/sm8250 SSC guides.
- **Live test (`s1-clean` UKI, 2026-12-17):** Manually starting `remoteproc0` (`echo start > /sys/class/remoteproc/remoteproc0/state`) loaded `qcslpi8280.mbn` (`6,254,592` B) cleanly without crashing (`state=running`), but without SSC userspace `SLPI` never enters sleep (`qcom_stats/slpi` stays `0`) and blocks `DDR LPM` and `AOSD` even across subsequent `echo stop > /sys/class/remoteproc/remoteproc0/state` (`DDR` drops only to `200 MHz`, zero remaining Linux clock/genpd/interconnect votes for `SLPI`, `aosd`/`ddr` stay stuck at `1`) until a clean reboot where `SLPI` is not started (`f1a391a1...`, restoring `ddr` and `20.49 s` `AOSD`). Keep `qcslpi8280.mbn` out of initramfs and `SLPI` offline until SSC userspace is wired up.
- **Verified working + cold-boot `AOSD` (`s2d` UKI `1291715b...`, `BOOT_ID=398f323c-51cd-4049-831c-8084437ebc83`, 2026-12-17):**
  - Staging Windows DriverStore `sensors/config/*.json` (`26` files), live `sensors/registry` (`173` files), LF-normalized `sns_reg.conf`, and 6 LF-normalized `socinfo` files (`hw_platform=QRD`, `soc_id=449`, `platform_subtype_id=0`, `platform_version=65536`, `revision=3.1`, `platform_subtype=Unknown`) under `/usr/share/qcom/sc8280xp/Ntmer/tw220/`, plus `hexagonrpc`, `libssc 0.4.4`, and `iio-sensor-proxy 3.9` with systemd units (`tw220-slpi.service` waiting up to 10 s for `/dev/fastrpc-sdsp`, `hexagonrpcd-sdsp.service` ordered `Before=iio-sensor-proxy.service`) and `rootfs/overlay/etc/udev/rules.d/81-tw220-iio-sensor-proxy.rules` (`IIO_SENSOR_PROXY_TYPE+="ssc-accel ssc-light ssc-compass"`, `ACCEL_MOUNT_MATRIX="-1, 0, 0; 0, -1, 0; 0, 0, 1"`) brings up all sensors automatically at cold boot.
  - Note: `hexagonrpcd` (`apps_std.c`) intentionally rejects SLPI's initial registry write probes (`temp.json`, `sns_reg_version`), so SLPI completes its registry handshake ~48 s after boot and then brings sensors online with `hexagonrpcd` quiet thereafter.
  - Verified live via `busctl` and `monitor-sensor`: `HasAccelerometer=true` (`normal`, `tilted-up`), `HasAmbientLight=true` (`~36.3–36.5 lux`), `HasCompass=true` (`~56.2–56.7°`).
  - Settled 20 s `rtcwake -m freeze -s 20` on `s2d` with `CDSP`, `SLPI`, `hexagonrpcd-sdsp`, and `iio-sensor-proxy` all running: `WAKE_RC=0`, `aosd` `0 -> 2` (`+20.89 s`), `ddr` `0 -> 6` (`+20.91 s`), `adsp` `+26.25 s`, `cdsp` `+27.73 s`, `slpi` `+27.73 s`, `cxsd = 0`, `boot_id` unchanged.

### 2.5 Cameras (Rear `ov13b10`, Front `gc5035`, and IR `ov9234` + IR Flood LED verified 2026-12-17)
- **Kernel patches `0045`–`0051` + `kernel/tw220.config` (`CONFIG_SC_CAMCC_8280XP=m`, `CONFIG_VIDEO_QCOM_CAMSS=m`, `CONFIG_I2C_QCOM_CCI=m`, `CONFIG_VIDEO_OV13B10=m`, `CONFIG_VIDEO_OV9734=m`, `CONFIG_VIDEO_GC5035=m`, `CONFIG_LEDS_CLASS_FLASH=m`, `CONFIG_LEDS_QCOM_FLASH=m`, `CONFIG_LEDS_TRIGGERS=y`, `CONFIG_DMABUF_HEAPS=y`, `CONFIG_DMABUF_HEAPS_SYSTEM=m`):**
  - `0045`: fixes a mainline `i2c-qcom-cci` NULL-pointer dereference by initializing `irq_complete` for both master `0` and master `1`.
  - `0046`: adds OF/DT support, regulator/clock power sequencing, `19.2 MHz` XVCLK handling for `ov13b10`, and monochrome `ov9234` variant + double-power-off probe guard to `ov9734`.
  - `0047`: adds OF-native `gc5035` driver (`drivers/media/i2c/gc5035.c`).
  - `0048`: fixes PM8008 `vreg_l3q` (`1.8 V`) / `vreg_l5q` (`2.8 V`) voltages, enables `&camss`, `&cci1`/`&cci1_i2c0` -> rear `ov13b10` (`0x36`, `CSIPHY2`, 4-lane `560 MHz`, `MCLK2 19.2 MHz`, `reset=tlmm 59`, `pwdn=tlmm 66`), `&cci2`/`&cci2_i2c1` -> front `gc5035` (`0x37`, `CSIPHY3`, 2-lane `438 MHz`, `MCLK3 24 MHz`, `reset=tlmm 15`, `pwdn=tlmm 67`). Note that `v4l2-ctl`/`media-ctl` pipeline links require matching sensor format `SGRBG10_1X10` (FourCC `pgAA`) across every pad.
  - `0049`: adds `sc8280xp` combo `CSIPHY3` upper-half support (`DL2` + `CLK1` on `DL3`, `COMMON_CTRL5 = BIT(6)`, `COMMON_CTRL0` reset pulse), mutable `gc5035`/`ov9234` sensor links on `msm_csiphy3:0` with `csid_set_stream()` PHY/lane refresh so `gc5035` <-> `ov9234` can switch without tearing down `msm_csiphy3 -> msm_csid`, and `camss-csid-gen2` + `camss-vfe` RDI `Y10_1X10` -> `Y16_1X16` (`V4L2_PIX_FMT_Y16`, MSB-aligned `PLAIN16`) unpack for `libcamera`/`omaface`.
  - `0050`: registers `"ov9234-ir"` LED trigger in `ov9734.c` when `mbus_code == MEDIA_BUS_FMT_Y10_1X10` (`LED_FULL` during streaming, `LED_OFF` on stop/power-off/remove).
  - `0051`: adds `pmc8280c_flash` (`qcom,pm8350c-flash-led`) in `sc8280xp-pmics.dtsi`, enables `&cci0` (`cci0_i2c1`) + `camera@36` (`ov9234` on `CSIPHY3` `endpoint@1` `clock-lanes = <6>; data-lanes = <2>;`, `180 MHz`), and enables the PM8350C IR flood LED on paired channels `<1>, <4>` (`350 mA` torch max, `700 mA` flash max, `linux,default-trigger = "ov9234-ir"`).
- **Rootfs `dma_heap` permission (`rootfs/overlay/`):** `/etc/modules-load.d/tw220-camera.conf` (`system_heap`) and `/etc/udev/rules.d/60-tw220-dma-heap.rules` (`SUBSYSTEM=="dma_heap", KERNEL=="system", GROUP="video", MODE="0660"`) resolve `libcamera` `DmaBufAllocator: Could not open any dma-buf provider`.
- **Verified live on `s2e` (`2026-12-17`):**
  - IR `ov9234` (`3-0036`, `1296x734`): `Y16` (`9,512,640` B across 5 frames, MSB-aligned with `low6_nz = 0.000`) and `Y10P` (`5,989,440` B) verified cleanly; `/sys/class/leds/ir:flash` `[ov9234-ir]` transitions `0 -> 255 -> 0` automatically during streaming (`mean_u16` `1694.7` max `5632` vs `1008.4` max `2560` off).
  - Sequential switching `ov9234` (`Y16`) -> `gc5035` (`18,942,336` B `pgAA`) -> `ov9234` (`5,707,584` B `Y16`) without tearing down `msm_csiphy3 -> msm_csid0`, plus `ov13b10` (`49,271,040` B `pgAA`) and `gc5035` again; WirePlumber `libcamera` enumerates all 3 cameras (`ov9734`, `Built-in Back Camera`, `Built-in Front Camera`) with no `dma-buf provider` error.
  - Post-capture power-down & cold-boot sleep: `titan_top_gdsc` returns `off-0`, camera regulator consumer counts drop to `0`, and `rtcwake -m freeze -s 20` enters `aosd` `0 -> 1` (`+20.54 s`), `ddr` `0 -> 1` (`+20.55 s`), `cxsd = 0`.

### 2.6 EL2 (deferred — verified blockers)
- Inspected 2026-12-17: `mokutil --sb-state` reports `SecureBoot enabled`; `systemd-boot` loads EFI drivers via UEFI `LoadImage` (checked against UEFI `db`, not shim MOK); `/efi` only has `20M` free alongside both Linux UKIs (`~69.6 MB` each); extracted Windows 11 24H2 `tcblaunch.exe` (`10.0.26100.9818`) falls in the build range `slbounce` warns removed the early transition-back path; and booting EL2 tears down QHEE, affecting PAS remoteprocs (`adsp`/`cdsp`/`slpi`/`qcom-iris`) unless pre-booted via `qebspil`. Deferred rather than risking Secure Boot or `AOSD` regressions.

### 2.7 Audio (working 2026-12-16)
- Hardware: two WSA8830 speaker amps on the WSA SoundWire bus (left `0,1`, right `0,2`) and digital mics on
  the VA macro. There's no headphone jack and no WCD938x codec. The DT sound node (wsa + va links) matches the
  X13s and gaokun3 ones.
- There is no TW220 topology, but the X13s one (`SC8280XP-LENOVO-X13S-tplg.bin`) works. The openSUSE build
  links it as `firmware/updates/qcom/sc8280xp/SC8280XP-NTMER-TW220-tplg.bin.xz`.
- UCM: `rootfs/overlay/usr/share/alsa/ucm2/Ntmer/TW220/`, picked up via
  `conf.d/sc8280xp/<card long name>.conf`, because the stock `sc8280xp.conf` errors on anything but the X13s.
  Speaker = PCM 1 (MultiMedia2 to WSA), Mic = PCM 3 (MultiMedia4 from VA, DMIC0/1, mono).
  The long name includes the firmware version (`NTM_N1_1.0.0.676`), so a firmware update needs a renamed file.
- Loudness: `sound/soc/qcom/sc8280xp.c` caps WSA digital volume at 81 (-3 dB) and PA volume at 17 (0 dB),
  because Linux has no speaker protection. The UCM sets both caps and leaves volume to PipeWire in software.
  Nic finds YouTube at 100% loud enough. Don't raise the caps without speaker protection.
- Still to test: whether the channels are swapped (hard to hear on this chassis), DMIC2/3, and an upstream-able
  TW220 topology plus a UCM entry keyed on DMI (board_vendor "Ntmer Corporation", product_name "TW220").

---

## 3. Omarchy on this device

- **Omarchy 4.5 (Nov 2026) is the first release beyond x86_64.** It targets Apple Silicon; Snapdragon X support is described as preliminary or still in progress.
- The TW220 is **8cx Gen 3 (sc8280xp)**, not Snapdragon X, so any Omarchy ARM kernel won't know this board. The realistic path:
  1. Install Arch Linux ARM / Omarchy's ARM base on a partition carved from the Windows NVMe.
  2. Replace the kernel with your own build (TW220 DTB + the patches above), packaged as a signed UKI through the shim/MOK chain.
  3. Copy firmware from Windows (adsp/cdsp/slpi/gpu/venus/wifi board file; see `wifi/patch-board-file.sh`).
  4. Install Omarchy's Hyprland config on top.
- Dual boot: shim/systemd-boot on the shared ESP, with Windows Boot Manager kept as an entry. **Back up the ESP and BitLocker recovery key before resizing.**

---

## 4. Suggested order of work

1. Boot loop + SSH, using the existing repo patches on a 7.4-rc kernel (expect efifb only).
2. Display: apply the `display/` drafts, compile, iterate with §1.5.
3. Upstream the panel variant + binding + TW220 display DT, or send them to miasvanklei first as a PR.
4. Suspend drain (§2.1), likely much better once msm display is active.
5. Video accel → DP alt mode → sensors → cameras → EL2.

## Sources
- Upstream repo: https://github.com/miasvanklei/robo-kala-ntmer-tw220
- SC8280XP DSI series v3: https://ratatoskr.run/lkml/2026/02/3432519/t , LKML v2 4/4: https://lkml.org/lkml/2026/2/28/316
- gaokun3 panel DT: https://ratatoskr.run/lkml/2026/06/17191230/t
- gaokun3 dual-DSI regression workaround: https://github.com/mdlvnn/gaokun3-msm-dsi-fix
- gaokun3 patch set: https://github.com/right-0903/linux-gaokun
- Omarchy 4.5: https://phoronix.com/news/Omarchy-4.5-Released , https://phoronix.com/news/Omarchy-4.5-RC1
- X13s reference: https://aarch64-laptops.github.io/laptop/thinkpad-x13s
