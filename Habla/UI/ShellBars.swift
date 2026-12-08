import SwiftUI

// The two shell bars. Keep both bars flat. Use hairlines, not shadows.
// Yellow marks the live microphone only: the dot, the wave, the timer.

/// The state dot. Pulse while the mic is live. Hold still under Reduce Motion.
struct PulsingDot: View {
    var color: Color
    var pulses: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = true

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .opacity(pulses && !reduceMotion ? (on ? 1 : 0.35) : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { on.toggle() }
            }
            .accessibilityHidden(true)
    }
}

/// The fixed status bar at the top of the main pane.
/// Answer one question at a glance: what is Habla doing now?
struct ShellStatusBar: View {
    var state: AppState
    /// Read once by the shell and shared with the dictate strip.
    /// One read keeps the two mode labels in agreement.
    var modeName: String

    private var controller: DictationController { state.controller }

    var body: some View {
        HStack(spacing: 10) {
            PulsingDot(color: dotColor, pulses: controller.isRecording && !controller.isPaused)
            Text(Self.stateWord(controller))
                .font(NothingFont.ui(13, weight: .semibold))
                .foregroundStyle(NothingColor.ink)
                .lineLimit(1)
            Text(contextText)
                .font(NothingFont.ui(12.5))
                .foregroundStyle(NothingColor.soft)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(contextText)
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(NothingColor.panelAlt)
        .overlay(Rectangle().fill(NothingColor.lineSoft).frame(height: 1), alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status")
        .accessibilityValue(accessibilityText)
    }

    @ViewBuilder private var trailing: some View {
        if controller.isRecording {
            DotWaveReadout(controller: controller, tint: controller.isPaused ? NothingColor.soft : NothingColor.accent)
                .frame(width: 150, height: 27)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(Self.clock(controller.recordingElapsed))
                    .font(NothingFont.dot(14))
                    .foregroundStyle(controller.isPaused ? NothingColor.soft : NothingColor.accentText)
            }
            transportButton(controller.isPaused ? String(localized: "Resume") : String(localized: "Pause")) { controller.togglePause() }
            // Listening reads Pause / Stop / Cancel. Paused reads Resume /
            // Finish / Discard: Finish inserts what you have, Discard drops it.
            transportButton(controller.isPaused ? String(localized: "Finish") : String(localized: "Stop")) { controller.toggle() }
            transportButton(controller.isPaused ? String(localized: "Discard") : String(localized: "Cancel")) { controller.cancel() }
        } else if controller.isBusy {
            DotWaveReadout(controller: controller, tint: NothingColor.soft, animated: true)
                .frame(width: 150, height: 27)
        }
        // At rest the strip stays clean: the delivery banner below it carries
        // the ending while it is fresh.
    }

    private func transportButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(NothingFont.ui(12, weight: .medium))
                .foregroundStyle(NothingColor.ink)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: NothingRadius.button).fill(NothingColor.cardAlt))
                .overlay(RoundedRectangle(cornerRadius: NothingRadius.button).strokeBorder(NothingColor.line, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button))
        }
        .buttonStyle(.plain)
    }

    private var dotColor: Color {
        if case .error = controller.phase { return NothingColor.alert }
        if controller.isRecording && !controller.isPaused { return NothingColor.accent }
        if controller.isBusy || controller.isPaused { return NothingColor.soft }
        return NothingColor.ready
    }

    /// One state word for the bar and the strip. Keep the two in one voice.
    static func stateWord(_ controller: DictationController) -> String {
        if controller.isPaused { return String(localized: "Paused") }
        switch controller.phase {
        case .idle: return String(localized: "Ready")
        case .recording: return String(localized: "Listening")
        case .transcribing: return String(localized: "Transcribing")
        case .transforming: return String(localized: "Cleaning up")
        case .inserting: return String(localized: "Inserting")
        case .error: return String(localized: "Needs attention")
        }
    }

    private var contextText: String {
        if case .error(let message) = controller.phase { return message }
        // At rest, name the active mode and the mic. Match the dictate strip.
        // The controller detail can name a past session mode. Do not show it at rest.
        let mode = String(localized: "\(modeName) mode")
        if controller.phase == .idle {
            // A fresh delivery rewrites the context, as in the mock: landed
            // names the landing, a fallback names why it fell back.
            if let fresh = freshRecord {
                if fresh.outcome?.contains("copied") == true {
                    return String(localized: "Insert wasn't available in that app")
                }
                if Self.endingText(for: fresh, at: Date()) != nil {
                    return String(localized: "Last dictation landed · \(mode)")
                }
            }
            if let mic = micName { return "\(mode) · \(mic)" }
            return mode
        }
        // While work runs, the detail carries warnings. Show it.
        if let detail = controller.statusDetail { return detail }
        if controller.isPaused { return String(localized: "\(mode) · your words so far are kept") }
        return mode
    }

    private var micName: String? {
        let uid = state.settings.inputDeviceUID ?? AudioInputDevices.defaultInputUID()
        guard let uid else { return nil }
        return AudioInputDevices.device(forUID: uid)?.name
    }

    /// The newest record, while its ending can still show.
    private var freshRecord: DictationRecord? {
        guard controller.phase == .idle, let last = state.history.records.first,
              Date().timeIntervalSince(Self.deliveryInstant(of: last)) < 7 else { return nil }
        return last
    }

    /// Map one record to its ending line. Keep this pure. Tests pin it. The
    /// Home delivery banner titles itself from this while it is fresh.
    static func endingText(for record: DictationRecord, at now: Date) -> String? {
        guard let outcome = record.outcome else { return nil }
        guard (0..<7).contains(now.timeIntervalSince(deliveryInstant(of: record))) else { return nil }
        // Match the outcome strings the controller writes.
        if outcome.contains("copied") { return String(localized: "Copied, paste anywhere") }
        if outcome == "pasted" || outcome == "typed" || outcome == "live-typed" {
            if let app = record.appName, !app.isEmpty { return String(localized: "Pasted into \(app)") }
            return String(localized: "Pasted")
        }
        return nil
    }

    /// When the text landed. Paused time is not in durationSeconds,
    /// so prefer the stamped instant when the record carries one.
    static func deliveryInstant(of record: DictationRecord) -> Date {
        record.deliveredAt ?? (record.date + record.durationSeconds + (record.processSeconds ?? 0))
    }

    private var accessibilityText: String {
        var parts = [Self.stateWord(controller), contextText]
        if controller.isRecording { parts.append(Self.clock(controller.recordingElapsed)) }
        if controller.phase == .idle, let last = state.history.records.first,
           let ending = Self.endingText(for: last, at: Date()) { parts.append(ending) }
        return parts.joined(separator: ", ")
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

/// The tap-to-talk strip. At rest it names the key. Live, it is the readout.
/// Tap it to start. Tap it again to stop and insert.
struct DictateStrip: View {
    var controller: DictationController
    /// Shared with the status bar. See ShellStatusBar.modeName.
    var modeName: String

    var body: some View {
        // Paused taps resume; the mock reads PAUSED · TAP TO RESUME.
        // Finishing stays on the shell bar's Stop, not on the strip.
        Button {
            if controller.isPaused { controller.togglePause() }
            else if !controller.isBusy || controller.isRecording { controller.toggle() }
        } label: {
            HStack(spacing: 10) {
                leading
                Spacer(minLength: 8)
                Text(modeName.uppercased())
                    .font(NothingFont.mono(10, weight: .medium))
                    .tracking(1)
                    .foregroundStyle(NothingColor.soft)
                    .padding(.leading, 10)
                    .overlay(Rectangle().fill(NothingColor.line).frame(width: 1).padding(.vertical, 2), alignment: .leading)
            }
            .padding(.horizontal, 14)
            .frame(height: 54)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: NothingRadius.strip).fill(NothingColor.accentSoft))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.strip).strokeBorder(NothingColor.accentText.opacity(0.85), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: NothingRadius.strip))
        }
        .buttonStyle(.plain)
        .disabled(controller.isBusy && !controller.isRecording)
        .accessibilityLabel({
            if controller.isPaused { return String(localized: "Resume dictation") }
            if controller.isRecording { return String(localized: "Stop dictation") }
            if controller.isBusy { return ShellStatusBar.stateWord(controller) }
            return String(localized: "Tap to talk")
        }())
        .accessibilityValue(ShellStatusBar.stateWord(controller))
    }

    @ViewBuilder private var leading: some View {
        if controller.isRecording {
            PulsingDot(color: controller.isPaused ? NothingColor.soft : NothingColor.accent,
                       pulses: !controller.isPaused)
            DotWaveReadout(controller: controller, tint: controller.isPaused ? NothingColor.soft : NothingColor.accent)
                .frame(maxWidth: .infinity)
                .frame(height: 27)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(ShellStatusBar.clock(controller.recordingElapsed))
                    .font(NothingFont.dot(15))
                    .foregroundStyle(controller.isPaused ? NothingColor.soft : NothingColor.accentText)
            }
        } else if controller.isBusy {
            DotWaveReadout(controller: controller, tint: NothingColor.soft, animated: true)
                .frame(maxWidth: .infinity)
                .frame(height: 27)
            Text(ShellStatusBar.stateWord(controller).uppercased())
                .font(NothingFont.dot(13))
                .foregroundStyle(NothingColor.soft)
        } else {
            Rectangle()
                .strokeBorder(NothingColor.accentText, lineWidth: 1.5)
                .frame(width: 9, height: 9)
            Text(String(localized: "Tap to talk").uppercased())
                .font(NothingFont.dot(17))
                .tracking(2)
                .foregroundStyle(NothingColor.accentText)
        }
    }
}

/// The live dot wave. Read the same level history as the recording panel.
/// Draw five rows. Light rows out from the centre as the level rises.
/// Set `animated` while work runs with no live mic: draw a slow grey wave.
struct DotWaveReadout: View {
    var controller: DictationController
    var tint: Color
    var animated = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if animated && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { timeline in
                canvas(at: timeline.date)
            }
        } else if animated {
            // Reduce Motion: hold one still wave frame.
            canvas(at: Date(timeIntervalSinceReferenceDate: 0))
        } else {
            canvas(at: nil)
        }
    }

    private func canvas(at date: Date?) -> some View {
        Canvas { context, size in
            let levels = controller.levelHistory
            guard date != nil || !levels.isEmpty, size.width > 12 else { return }
            let dot: CGFloat = 3
            let gap: CGFloat = 3
            let step = dot + gap
            let columns = max(8, Int(size.width / step))
            let rows = 5
            let centre = rows / 2
            let totalHeight = CGFloat(rows) * dot + CGFloat(rows - 1) * gap
            let top = (size.height - totalHeight) / 2
            for column in 0..<columns {
                let level: CGFloat
                if let date {
                    // No live mic. Run a slow sine so the bar still reads as working.
                    let t = date.timeIntervalSinceReferenceDate
                    level = 0.35 + 0.3 * CGFloat(sin(t * 3 - Double(column) * 0.35))
                } else {
                    // Spread the whole history across the full width.
                    // The newest level stays at the right edge.
                    let index = min(levels.count - 1,
                                    Int(Double(column + 1) / Double(columns) * Double(levels.count)))
                    level = CGFloat(levels[index])
                }
                let lit = min(centre, Int((level * CGFloat(centre) * 1.6).rounded()))
                for row in 0..<rows {
                    let distance = abs(row - centre)
                    guard distance <= lit || row == centre else { continue }
                    let opacity = row == centre ? max(0.35, 1 - Double(level) * 0.3) : 1 - Double(distance) * 0.22
                    let rect = CGRect(x: CGFloat(column) * step, y: top + CGFloat(row) * step, width: dot, height: dot)
                    context.fill(Path(ellipseIn: rect), with: .color(tint.opacity(opacity)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
