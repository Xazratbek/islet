import Foundation
import Observation
import Darwin

/// Reports whether the screen is being recorded/captured right now, so the island can show an
/// iPhone-style red indicator. macOS has no public API for this; the private CoreGraphics call
/// `CGSIsScreenWatcherPresent()` returns true while any process holds a live screen-capture stream
/// (the built-in Cmd-Shift-5 recorder, QuickTime, OBS, Zoom/Meet screen share, Screen Sharing…).
/// Verified on macOS 26: false at rest, true for the whole duration of a `screencapture -V` session.
///
/// Resolved at runtime via `dlsym` so a missing/renamed private symbol degrades to "off" instead of
/// breaking the link.
@MainActor
@Observable
final class ScreenRecordingMonitor {
    private(set) var isRecording = false
    /// When the current recording started (best-effort), for a live elapsed timer.
    private(set) var startedAt: Date?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var trueStreak = 0

    private typealias WatcherFn = @convention(c) () -> Bool
    private static let probe: WatcherFn? = {
        // RTLD_DEFAULT searches every loaded image, including CoreGraphics.
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSIsScreenWatcherPresent") else {
            IsletLog.write("hud", "screen-recording: CGSIsScreenWatcherPresent unavailable")
            return nil
        }
        return unsafeBitCast(sym, to: WatcherFn.self)
    }()

    static var isSupported: Bool { probe != nil }

    func start() {
        guard timer == nil, Self.probe != nil else { return }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        trueStreak = 0
        if isRecording { isRecording = false; startedAt = nil }
    }

    private func poll() {
        let present = Self.probe?() ?? false
        if present {
            // Require two consecutive hits before showing, so Islet's own one-shot screenshots
            // (call-window OCR) don't flash the indicator.
            trueStreak += 1
            if trueStreak >= 2, !isRecording {
                isRecording = true
                startedAt = Date()
                IsletLog.write("hud", "screen recording started")
            }
        } else {
            trueStreak = 0
            if isRecording {
                isRecording = false
                startedAt = nil
                IsletLog.write("hud", "screen recording stopped")
            }
        }
    }
}
