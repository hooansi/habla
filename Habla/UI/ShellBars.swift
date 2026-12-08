import SwiftUI

// The two shell bars. Keep both bars flat. Use hairlines, not shadows.
// Yellow marks the live microphone only: the dot, the wave, the timer.

/// The fixed status bar at the top of the main pane.
/// Answer one question at a glance: what is Habla doing now?
struct ShellStatusBar: View {
    var state: AppState
    @State private var pulseOn = true

    private var controller: DictationController { state.controller }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 9, height: 9)
                .opacity(controller.isRecording && !controller.isPaused ? (pulseOn ? 1 : 0.35) : 1)
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { pulseOn.toggle() }
                }
            Text(stateWord)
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
                .frame(width: 150, height: 22)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(Self.clock(controller.recordingElapsed))
                    .font(NothingFont.dot(14))
                    .foregroundStyle(controller.isPaused ? NothingColor.soft : NothingColor.accentText)
            }
            transportButton(controller.isPaused ? String(localized: "Resume") : String(localized: "Pause")) { controller.togglePause() }
            transportButton(String(localized: "Stop")) { controller.toggle() }
            transportButton(String(localized: "Cancel")) { controller.cancel() }
        } else if controller.isBusy {
            DotWaveReadout(controller: controller, tint: NothingColor.soft, animated: true)
                .frame(width: 150, height: 22)
        } else if let ending {
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                Text(ending).font(NothingFont.ui(12.5))
            }
            .foregroundStyle(NothingColor.soft)
        }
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
        if case .error = controller.phase { return .orange }
        if controller.isRecording && !controller.isPaused { return NothingColor.accent }
        if controller.isBusy || controller.isPaused { return NothingColor.soft }
        return NothingColor.ready
    }

    private var stateWord: String {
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
        let mode = String(localized: "\(controller.activeMode.name) mode")
        if controller.phase == .idle {
            if let mic = micName { return "\(mode) · \(mic)" }
            return mode
        }
        // While work runs, the detail carries warnings. Show it.
        if let detail = controller.statusDetail { return detail }
        if controller.isPaused { return String(localized: "at \(Self.clock(controller.recordingElapsed))") }
        return mode
    }

    private var micName: String? {
        let uid = state.settings.inputDeviceUID ?? AudioInputDevices.defaultInputUID()
        guard let uid else { return nil }
        return AudioInputDevices.device(forUID: uid)?.name
    }

    /// The fresh ending line. Read the newest record for seven seconds.
    private var ending: String? {
        guard controller.phase == .idle, let last = state.history.records.first,
              (0..<7).contains(Date().timeIntervalSince(last.date)) else { return nil }
        switch last.outcome {
        case "pasted":
            if let app = last.appName, !app.isEmpty { return String(localized: "Pasted into \(app)") }
            return String(localized: "Pasted")
        case "copied-fallback", "copied-no-target":
            return String(localized: "Copied — paste anywhere")
        default: return nil
        }
    }

    private var accessibilityText: String {
        controller.isPaused ? String(localized: "Paused") : controller.statusText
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

    var body: some View {
        Button { if !controller.isBusy || controller.isRecording { controller.toggle() } } label: {
            HStack(spacing: 10) {
                leading
                Spacer(minLength: 8)
                Text(controller.activeMode.name.uppercased())
                    .font(NothingFont.mono(10, weight: .medium))
                    .tracking(1)
                    .foregroundStyle(NothingColor.soft)
                    .padding(.leading, 10)
                    .overlay(Rectangle().fill(NothingColor.line).frame(width: 1).padding(.vertical, 2), alignment: .leading)
            }
            .padding(.horizontal, 14)
            .frame(height: 54)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(NothingColor.accentSoft))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(NothingColor.accentText.opacity(0.55), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(controller.isBusy && !controller.isRecording)
        .accessibilityLabel(controller.isRecording ? "Stop dictation" : "Tap to talk")
        .accessibilityValue(controller.isPaused ? String(localized: "Paused") : controller.statusText)
    }

    @ViewBuilder private var leading: some View {
        if controller.isRecording {
            Circle()
                .fill(controller.isPaused ? NothingColor.soft : NothingColor.accent)
                .frame(width: 9, height: 9)
            DotWaveReadout(controller: controller, tint: controller.isPaused ? NothingColor.soft : NothingColor.accent)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(ShellStatusBar.clock(controller.recordingElapsed))
                    .font(NothingFont.dot(15))
                    .foregroundStyle(controller.isPaused ? NothingColor.soft : NothingColor.accentText)
            }
        } else if controller.isBusy {
            DotWaveReadout(controller: controller, tint: NothingColor.soft, animated: true)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
            Text("TRANSCRIBING")
                .font(NothingFont.dot(13))
                .foregroundStyle(NothingColor.soft)
        } else {
            Rectangle()
                .strokeBorder(NothingColor.accentText, lineWidth: 1.5)
                .frame(width: 9, height: 9)
            Text("TAP TO TALK")
                .font(NothingFont.dot(15))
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

    var body: some View {
        if animated {
            TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { timeline in
                canvas(at: timeline.date)
            }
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
                    // Sample the newest levels. Keep the newest at the right edge.
                    let index = levels.count - columns + column
                    level = index >= 0 ? CGFloat(levels[index]) : 0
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
