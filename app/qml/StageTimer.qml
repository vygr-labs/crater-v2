// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

pragma Singleton
import QtQuick

// The stage display's timer: a service timer that counts up, or a countdown
// for a sermon or a slot. The operator starts it from the Stage dialog (the
// top bar's Stage button) and the stage display shows it beside the clock.
//
// Session state, like AppState, so it is not saved: a timer left running
// last Sunday means nothing this Sunday.
//
// Time is measured against the wall clock rather than by counting ticks.
// The tick only refreshes `now`, so a stalled frame or a busy render thread
// can make the display late, never wrong.
QtObject {
    id: root

    // "off", "elapsed" (counts up from zero) or "countdown".
    property string mode: "off"
    property bool running: false
    // Length of the countdown in ms. Unused while counting up.
    property real durationMs: 0

    // Time banked by earlier runs, and when the current run started.
    property real _bankedMs: 0
    property real _startedAt: 0
    property real now: Date.now()

    readonly property bool active: mode !== "off"
    readonly property real elapsedMs: _bankedMs + (running ? Math.max(0, now - _startedAt) : 0)
    // Negative once a countdown has run past zero.
    readonly property real remainingMs: durationMs - elapsedMs
    readonly property bool overtime: mode === "countdown" && remainingMs < 0
    // The last stretch of a countdown, so the stage can warn. How long is
    // Settings > Projection > Stage display > Warn; 0 never warns.
    readonly property real warnMs: {
        const m = SettingsService.stageDisplay.warnMinutes
        return (m === undefined ? 2 : m) * 60000
    }
    readonly property bool nearEnd: mode === "countdown" && warnMs > 0
                                    && remainingMs >= 0 && remainingMs <= warnMs

    // What the stage display and the top bar show: "1:04:09", "12:30",
    // or "+0:45" once a countdown is over.
    readonly property string text: {
        if (!active) return ""
        if (mode === "countdown") {
            // Rounded up, so a countdown shows 0:00 only at zero, and the
            // first second over reads +0:01.
            return remainingMs >= 0 ? _format(Math.ceil(remainingMs / 1000))
                                    : "+" + _format(Math.floor(-remainingMs / 1000) + 1)
        }
        return _format(Math.floor(elapsedMs / 1000))
    }

    function _format(totalSeconds) {
        const s = totalSeconds % 60
        const m = Math.floor(totalSeconds / 60) % 60
        const h = Math.floor(totalSeconds / 3600)
        const ss = (s < 10 ? "0" : "") + s
        if (h > 0) return h + ":" + (m < 10 ? "0" : "") + m + ":" + ss
        return m + ":" + ss
    }

    // How the running timer was set, so the Stage dialog opens on it:
    // "countdown" (a length), "until" (a time of day) or "elapsed".
    property string setAs: ""
    property int untilHour: 12
    property int untilMinute: 0
    // The moment an "until" countdown counts to.
    property real untilTargetMs: 0

    // Restart has nothing sensible to do for a time of day that has passed:
    // counting to it again would mean tomorrow. The operator sets a new time.
    readonly property bool canRestart:
        mode === "elapsed"
        || (mode === "countdown" && (setAs !== "until" || untilTargetMs > now))

    function startElapsed() {
        _begin("elapsed", 0)
        setAs = "elapsed"
    }

    function startCountdown(minutes) {
        _begin("countdown", Math.max(1, minutes) * 60000)
        setAs = "countdown"
    }

    // Any length, to the second. Zero or less does nothing.
    function startCountdownSeconds(seconds) {
        const s = Math.floor(seconds || 0)
        if (s <= 0) return
        _begin("countdown", s * 1000)
        setAs = "countdown"
    }

    // Down to a time of day (24-hour): today, or tomorrow if it has passed.
    // Becomes an ordinary countdown of the time left, so pausing and
    // starting again behave like any other.
    function startCountdownUntil(hour, minute) {
        const now = Date.now()
        const target = LiveMessages.untilTarget(hour, minute, now)
        _begin("countdown", Math.max(1000, target - now))
        setAs = "until"
        untilTargetMs = target
        untilHour = hour
        untilMinute = minute
    }

    // Starts again from the length it was given; a countdown to a time of
    // day counts down to that time again, not for its first length, and
    // only while that time is still ahead (see canRestart).
    function restart() {
        if (mode === "countdown" && setAs === "until") {
            if (untilTargetMs > Date.now()) startCountdownUntil(untilHour, untilMinute)
        }
        else if (mode === "countdown") _begin("countdown", durationMs)
        else if (mode === "elapsed") startElapsed()
    }

    function _begin(m, ms) {
        mode = m
        durationMs = ms
        _bankedMs = 0
        now = Date.now()
        _startedAt = now
        running = true
    }

    function pause() {
        if (!running) return
        now = Date.now()
        _bankedMs = elapsedMs
        running = false
    }

    function resume() {
        if (running || !active) return
        now = Date.now()
        _startedAt = now
        running = true
    }

    function stop() {
        running = false
        mode = "off"
        setAs = ""
        durationMs = 0
        _bankedMs = 0
    }

    // A quarter second, not a second: a one second tick that lands just
    // either side of the second boundary would make the display skip a
    // second or show one twice. The text only changes once a second, so
    // the extra ticks redraw nothing.
    property Timer _tick: Timer {
        interval: 250
        repeat: true
        running: root.running
        onTriggered: root.now = Date.now()
    }
}
