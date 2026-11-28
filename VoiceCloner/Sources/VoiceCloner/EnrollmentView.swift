import SwiftUI

extension EnrollStep {
    /// How to read the line, written like a stage direction in a script.
    var direction: String {
        switch kind {
        case "natural": "as yourself, like you’re telling a friend about your day"
        case "happy": "thrilled, like you just got amazing news"
        case "angry": "furious"
        case "sad": "heartbroken"
        case "whisper": "whispering, like it’s a secret"
        case "hype": "on stage, full energy"
        default: instruction
        }
    }
}

struct EnrollmentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.enrollment {
            if session.phase == .finished {
                EnrollmentFinished(session: session)
            } else {
                EnrollmentStep(session: session)
            }
        }
    }
}

/// One lamp per take, lit once it's recorded.
struct TakeLamps: View {
    let steps: [EnrollStep]
    let done: Set<String>
    var current: Int?
    var live = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                VStack(spacing: 8) {
                    Lamp(state: state(index, step))
                    Text(step.label)
                        .font(.system(size: 11, weight: index == current ? .semibold : .regular))
                        .foregroundStyle(index == current ? Booth.ink : Booth.dust)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(done.count) of \(steps.count) takes recorded")
    }

    private func state(_ index: Int, _ step: EnrollStep) -> Lamp.State {
        if index == current { return live ? .live : (done.contains(step.kind) ? .lit : .next) }
        return done.contains(step.kind) ? .lit : .off
    }
}

private struct EnrollmentStep: View {
    @Environment(AppModel.self) private var model
    let session: EnrollmentSession
    private var step: EnrollStep { session.step }
    private var live: Bool { session.phase == .listening || session.phase == .recording }

    var body: some View {
        BoothScene {
            VStack(alignment: .leading, spacing: 0) {
                Text(session.single
                     ? "Replacing the \(step.label.lowercased()) take for \(session.voiceName)"
                     : "Take \(session.index + 1) of \(session.steps.count)")
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Booth.dust)
                Text("(\(step.direction))")
                    .font(.spoken(19).italic())
                    .foregroundStyle(Booth.dust)
                    .padding(.top, 22)
                Text(step.phrase)
                    .font(.spoken(step.phrase.count > 160 ? 27 : 33))
                    .lineSpacing(step.phrase.count > 160 ? 6 : 8)
                    .foregroundStyle(session.phase == .recording ? Booth.ink : Booth.ink.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.top, 10)
                status
                    .frame(minHeight: 96, alignment: .topLeading)
                    .padding(.top, 30)
            }
        } side: {
            VStack(spacing: 18) {
                ZStack {
                    VoiceOrb(level: live ? model.mic.level : (session.phase == .checking ? 0.16 : 0.05),
                             colors: step.colors, scope: live ? model.mic.scope : nil, active: live)
                    if case .accepted = session.phase {
                        SuccessBadge(colors: step.colors, size: 74)
                    }
                }
                if !session.single {
                    TakeLamps(steps: session.steps, done: session.done, current: session.index,
                              live: session.phase == .recording)
                }
            }
        } footer: {
            MicrophoneControl {
                if session.phase != .checking { session.listen() }
            }
            Spacer()
            HStack(spacing: 10) {
                if session.canSkip && !session.single {
                    Button("Skip this take") { session.skip() }
                        .buttonStyle(.boothSecondary)
                        .disabled(session.phase == .checking)
                }
                if !session.single && session.index > 0 && session.done.contains("natural") {
                    Button("Finish setup") { model.finishEnrollment(voiceID: session.voiceID, greet: false) }
                        .buttonStyle(.boothSecondary)
                        .disabled(session.phase == .recording || session.phase == .checking)
                }
            }
        } accessory: {
            Button("Cancel") { model.cancelEnrollment() }
                .buttonStyle(.boothSecondary)
                .focusEffectDisabled()
                .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private var status: some View {
        switch session.phase {
        case .listening:
            Text("Read it out loud when you’re ready. Recording starts and stops on its own.")
                .font(.system(size: 14.5))
                .foregroundStyle(Booth.dust)
                .fixedSize(horizontal: false, vertical: true)
        case .recording:
            HStack(spacing: 14) {
                HStack(spacing: 9) {
                    Lamp(state: .live)
                    Text("Recording").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Booth.tally)
                    Text(String(format: "%.1f s", session.heard))
                        .font(.system(size: 14.5)).monospacedDigit().foregroundStyle(Booth.dust)
                }
                Button("Done") { session.stopNow() }
                    .buttonStyle(.boothSecondary)
                    .keyboardShortcut(.return, modifiers: [])
            }
        case .checking:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Checking the take…").font(.system(size: 14.5)).foregroundStyle(Booth.dust)
            }
        case .accepted(let warnings):
            if warnings.isEmpty {
                Label("Take saved", systemImage: "checkmark")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Booth.good)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(warnings, id: \.self) { warning in
                        Text(warning)
                            .font(.system(size: 14))
                            .foregroundStyle(Booth.lamp)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        Button(session.isLast ? "Keep it and finish" : "Keep this take") { session.next() }
                            .buttonStyle(.boothPrimary)
                            .keyboardShortcut(.defaultAction)
                        Button("Record again") { session.listen() }.buttonStyle(.boothSecondary)
                    }
                }
            }
        case .rejected(let message):
            VStack(alignment: .leading, spacing: 14) {
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(Booth.tally)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { session.listen() }
                    .buttonStyle(.boothPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        case .finished:
            EmptyView()
        }
    }
}

private struct EnrollmentFinished: View {
    @Environment(AppModel.self) private var model
    let session: EnrollmentSession

    var body: some View {
        BoothScene {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(session.voiceName) is ready.")
                    .font(.spoken(40))
                Text(summary)
                    .font(.system(size: 15))
                    .foregroundStyle(Booth.dust)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                Button("Open the studio") { model.finishEnrollment(voiceID: session.voiceID, greet: false) }
                    .buttonStyle(.boothPrimary)
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 30)
            }
        } side: {
            VStack(spacing: 18) {
                ZStack {
                    VoiceOrb(level: 0.18, colors: Theme.siri, active: false)
                    SuccessBadge(colors: Theme.siri, size: 80)
                }
                TakeLamps(steps: session.steps, done: session.done)
            }
        } footer: {
            PrivacyNote()
        }
    }

    private var summary: String {
        let count = session.done.count
        let missing = session.steps.count - count
        if missing == 0 { return "All six takes are recorded. Every delivery will use your own reading." }
        return "\(count) of \(session.steps.count) takes recorded. You can record the other \(missing == 1 ? "one" : "\(missing)") any time from the voice’s takes."
    }
}
