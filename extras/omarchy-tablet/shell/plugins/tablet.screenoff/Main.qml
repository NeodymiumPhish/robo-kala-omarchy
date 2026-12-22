// Screen timeout, seamless lock-on-wake, and battery auto-suspend for tablet use.
//
// Timeline (paired with Omarchy shell.json idle.screensaver = 300, idle.lock = 630):
// - 5 min  (300s): Omarchy starts the native screensaver (`omarchy-screensaver`).
// - 7.5 min (450s): `lockArmMonitor` arms lock-on-dismiss without interrupting
//   the screensaver. Input between 7.5 min and 10 min triggers
//   `omarchy-system-lock` immediately on wake.
// - 10 min (600s):
//     * On battery (`Discharging`): suspends directly via `systemctl suspend`
//       (which locks via `omarchy-sleep-lock` before entering `s2idle`).
//     * On AC power (or if suspend is disabled): blanks the OLED (`dpms off`)
//       and locks silently (ignoring the brief compositor bounce from
//       `omarchy-system-lock`), re-checking every 5 min so unplugging later
//       still suspends automatically.
// - While already locked (e.g. manual lock or accidental lock-screen wake):
//   blanks the OLED after 20 s (`lockedTimeoutSeconds`), then suspends on
//   battery after `suspendAfterLockedBlankSeconds` (300 s).
//
// Respects Wayland idle inhibitors, D-Bus `org.freedesktop.ScreenSaver`
// inhibitors (Zen/Firefox, Chromium, Electron, VLC), Omarchy's stay-awake
// toggle, `suspend-off`, and `omarchy-sleep-disabled`.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Item {
  id: root

  property var shell: null
  property var manifest: null

  readonly property int lockAfterSeconds: 450
  readonly property int timeoutSeconds: 600
  readonly property int lockedTimeoutSeconds: 20
  readonly property int blankGraceMs: 2000
  readonly property int suspendAfterLockedBlankSeconds: 300
  readonly property int recheckIntervalMs: 30000

  // Omarchy's stay-awake state is a file that exists while it is on. Read it
  // from there: a service plugin is not handed the idle service
  // (shell.firstPartyServiceFor returns null without bar capabilities).
  property bool stayAwake: false
  FileView {
    id: stayAwakeFile
    path: Quickshell.env("HOME") + "/.local/state/omarchy/indicators/stay-awake"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.stayAwake = true
    onLoadFailed: root.stayAwake = false
  }

  property bool blanked: false
  property bool lockArmed: false
  property bool lockedTriggerPending: false
  property bool wakeArmed: false
  property bool suspendingFromIdle: false
  // Set when an app held an org.freedesktop.ScreenSaver D-Bus inhibit across
  // an IdleMonitor timeout. Once the inhibit clears, wait another full timeout
  // of uninhibited idle before acting so brief drops between videos or ads do
  // not interrupt playback.
  property bool wasAppInhibited: false
  property double inhibitClearedAt: 0

  function dpms(action) {
    Quickshell.execDetached(["hyprctl", "dispatch", 'hl.dsp.dpms({ action = "' + action + '" })'])
  }

  function lockNow(autoScanFace) {
    if (autoScanFace) {
      Quickshell.execDetached([
        "bash", "-c",
        "omarchy-system-lock >/dev/null 2>&1; omarchy-shell lock scanFace >/dev/null 2>&1"
      ])
    } else {
      Quickshell.execDetached(["omarchy-system-lock"])
    }
  }

  function wakeLockFace() {
    Quickshell.execDetached(["omarchy-shell", "lock", "wake"])
  }

  function blank(alsoLock) {
    if (root.blanked) return
    root.blanked = true
    root.lockArmed = false
    root.lockedTriggerPending = false
    root.wakeArmed = false
    recheckTimer.stop()
    blankGraceTimer.restart()
    if (root.suspendAfterLockedBlankSeconds > 0) {
      suspendTimer.interval = root.suspendAfterLockedBlankSeconds * 1000
      suspendTimer.restart()
    }
    dpms("off")
    if (alsoLock) lockNow(false)
  }

  function unblank() {
    recheckTimer.stop()
    blankGraceTimer.stop()
    suspendTimer.stop()
    root.lockedTriggerPending = false
    root.wakeArmed = false
    if (root.blanked) {
      root.blanked = false
      dpms("on")
      wakeLockFace()
    }
  }

  function probeIdleService() {
    if (!idleStatusProbe.running) idleStatusProbe.running = true
  }

  function probeLockState() {
    if (!lockStateProbe.running) lockStateProbe.running = true
  }

  function handleLockState(raw) {
    if (root.blanked || root.stayAwake || !lockedMonitor.isIdle) return
    if (String(raw).trim() === "true") {
      root.lockedTriggerPending = true
      probeIdleService()
    }
  }

  function handleIdleStatus(raw) {
    if (root.stayAwake || root.blanked || root.suspendingFromIdle) {
      root.lockedTriggerPending = false
      return
    }

    var atFullTimeout = monitor.isIdle
    var atLockedTimeout = root.lockedTriggerPending && lockedMonitor.isIdle
    var atLockArm = lockArmMonitor.isIdle && !root.lockArmed
    if (!atFullTimeout && !atLockedTimeout && !atLockArm) {
      root.lockedTriggerPending = false
      return
    }

    var inhibited = false
    try {
      var data = JSON.parse(raw)
      if (data && data.stayAwake === true) {
        root.lockedTriggerPending = false
        return
      }
      inhibited = Array.isArray(data && data.appInhibitors) && data.appInhibitors.length > 0
    } catch (e) {
      inhibited = false
    }

    if (inhibited) {
      root.lockedTriggerPending = false
      root.wasAppInhibited = true
      root.inhibitClearedAt = 0
      if (!recheckTimer.running) recheckTimer.start()
      return
    }

    var now = Date.now()
    if (root.wasAppInhibited) {
      if (root.inhibitClearedAt === 0) {
        root.inhibitClearedAt = now
        if (!recheckTimer.running) recheckTimer.start()
        return
      }
      var elapsedMs = now - root.inhibitClearedAt
      if (atLockArm && !atFullTimeout && !atLockedTimeout) {
        if (elapsedMs >= root.lockAfterSeconds * 1000) root.lockArmed = true
        else if (!recheckTimer.running) recheckTimer.start()
        return
      }
      if (elapsedMs < root.timeoutSeconds * 1000) {
        if (!recheckTimer.running) recheckTimer.start()
        return
      }
    }

    if (atFullTimeout) {
      // 10 min reached: check if we should suspend directly (on battery) or
      // blank + lock silently (on AC / suspend disabled).
      recheckTimer.stop()
      if (!idleTimeoutActionProbe.running) idleTimeoutActionProbe.running = true
      return
    }

    if (atLockedTimeout) {
      // Already locked for 20 s: blank OLED and arm delayed battery suspend.
      blank(false)
      return
    }

    if (atLockArm) {
      // 7.5 min reached: arm lock-on-dismiss without disturbing the screensaver.
      root.lockArmed = true
    }
  }

  function handleIdleTimeoutAction(raw) {
    if (!monitor.isIdle || root.stayAwake || root.blanked || root.suspendingFromIdle) return
    var verdict = String(raw).trim()
    if (verdict === "suspend") {
      root.suspendingFromIdle = true
      root.lockArmed = false
      recheckTimer.stop()
      suspendTimer.stop()
      if (!suspendProcess.running) suspendProcess.running = true
      return
    }
    if (verdict === "ac") {
      blank(true)
    }
  }

  function apply() {
    if (root.stayAwake) {
      root.lockArmed = false
      unblank()
      return
    }

    if (monitor.isIdle) {
      if (!root.blanked && !root.suspendingFromIdle) probeIdleService()
      return
    }

    recheckTimer.stop()
    root.wasAppInhibited = false
    root.inhibitClearedAt = 0

    // Ignore the brief idle->active bounce emitted by the compositor when
    // omarchy-system-lock kills the screensaver right as we blank.
    if (root.blanked) {
      if (blankGraceTimer.running) return
      unblank()
    }
  }

  function handleSuspendCheck(raw) {
    if (!root.blanked || root.stayAwake || root.suspendingFromIdle) return
    var verdict = String(raw).trim()
    if (verdict === "awake") {
      unblank()
      return
    }
    if (verdict === "suspend") {
      root.suspendingFromIdle = true
      root.lockArmed = false
      if (!suspendProcess.running) suspendProcess.running = true
      return
    }
    // Still blanked (e.g. on AC power or briefly inhibited); re-arm so
    // unplugging later still suspends automatically.
    if (root.suspendAfterLockedBlankSeconds > 0 && !suspendTimer.running) {
      suspendTimer.interval = root.suspendAfterLockedBlankSeconds * 1000
      suspendTimer.restart()
    }
  }

  onStayAwakeChanged: apply()

  Process {
    id: idleStatusProbe
    command: ["omarchy-shell", "idle", "status"]
    stdout: StdioCollector {
      onStreamFinished: root.handleIdleStatus(text)
    }
  }

  Process {
    id: lockStateProbe
    command: ["omarchy-shell", "lock", "isLocked"]
    stdout: StdioCollector {
      onStreamFinished: root.handleLockState(text)
    }
  }

  // Decide action at the 10 min idle mark (suspend on battery, blank+lock on AC).
  Process {
    id: idleTimeoutActionProbe
    command: [
      "bash", "-c",
      "set -e; " +
      "[[ ! -f \"$HOME/.local/state/omarchy/indicators/stay-awake\" ]] || { echo skip; exit 0; }; " +
      "status=$(omarchy-shell idle status 2>/dev/null || echo '{}'); " +
      "if jq -e '(.stayAwake == true) or ((.appInhibitors // []) | length > 0)' <<<\"$status\" >/dev/null 2>&1; then echo skip; exit 0; fi; " +
      "if command -v omarchy-toggle-enabled >/dev/null 2>&1 && omarchy-toggle-enabled suspend-off >/dev/null 2>&1; then echo ac; exit 0; fi; " +
      "if command -v omarchy-sleep-disabled >/dev/null 2>&1 && omarchy-sleep-disabled >/dev/null 2>&1; then echo ac; exit 0; fi; " +
      "bat_status=$(cat /sys/class/power_supply/qcom-battmgr-bat/status 2>/dev/null || true); " +
      "[[ \"$bat_status\" == \"Discharging\" ]] && echo suspend || echo ac"
    ]
    stdout: StdioCollector {
      onStreamFinished: root.handleIdleTimeoutAction(text)
    }
  }

  // Used by suspendTimer when the screen was already blanked (e.g. manual lock
  // or plugged in -> later unplugged while blanked).
  Process {
    id: suspendCheckProcess
    command: [
      "bash", "-c",
      "set -e; " +
      "[[ ! -f \"$HOME/.local/state/omarchy/indicators/stay-awake\" ]] || { echo skip; exit 0; }; " +
      "if command -v omarchy-toggle-enabled >/dev/null 2>&1 && omarchy-toggle-enabled suspend-off >/dev/null 2>&1; then echo skip; exit 0; fi; " +
      "if command -v omarchy-sleep-disabled >/dev/null 2>&1 && omarchy-sleep-disabled >/dev/null 2>&1; then echo skip; exit 0; fi; " +
      "if ! hyprctl monitors -j 2>/dev/null | jq -e 'length > 0 and all(.[]; .dpmsStatus == false)' >/dev/null 2>&1; then echo awake; exit 0; fi; " +
      "bat_status=$(cat /sys/class/power_supply/qcom-battmgr-bat/status 2>/dev/null || true); " +
      "[[ \"$bat_status\" == \"Discharging\" ]] || { echo ac; exit 0; }; " +
      "status=$(omarchy-shell idle status 2>/dev/null || echo '{}'); " +
      "if jq -e '(.stayAwake == true) or ((.appInhibitors // []) | length > 0)' <<<\"$status\" >/dev/null 2>&1; then echo skip; exit 0; fi; " +
      "echo suspend"
    ]
    stdout: StdioCollector {
      onStreamFinished: root.handleSuspendCheck(text)
    }
  }

  Process {
    id: dpmsVerifyProcess
    command: [
      "bash", "-c",
      "if hyprctl monitors -j 2>/dev/null | jq -e 'length > 0 and all(.[]; .dpmsStatus == false)' >/dev/null 2>&1; then echo off; else echo on; fi"
    ]
    stdout: StdioCollector {
      onStreamFinished: {
        if (root.blanked && String(text).trim() === "on") root.unblank()
      }
    }
  }

  Process {
    id: suspendProcess
    command: ["systemctl", "suspend"]
    onExited: function(exitCode, exitStatus) {
      root.suspendingFromIdle = false
      root.lockArmed = false
      if (exitCode !== 0 && !root.blanked) {
        // Fallback if suspend was refused: still blank and lock silently.
        root.blank(true)
        return
      }
      // Returned from suspend: ensure display is awake onto the lock screen
      // and kick off face unlock right away.
      if (root.blanked) {
        root.unblank()
      } else {
        root.dpms("on")
        root.wakeLockFace()
      }
    }
  }

  Timer {
    id: blankGraceTimer
    interval: root.blankGraceMs
    repeat: false
    onTriggered: {
      if (root.blanked && !dpmsVerifyProcess.running) dpmsVerifyProcess.running = true
    }
  }

  Timer {
    id: suspendTimer
    interval: root.suspendAfterLockedBlankSeconds * 1000
    repeat: false
    onTriggered: {
      if (root.blanked && !root.stayAwake && !root.suspendingFromIdle && !suspendCheckProcess.running && !suspendProcess.running) {
        suspendCheckProcess.running = true
      }
    }
  }

  Timer {
    id: recheckTimer
    interval: root.recheckIntervalMs
    repeat: true
    onTriggered: {
      if ((monitor.isIdle || lockArmMonitor.isIdle || (root.lockedTriggerPending && lockedMonitor.isIdle)) && !root.stayAwake && !root.blanked && !root.suspendingFromIdle) {
        root.probeIdleService()
      } else {
        stop()
      }
    }
  }

  // 7.5 min idle: arm lock-on-dismiss while keeping the screensaver untouched.
  IdleMonitor {
    id: lockArmMonitor
    enabled: !root.blanked && !root.stayAwake && !root.suspendingFromIdle
    timeout: root.lockAfterSeconds
    respectInhibitors: true
    onIsIdleChanged: {
      if (isIdle) {
        if (!root.lockArmed) root.probeIdleService()
      } else {
        if (!root.blanked) {
          recheckTimer.stop()
          root.wasAppInhibited = false
          root.inhibitClearedAt = 0
        }
        if (root.lockArmed) {
          root.lockArmed = false
          root.lockNow(true)
        }
      }
    }
  }

  // 10 min idle: suspend directly on battery, or blank + lock silently on AC.
  IdleMonitor {
    id: monitor
    enabled: true
    timeout: root.timeoutSeconds
    respectInhibitors: true
    onIsIdleChanged: root.apply()
  }

  // 20 s idle while already locked: blanks manual locks and accidental wakes.
  IdleMonitor {
    id: lockedMonitor
    enabled: !root.blanked && !root.stayAwake && !root.suspendingFromIdle
    timeout: root.lockedTimeoutSeconds
    respectInhibitors: true
    onIsIdleChanged: {
      if (isIdle) {
        root.probeLockState()
      } else {
        root.lockedTriggerPending = false
      }
    }
  }

  // Armed once the post-blank grace window ends so any user input after a
  // compositor bounce still wakes DPMS cleanly.
  IdleMonitor {
    id: wakeMonitor
    enabled: root.blanked && !blankGraceTimer.running
    timeout: 1
    respectInhibitors: false
    onIsIdleChanged: {
      if (isIdle) {
        root.wakeArmed = true
      } else if (root.wakeArmed && root.blanked) {
        root.unblank()
      }
    }
  }
}
