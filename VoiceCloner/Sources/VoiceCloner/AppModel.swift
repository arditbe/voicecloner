import AppKit
import SwiftUI

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case booting, welcome, enrolling, studio }

    var phase: Phase = .booting
    var engineStage = "Starting the voice engine"
    var engineError: String?
    var voices: [Voice] = []
    var selectedVoiceID: String?
    var melodies: [MelodyInfo] = [
        .init(id: "pop", label: "Pop", bpm: 100), .init(id: "ballad", label: "Ballad", bpm: 72),
        .init(id: "lullaby", label: "Lullaby", bpm: 84), .init(id: "soul", label: "Soul", bpm: 80),
        .init(id: "anthem", label: "Anthem", bpm: 116),
    ]
    var clips: [Clip] = []
    var enrollment: EnrollmentSession?

    // Studio
    var script = ""
    var styleID = "natural"
    var intensity = 0.8
    var profile = "quality"
    var reduceNoise = true
    var melody = "pop"
    var singTempo: Double = 0        // 0 = the melody's own tempo
    var rapTempo: Double = 90
    var harmony = true
    var backing = true
    var generating = false
    var status = ""
    var lastError: String?
    var lastClipPath: String?

    let client = EngineClient()
    let mic = MicRecorder()
    let player = StreamPlayer()
    @ObservationIgnored private var speakTask: Task<Void, Never>?

    var selectedVoice: Voice? { voices.first { $0.id == selectedVoiceID } }
    var style: VoiceStyle { StyleCatalog.style(styleID) }

    /// The window-edge glow lights up while the mic is open or the voice is talking.
    var glowActive: Bool { mic.running || player.playing || generating }
    var glowColors: [Color] {
        if phase == .enrolling, let e = enrollment { return e.step.colors }
        return style.colors
    }
    var liveLevel: Double { max(mic.level, player.level) }

    // MARK: Engine

    func start() async {
        var launched = false
        while true {
            do {
                let health = try await client.health()
                engineStage = health.stage
                if let error = health.error {
                    engineError = error
                    return
                }
                if health.ready {
                    if let m = health.melodies, !m.isEmpty { melodies = m }
                    break
                }
            } catch {
                if !launched {
                    do {
                        try EngineProcess.shared.launch()
                        launched = true
                        engineStage = "Waking up the voice engine"
                    } catch {
                        engineError = error.localizedDescription
                        return
                    }
                } else if !EngineProcess.shared.isRunning {
                    engineError = "The voice engine stopped while starting. Details are in \(EngineProcess.logURL.path)."
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
        await refreshVoices()
        // A voice with no recordings is left over from an interrupted setup: remove it.
        for voice in voices where voice.takes.isEmpty {
            try? await client.deleteVoice(id: voice.id)
        }
        voices.removeAll { $0.takes.isEmpty }
        loadClips()
        if selectedVoiceID == nil { selectedVoiceID = voices.first(where: \.ready)?.id }
        if script.isEmpty { script = style.sample }
        phase = voices.contains(where: \.ready) ? .studio : .welcome
    }

    func retryEngine() {
        engineError = nil
        engineStage = "Starting the voice engine"
        Task { await start() }
    }

    func refreshVoices() async {
        if let list = try? await client.voices() { voices = list }
    }

    func updateVoice(_ voice: Voice) {
        if let i = voices.firstIndex(where: { $0.id == voice.id }) { voices[i] = voice } else { voices.insert(voice, at: 0) }
    }

    // MARK: Voices

    func beginNewVoice(named name: String) async {
        lastError = nil
        do {
            guard await MicRecorder.requestAccess() else {
                lastError = "Voice Cloner needs the microphone. Allow it in System Settings › Privacy & Security › Microphone."
                return
            }
            let voice = try await client.createVoice(name: name)
            updateVoice(voice)
            enrollment = EnrollmentSession(model: self, voice: voice, steps: EnrollStep.all, single: false)
            phase = .enrolling
            enrollment?.begin()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Record (or redo) just one take for an existing voice.
    func recordTake(_ kind: String, for voice: Voice) async {
        guard await MicRecorder.requestAccess() else {
            lastError = "Voice Cloner needs the microphone. Allow it in System Settings › Privacy & Security › Microphone."
            return
        }
        stopSpeaking()
        let steps = EnrollStep.all.filter { $0.kind == kind }
        guard !steps.isEmpty else { return }
        enrollment = EnrollmentSession(model: self, voice: voice, steps: steps, single: true)
        phase = .enrolling
        enrollment?.begin()
    }

    func finishEnrollment(voiceID: String, greet: Bool) {
        enrollment?.cancel()
        enrollment = nil
        selectedVoiceID = voiceID
        phase = .studio
        if greet {
            styleID = "natural"
            script = "Hey, it's me. Well, the digital version of me. Pretty wild, right?"
            speak()
        }
    }

    func cancelEnrollment() {
        guard let session = enrollment else { return }
        session.cancel()
        let id = session.voiceID
        enrollment = nil
        Task {
            // A brand-new voice with no takes is useless: drop it.
            if !session.single, voices.first(where: { $0.id == id })?.takes.isEmpty ?? true {
                try? await client.deleteVoice(id: id)
                voices.removeAll { $0.id == id }
            }
            phase = voices.contains(where: \.ready) ? .studio : .welcome
            if selectedVoiceID == nil || selectedVoice == nil { selectedVoiceID = voices.first?.id }
        }
    }

    func delete(_ voice: Voice) {
        Task {
            do {
                try await client.deleteVoice(id: voice.id)
                voices.removeAll { $0.id == voice.id }
                if selectedVoiceID == voice.id { selectedVoiceID = voices.first?.id }
                if voices.isEmpty { phase = .welcome }
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func rename(_ voice: Voice, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != voice.name else { return }
        Task {
            if let updated = try? await client.renameVoice(id: voice.id, name: trimmed) { updateVoice(updated) }
        }
    }

    func playTake(_ kind: String, of voice: Voice) {
        Task {
            if let data = try? await client.downloadTake(voiceID: voice.id, kind: kind) { player.play(wavData: data) }
        }
    }

    // MARK: Speaking

    func pick(style id: String) {
        let old = style
        styleID = id
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        // Swap in a fitting example if the box still holds the previous example (or nothing).
        if trimmed.isEmpty || StyleCatalog.all.contains(where: { $0.sample == trimmed }) || trimmed == old.sample {
            script = style.sample
        }
    }

    func speak() {
        guard let voice = selectedVoice else { lastError = "Pick or create a voice first."; return }
        let text = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { lastError = "Type something to say."; return }
        speakTask?.cancel()
        lastError = nil
        generating = true
        status = "Preparing audio…"
        player.beginStream()
        let bpm: Int? = style.id == "rap" ? Int(rapTempo) : (style.id == "sing" && singTempo > 0 ? Int(singTempo) : nil)
        let request = SpeakRequest(voiceId: voice.id, text: text, style: style.id, intensity: intensity,
                                   profile: style.kind == .performance && profile == "realtime" && (style.id == "sing" || style.id == "rap") ? "fast" : profile,
                                   seed: nil, melody: melody, bpm: bpm, harmony: harmony, backing: backing,
                                   reduceNoise: reduceNoise)
        speakTask = Task {
            do {
                for try await event in client.speak(request) {
                    switch event {
                    case .status(let message):
                        status = message == "Speaking" ? "Generating speech…" : message + "…"
                    case .chunk(let samples):
                        player.enqueue(samples)
                        status = "Playing"
                    case .done(let path, _, let summary):
                        status = summary
                        lastClipPath = path
                        loadClips()
                    case .failed(let message):
                        lastError = message
                    }
                }
            } catch {
                if !Task.isCancelled && (error as? URLError)?.code != .cancelled {
                    lastError = error.localizedDescription
                }
            }
            player.endStream()
            generating = false
        }
    }

    func stopSpeaking() {
        speakTask?.cancel()
        speakTask = nil
        player.stop()
        if generating { status = "Stopped" }
        generating = false
    }

    // MARK: Clips

    var clipsFolder: URL? { EngineProcess.engineDirectory?.appendingPathComponent("outputs/cloner") }

    func loadClips() {
        guard let folder = clipsFolder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let iso = ISO8601DateFormatter()
        var found: [Clip] = []
        for json in files where json.pathExtension == "json" {
            let wav = json.deletingPathExtension().appendingPathExtension("wav")
            guard FileManager.default.fileExists(atPath: wav.path),
                  let data = try? Data(contentsOf: json),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let date = (meta["created"] as? String).flatMap { iso.date(from: $0) }
                ?? (try? json.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            found.append(Clip(url: wav, text: meta["text"] as? String ?? "", style: meta["style"] as? String ?? "natural",
                              voiceName: meta["voice_name"] as? String ?? "", seconds: meta["seconds"] as? Double ?? 0,
                              created: date))
        }
        clips = Array(found.sorted { $0.created > $1.created }.prefix(60))
    }

    func togglePlay(_ clip: Clip) {
        if player.currentURL == clip.url { player.stop() } else { stopSpeaking(); player.play(url: clip.url) }
    }

    func reveal(_ clip: Clip) { NSWorkspace.shared.activateFileViewerSelecting([clip.url]) }

    func trash(_ clip: Clip) {
        if player.currentURL == clip.url { player.stop() }
        try? FileManager.default.trashItem(at: clip.url, resultingItemURL: nil)
        try? FileManager.default.trashItem(at: clip.url.deletingPathExtension().appendingPathExtension("json"), resultingItemURL: nil)
        loadClips()
    }

    func openClipsFolder() {
        guard let folder = clipsFolder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    func shutdown() {
        enrollment?.cancel()
        stopSpeaking()
        EngineProcess.shared.stop()
    }
}

// MARK: - Enrollment

/// Hands-free recording, like setting up "Hey Siri": the mic opens, it waits for you to start,
/// notices when you finish, checks the take, and moves on.
@MainActor @Observable
final class EnrollmentSession {
    enum Phase: Equatable {
        case listening            // mic open, waiting for speech
        case recording            // hearing speech
        case checking             // uploading + server checks
        case accepted([String])   // ok (with any warnings)
        case rejected(String)
        case finished
    }

    let voiceID: String
    let voiceName: String
    let steps: [EnrollStep]
    let single: Bool
    var index = 0
    var phase: Phase = .listening
    var done: Set<String> = []
    var heard: Double = 0             // seconds of speech so far

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var advanceTask: Task<Void, Never>?

    init(model: AppModel, voice: Voice, steps: [EnrollStep], single: Bool) {
        self.model = model
        self.voiceID = voice.id
        self.voiceName = voice.name
        self.steps = steps
        self.single = single
        self.done = Set(voice.takes.keys)
    }

    var step: EnrollStep { steps[min(index, steps.count - 1)] }
    var isLast: Bool { index >= steps.count - 1 }
    var canSkip: Bool { step.kind != "natural" || done.contains("natural") }

    func begin() { listen() }

    func listen() {
        guard let model else { return }
        watcher?.cancel()
        advanceTask?.cancel()
        model.mic.stop()
        heard = 0
        do {
            try model.mic.start()
        } catch {
            phase = .rejected(error.localizedDescription)
            return
        }
        phase = .listening
        watcher = Task { [weak self] in await self?.watch() }
    }

    private func watch() async {
        guard let model else { return }
        let opened = Date()
        var calibration: [Double] = []
        var floor = -60.0
        var speechStart: Date?
        var lastLoud = Date()
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, model.mic.running else { return }
            let db = model.mic.decibels
            let now = Date()
            if model.mic.lastAudio == nil && now.timeIntervalSince(model.mic.startedAt) > 4 {
                model.mic.stop()
                phase = .rejected("\(model.mic.deviceName) isn't sending any sound. Pick another microphone below, or check System Settings › Privacy & Security › Microphone.")
                return
            }
            if now.timeIntervalSince(opened) < 0.35 {
                calibration.append(db)
                floor = min(calibration.sorted()[calibration.count / 2], -48)
                continue
            }
            let threshold = step.quiet ? max(floor + 7, -58) : max(floor + 12, -48)
            if db > threshold {
                lastLoud = now
                if speechStart == nil {
                    speechStart = now
                    phase = .recording
                }
            }
            if let start = speechStart {
                heard = now.timeIntervalSince(start)
                let silence = now.timeIntervalSince(lastLoud)
                if (heard > 2.5 && silence > 1.6) || heard > 22 {
                    await finishTake()
                    return
                }
            } else if now.timeIntervalSince(opened) > 30 {
                model.mic.stop()
                phase = .rejected("I didn't hear anything. Check the microphone in System Settings › Sound, then try again.")
                return
            }
        }
    }

    /// "Done" button while recording.
    func stopNow() {
        guard phase == .recording || phase == .listening else { return }
        watcher?.cancel()
        Task { await finishTake() }
    }

    private func finishTake() async {
        guard let model else { return }
        let samples = model.mic.stop()
        let rate = Int(model.mic.sampleRate)
        guard samples.count > rate / 2 else {
            phase = .rejected("That was too short. Read the whole line out loud.")
            return
        }
        phase = .checking
        let kind = step.kind
        do {
            let result = try await model.client.uploadTake(voiceID: voiceID, kind: kind, wav: WAV.encode(samples, sampleRate: rate))
            model.updateVoice(result.voice)
            done.insert(kind)
            phase = .accepted(result.warnings)
            if result.warnings.isEmpty {
                advanceTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(1400))
                    guard let self, !Task.isCancelled, self.phase == .accepted([]), self.step.kind == kind else { return }
                    self.next()
                }
            }
        } catch {
            phase = .rejected(error.localizedDescription)
        }
    }

    func next() {
        advanceTask?.cancel()
        if isLast {
            model?.mic.stop()
            if single { model?.finishEnrollment(voiceID: voiceID, greet: false) } else { phase = .finished }
            return
        }
        index += 1
        listen()
    }

    func skip() {
        watcher?.cancel()
        model?.mic.stop()
        next()
    }

    func cancel() {
        watcher?.cancel()
        advanceTask?.cancel()
        model?.mic.stop()
    }
}
