import Foundation

/// Hands-free recording, like setting up "Hey Siri": the mic opens, it waits for you to start,
/// notices when you finish, checks the take, and moves on. Same rules as the app's EnrollmentSession.
@MainActor
final class Enroll {
    enum Phase: Equatable {
        case listening
        case recording
        case checking
        case accepted([String])
        case rejected(String)
        case finished
    }

    let voiceID: String
    let voiceName: String
    let steps: [EnrollStep]
    let single: Bool
    var index = 0
    var phase: Phase = .listening { didSet { since = Date() } }
    private(set) var since = Date()
    var done: Set<String>
    var heard = 0.0

    private weak var app: AlterApp?
    private var watcher: Task<Void, Never>?
    private var advanceTask: Task<Void, Never>?

    init(app: AlterApp, voice: Voice, steps: [EnrollStep], single: Bool) {
        self.app = app
        voiceID = voice.id
        voiceName = voice.name
        self.steps = steps
        self.single = single
        done = Set(voice.takes.keys)
    }

    var step: EnrollStep { steps[min(index, steps.count - 1)] }
    var isLast: Bool { index >= steps.count - 1 }
    var canSkip: Bool { step.kind != "natural" || done.contains("natural") }

    func begin() { listen() }

    func listen() {
        guard let app else { return }
        watcher?.cancel()
        advanceTask?.cancel()
        app.mic.stop()
        heard = 0
        do {
            try app.mic.start()
        } catch {
            phase = .rejected(error.localizedDescription.replacingOccurrences(of: " below", with: " with tab"))
            return
        }
        phase = .listening
        watcher = Task { [weak self] in await self?.watch() }
    }

    private func watch() async {
        guard let app else { return }
        let mic = app.mic
        let opened = Date()
        var calibration: [Double] = []
        var floor = -60.0
        var speechStart: Date?
        var lastLoud = Date()
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, mic.running else { return }
            let db = mic.decibels
            let now = Date()
            if mic.lastAudio == nil && now.timeIntervalSince(mic.startedAt) > 4 {
                mic.stop()
                phase = .rejected("\(mic.deviceName) isn't sending any sound. Press tab to try another microphone, or allow your terminal in System Settings › Privacy & Security › Microphone.")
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
                mic.stop()
                phase = .rejected("I didn't hear anything. Check the microphone in System Settings › Sound, then press r to try again.")
                return
            }
        }
    }

    /// Enter while recording: done talking.
    func stopNow() {
        guard phase == .recording || phase == .listening else { return }
        watcher?.cancel()
        Task { await finishTake() }
    }

    private func finishTake() async {
        guard let app else { return }
        let samples = app.mic.stop()
        let rate = Int(app.mic.sampleRate)
        guard samples.count > rate / 2 else {
            phase = .rejected("That was too short. Read the whole line out loud.")
            return
        }
        phase = .checking
        let kind = step.kind
        do {
            let result = try await app.client.uploadTake(voiceID: voiceID, kind: kind,
                                                         wav: WAV.encode(samples, sampleRate: rate))
            app.updateVoice(result.voice)
            done.insert(kind)
            phase = .accepted(result.warnings)
            app.celebrate()
            if result.warnings.isEmpty {
                advanceTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(1500))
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
            app?.mic.stop()
            if single {
                app?.finishEnrollment(voiceID: voiceID, greet: false)
            } else {
                phase = .finished
                app?.enrollmentCompleted()
            }
            return
        }
        index += 1
        listen()
    }

    func skip() {
        watcher?.cancel()
        app?.mic.stop()
        next()
    }

    func cancel() {
        watcher?.cancel()
        advanceTask?.cancel()
        app?.mic.stop()
    }
}
