import AppKit
import AVFoundation
import QuartzCore
import SwiftUI

/// Render actual AppKit-backed windows so native editors, lists, and controls are
/// included. ImageRenderer alone replaces these controls with warning graphics.
@MainActor
func renderSnapshots(to dir: URL) async {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let originalAppearance = NSApp.appearance
    defer { NSApp.appearance = originalAppearance }
    let take = TakeInfo(seconds: 13.4, levelDb: -28, snrDb: 38, warnings: [], recorded: "")
    let voice = Voice(id: "my-voice-1a2b3c", name: "My voice", created: "2026-11-27T19:00:00+00:00", pitchHz: 142,
                      takes: ["natural": take, "happy": take, "angry": take, "sad": take, "hype": take], ready: true)
    let other = Voice(id: "studio-voice-9f8e7d", name: "Studio voice", created: "2026-11-26T19:00:00+00:00", pitchHz: 210,
                      takes: ["natural": take], ready: true)
    let clips = [
        Clip(url: URL(fileURLWithPath: "/tmp/a.wav"), text: "I've had it. This is the last time I'm cleaning up your mess!",
             style: "angry", voiceName: "My voice", seconds: 4.2, created: Date()),
        Clip(url: URL(fileURLWithPath: "/tmp/b.wav"), text: "Under city lights we're dancing slow\nEvery star is shining just for you",
             style: "sing", voiceName: "My voice", seconds: 15.0, created: Date()),
        Clip(url: URL(fileURLWithPath: "/tmp/c.wav"), text: "Woke up early had a vision made a plan",
             style: "rap", voiceName: "My voice", seconds: 16.2, created: Date()),
        Clip(url: URL(fileURLWithPath: "/tmp/d.wav"), text: "Come closer. I have a secret, and nobody else can know.",
             style: "whisper", voiceName: "Studio voice", seconds: 3.6, created: Date()),
    ]

    func save<V: View>(_ name: String, _ view: V, size: CGSize, dark: Bool = true) async {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        NSApp.appearance = appearance
        let host = NSHostingController(rootView: view.frame(width: size.width, height: size.height)
            .preferredColorScheme(dark ? .dark : .light))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Voice Cloner"
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -4000, y: 0))
        window.makeKeyAndOrderFront(nil)
        host.view.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(name.hasPrefix("07-") || name.hasPrefix("09-") ? 650 : 220))
        window.displayIfNeeded()
        CATransaction.flush()
        let capture = window.contentView?.superview ?? host.view
        if let bitmap = capture.bitmapImageRepForCachingDisplay(in: capture.bounds) {
            capture.cacheDisplay(in: capture.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent(name + ".png"))
                print("wrote", dir.appendingPathComponent(name + ".png").path)
            }
        } else { print("snapshot failed:", name) }
        window.close()
    }

    func shot(_ name: String, dark: Bool = true, size: CGSize = CGSize(width: 1320, height: 860),
              _ configure: (AppModel) -> Void) async {
        let model = AppModel()
        configure(model)
        await save(name, RootView().environment(model), size: size, dark: dark)
    }

    func studio(_ model: AppModel, style: String = "natural") {
        model.phase = .studio
        model.voices = [voice, other]
        model.selectedVoiceID = voice.id
        model.styleID = style
        model.script = StyleCatalog.style(style).sample
        model.clips = clips
    }

    await shot("01-loading") { $0.phase = .booting; $0.engineStage = "Getting your voices ready" }
    await shot("02-loading-error") { $0.phase = .booting; $0.engineError = "The voice engine couldn’t be reached. Try opening it again." }
    await shot("03-welcome", dark: false) { $0.phase = .welcome }
    await shot("04-welcome-dark") { $0.phase = .welcome; $0.mic.level = 0.55; $0.mic.scope.fillVowel(f0: 120) }
    await shot("05-record-natural", dark: false) { model in
        model.phase = .enrolling
        let newVoice = Voice(id: "new-voice", name: "My voice", created: "", pitchHz: 0, takes: [:], ready: false)
        model.enrollment = EnrollmentSession(model: model, voice: newVoice, steps: EnrollStep.all, single: false)
    }
    await shot("06-recording") { model in
        model.phase = .enrolling
        let session = EnrollmentSession(model: model, voice: voice, steps: EnrollStep.all, single: false)
        session.index = 2; session.phase = .recording; session.heard = 3.4
        session.done = ["natural", "happy"]
        model.mic.level = 0.72
        model.mic.scope.fillVowel(f0: 165)
        model.enrollment = session
    }
    await shot("07-recording-warning") { model in
        model.phase = .enrolling
        let session = EnrollmentSession(model: model, voice: voice, steps: EnrollStep.all, single: false)
        session.index = 4; session.phase = .accepted(["There’s background noise. A quieter room will give you a clearer recording."])
        session.done = ["natural", "happy", "angry", "sad", "whisper"]
        model.enrollment = session
    }
    await shot("08-recording-error", dark: false) { model in
        model.phase = .enrolling
        let session = EnrollmentSession(model: model, voice: voice, steps: [EnrollStep.all[0]], single: true)
        session.phase = .rejected("We couldn’t hear enough speech. Check your microphone and try again.")
        model.enrollment = session
    }
    await shot("09-setup-finished", dark: false) { model in
        model.phase = .enrolling
        let session = EnrollmentSession(model: model, voice: voice, steps: EnrollStep.all, single: false)
        session.phase = .finished
        model.enrollment = session
    }
    await shot("10-studio-light", dark: false) { studio($0) }
    await shot("11-studio-dark") { studio($0) }
    await shot("12-studio-angry") { studio($0, style: "angry"); $0.player.level = 0.7; $0.player.scope.fillVowel(f0: 210) }
    await shot("13-studio-sing") { studio($0, style: "sing"); $0.generating = true; $0.status = "Tuning line 2 of 4…" }
    await shot("14-studio-rap", dark: false) { studio($0, style: "rap") }
    await shot("15-studio-empty", dark: false) { studio($0); $0.clips = []; $0.script = "" }
    await shot("16-studio-compact", dark: false, size: CGSize(width: 1020, height: 720)) { studio($0, style: "sad") }
    let recordingModel = AppModel()
    recordingModel.voices = [voice]; recordingModel.selectedVoiceID = voice.id
    await save("17-voice-recordings", VoiceRecordingsView(voice: voice).environment(recordingModel),
               size: CGSize(width: 540, height: 590), dark: false)

    // App icon: the orb with a voice knot inside, on the felt.
    let iconScope = ScopeBuffer()
    iconScope.fillVowel()
    let square = RoundedRectangle(cornerRadius: 185, style: .continuous)
    let icon = ZStack {
        square.fill(LinearGradient(colors: [Color(hex: 0x2E2A26), Color(hex: 0x141311)], startPoint: .top, endPoint: .bottom))
        VoiceOrb(level: 0.5, colors: Theme.siri, scope: iconScope, instant: true).frame(width: 800, height: 800)
    }
    .frame(width: 824, height: 824).clipShape(square)
    .overlay(square.strokeBorder(.white.opacity(0.12), lineWidth: 3))
    .frame(width: 1024, height: 1024)
    let renderer = ImageRenderer(content: icon)
    if let image = renderer.cgImage,
       let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
        try? png.write(to: dir.appendingPathComponent("icon.png"))
    }
}

// MARK: - Self test

let selfTestReference: String? = {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count else { return nil }
    return args[i + 1]
}()

/// `VoiceCloner --selftest <voice.wav>`: exercises the real client against the running engine
/// (upload a take, stream several styles, cancel mid-stream, clean up). Prints results.
@MainActor
func runSelfTest(reference: URL) async -> Bool {
    func log(_ s: String) { print("[selftest] " + s); fflush(stdout) }
    let client = EngineClient()
    var made: [String] = []
    var voiceID: String?
    defer {
        for path in made {
            let url = URL(fileURLWithPath: path)
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("json"))
        }
    }
    do {
        let health = try await client.health()
        log("health ready=\(health.ready) stage=\(health.stage) melodies=\(health.melodies?.count ?? 0)")
        guard health.ready else { return false }
        let voice = try await client.createVoice(name: "Swift selftest")
        voiceID = voice.id
        let file = try AVAudioFile(forReading: reference)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return false }
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let wav = WAV.encode(samples, sampleRate: Int(file.processingFormat.sampleRate))
        let take = try await client.uploadTake(voiceID: voice.id, kind: "natural", wav: wav)
        log("uploaded natural take: \(take.seconds)s, warnings=\(take.warnings), voice ready=\(take.voice.ready)")
        do {
            _ = try await client.uploadTake(voiceID: voice.id, kind: "sad", wav: WAV.encode([Float](repeating: 0, count: 48_000), sampleRate: 48_000))
            log("silent take was accepted (unexpected)")
        } catch {
            log("silent take rejected as expected: \(error.localizedDescription)")
        }

        let player = StreamPlayer()
        player.muted = true
        let cases: [(String, String)] = [
            ("natural", "Testing the Swift client. One, two, three."),
            ("angry", "Stop touching my stuff right now!"),
            ("whisper", "This is a secret."),
            ("sing", "Under city lights we're dancing slow"),
            ("rap", "Woke up early had a vision made a plan"),
        ]
        for (style, text) in cases {
            let started = Date()
            var chunks = 0, count = 0
            var first: Double?
            var summary = "no done frame"
            player.beginStream()
            let request = SpeakRequest(voiceId: voice.id, text: text, style: style, intensity: 0.8, profile: "realtime",
                                       seed: 7, melody: "pop", bpm: nil, harmony: true, backing: true)
            for try await event in client.speak(request) {
                switch event {
                case .chunk(let s):
                    chunks += 1; count += s.count
                    first = first ?? Date().timeIntervalSince(started)
                    player.enqueue(s)
                case .done(let path, _, let status):
                    summary = status
                    made.append(path)
                case .failed(let message):
                    summary = "ERROR " + message
                case .status:
                    break
                }
            }
            player.endStream()
            log(String(format: "%-8@ chunks=%d audio=%.1fs first=%.2fs → %@", style, chunks, Double(count) / 22_050,
                       first ?? -1, summary))
        }

        // Cancel mid-stream, then make sure the engine still answers.
        let long = SpeakRequest(voiceId: voice.id, text: String(repeating: "This sentence keeps going so we can cancel it. ", count: 8),
                                style: "natural", intensity: 0.8, profile: "realtime", seed: 1, melody: "pop", bpm: nil,
                                harmony: true, backing: true)
        let task = Task { () -> Int in
            var n = 0
            for try await event in client.speak(long) { if case .chunk = event { n += 1; if n == 1 { break } } }
            return n
        }
        let gotChunks = (try? await task.value) ?? -1
        let after = Date()
        var recovered = false
        for try await event in client.speak(SpeakRequest(voiceId: voice.id, text: "Still here.", style: "natural", intensity: 0.8,
                                                         profile: "realtime", seed: 2, melody: "pop", bpm: nil, harmony: true, backing: true)) {
            if case .done(let path, _, _) = event { recovered = true; made.append(path) }
        }
        log(String(format: "cancel after %d chunk(s); next request finished=%@ in %.1fs", gotChunks, recovered ? "yes" : "no",
                   Date().timeIntervalSince(after)))

        try await client.deleteVoice(id: voice.id)
        voiceID = nil
        log("deleted test voice")
        let mic = MicRecorder()
        log("input devices: " + mic.devices.map { "\($0.name)\($0.builtIn ? " [built-in]" : "")\($0.bluetooth ? " [bluetooth]" : "")" }.joined(separator: ", "))
        log("default pick: \(mic.deviceName)")
        return true
    } catch {
        log("FAILED: \(error.localizedDescription)")
        if let id = voiceID { try? await client.deleteVoice(id: id) }
        return false
    }
}

// MARK: - Mic test

let micTestRequested = CommandLine.arguments.contains("--mictest")

/// `VoiceCloner --mictest`: records 2 s from every non-Bluetooth input and prints what arrived.
@MainActor
func runMicTest() async -> Bool {
    func log(_ s: String) { print("[mictest] " + s); fflush(stdout) }
    let mic = MicRecorder()
    let saved = mic.selectedUID
    defer { mic.selectedUID = saved }
    log("permission: \(["notDetermined", "restricted", "denied", "authorized"][MicRecorder.permission.rawValue])")
    log("devices: " + mic.devices.map(\.name).joined(separator: ", ") + " | default pick: \(mic.deviceName)")
    guard MicRecorder.permission == .authorized else { return false }
    var ok = true
    for device in mic.devices where !device.bluetooth {
        mic.selectedUID = device.uid
        do {
            try mic.start()
            try? await Task.sleep(for: .seconds(2))
            let samples = mic.stop()
            let peak = samples.map(abs).max() ?? 0
            let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count)))
            log(String(format: "%@: %d samples @ %.0f Hz (%.2fs), rms %.1f dBFS, peak %.1f dBFS", device.name,
                       samples.count, mic.sampleRate, Double(samples.count) / max(1, mic.sampleRate),
                       20 * log10(max(rms, 1e-9)), 20 * log10(max(peak, 1e-9))))
            if samples.isEmpty { ok = false }
        } catch {
            log("\(device.name): FAILED \(error.localizedDescription)")
            ok = false
        }
    }
    return ok
}

extension ScopeBuffer {
    /// A sung "ah": harmonics of `f0` shaped by three vowel formants. For snapshots and the icon.
    func fillVowel(f0: Double = 140, rate: Double = 48_000) {
        let n = 4800
        var s = [Float](repeating: 0, count: n)
        let formants: [(Double, Double)] = [(730, 90), (1090, 110), (2440, 160)]
        for h in 1...24 {
            let f = f0 * Double(h)
            var amp = 0.0
            for (fc, bw) in formants { amp += 1 / (1 + pow((f - fc) / bw, 2)) }
            amp = amp / Double(h).squareRoot() * 0.3 + 0.02 / Double(h)
            let phase = Double(h) * 0.9
            for i in 0..<n { s[i] += Float(amp * sin(2 * .pi * f * Double(i) / rate + phase)) }
        }
        s.withUnsafeBufferPointer { write($0.baseAddress!, count: n, rate: rate) }
    }
}
