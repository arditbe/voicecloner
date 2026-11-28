import AppKit
import SwiftUI

let snapshotDirectory: String? = {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
    return args[i + 1]
}()

@main
struct VoiceClonerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("Alter", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 1020, minHeight: 720)
                .task {
                    delegate.model = model
                    if snapshotDirectory == nil && selfTestReference == nil && !micTestRequested {
                        await model.start()
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Voice…") {
                    model.stopSpeaking()
                    model.lastError = nil
                    model.phase = .welcome
                }
                .keyboardShortcut("n")
                .disabled(model.phase == .booting || model.phase == .enrolling)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if micTestRequested {
            Task { @MainActor in
                let ok = await runMicTest()
                print(ok ? "[mictest] PASS" : "[mictest] FAIL")
                exit(ok ? 0 : 1)
            }
        } else if let ref = selfTestReference {
            Task { @MainActor in
                let ok = await runSelfTest(reference: URL(fileURLWithPath: ref))
                print(ok ? "[selftest] PASS" : "[selftest] FAIL")
                exit(ok ? 0 : 1)
            }
        } else if let dir = snapshotDirectory {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                await renderSnapshots(to: URL(fileURLWithPath: dir))
                NSApp.terminate(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdown()
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Booth.felt.ignoresSafeArea()
            switch model.phase {
            case .booting: BootView()
            case .welcome: WelcomeView()
            case .enrolling: EnrollmentView()
            case .studio: StudioView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Booth.ink)
        .tint(Booth.lamp)
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: model.phase)
    }
}

/// The layout every non-studio screen shares: words on the left, the meter on the right.
struct BoothScene<Content: View, Side: View, Footer: View, Accessory: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var side: Side
    @ViewBuilder var footer: Footer
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Wordmark()
                Spacer()
                accessory
            }
            .padding(.top, 40)
            .padding(.horizontal, 40)
            HStack(alignment: .center, spacing: 48) {
                content
                    .frame(maxWidth: 580, alignment: .leading)
                Spacer(minLength: 0)
                side
                    .frame(width: 350)
            }
            .padding(.horizontal, 72)
            .frame(maxHeight: .infinity)
            HStack(alignment: .bottom) {
                footer
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 26)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

extension BoothScene where Accessory == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder side: () -> Side, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, side: side, footer: footer, accessory: { EmptyView() })
    }
}

struct BootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        BoothScene {
            VStack(alignment: .leading, spacing: 14) {
                if let error = model.engineError {
                    Text("The voice engine didn’t start.")
                        .font(.spoken(36))
                    Text(error)
                        .font(.system(size: 14))
                        .foregroundStyle(Booth.dust)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button("Try again") { model.retryEngine() }.buttonStyle(.boothPrimary)
                        Button("Open the log") { NSWorkspace.shared.open(EngineProcess.logURL) }.buttonStyle(.boothSecondary)
                    }
                    .padding(.top, 10)
                } else {
                    Text(model.engineStage + "…")
                        .font(.spoken(36))
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.3), value: model.engineStage)
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("The first start after a restart can take a minute.")
                            .font(.system(size: 14))
                            .foregroundStyle(Booth.dust)
                    }
                }
            }
        } side: {
            VoiceOrb(level: 0.06, colors: Theme.siri, active: false)
        } footer: {
            PrivacyNote()
        }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var name = "My voice"
    @State private var busy = false

    private var hasVoices: Bool { model.voices.contains(where: \.ready) }

    var body: some View {
        BoothScene {
            VStack(alignment: .leading, spacing: 0) {
                Text("Record a new voice")
                    .font(.spoken(40))
                Text("You’ll read six short lines out loud, each in a different mood. Only the first one is required, and the whole thing takes about two minutes.")
                    .font(.system(size: 15))
                    .foregroundStyle(Booth.dust)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 470, alignment: .leading)
                    .padding(.top, 14)

                Text("Name")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Booth.dust)
                    .padding(.top, 34)
                BoothField(placeholder: "My voice", text: $name, onSubmit: start)
                    .frame(maxWidth: 380)
                    .padding(.top, 7)
                MicrophoneControl { restartCheck() }
                    .padding(.top, 18)

                if let error = model.lastError {
                    Text(error)
                        .font(.system(size: 13))
                        .foregroundStyle(Booth.tally)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
                }
                HStack(spacing: 10) {
                    Button(action: start) {
                        HStack(spacing: 8) {
                            if busy { ProgressView().controlSize(.small) }
                            Text("Start recording")
                        }
                    }
                    .buttonStyle(.boothPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
                    if hasVoices {
                        Button("Back to the studio") {
                            model.lastError = nil
                            model.phase = .studio
                        }
                        .buttonStyle(.boothSecondary)
                    }
                }
                .padding(.top, 28)
            }
        } side: {
            VStack(spacing: 10) {
                VoiceOrb(level: model.mic.level, colors: Theme.siri, scope: model.mic.scope, active: model.mic.running)
                Text(checkCaption)
                    .font(.system(size: 13))
                    .foregroundStyle(Booth.dust)
                    .animation(.easeInOut(duration: 0.2), value: checkCaption)
            }
        } footer: {
            PrivacyNote()
            Spacer()
            Text("Only record your own voice, or one you have permission to use.")
                .font(.system(size: 11.5))
                .foregroundStyle(Booth.faint)
        }
        .onAppear(perform: startCheck)
        .onDisappear {
            // Leaving for setup hands the mic to the recorder; only stop it otherwise.
            if model.enrollment == nil { model.mic.stop() }
        }
    }

    private var checkCaption: String {
        if !model.mic.running { return "The orb listens to your microphone." }
        return model.mic.level > 0.25 ? "That’s coming through." : "Say something to check your microphone."
    }

    private func startCheck() {
        guard snapshotDirectory == nil else { return }
        Task {
            guard await MicRecorder.requestAccess() else {
                model.lastError = "Alter needs the microphone. Allow it in System Settings › Privacy & Security › Microphone."
                return
            }
            if model.phase == .welcome { try? model.mic.start() }
        }
    }

    private func restartCheck() {
        model.mic.stop()
        startCheck()
    }

    private func start() {
        guard !busy else { return }
        busy = true
        Task {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            await model.beginNewVoice(named: trimmed.isEmpty ? "My voice" : trimmed)
            busy = false
        }
    }
}
