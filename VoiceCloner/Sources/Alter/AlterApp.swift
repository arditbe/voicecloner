@preconcurrency import AVFoundation
import AppKit
import Foundation

// MARK: - Console pieces

struct LogLine {
    enum Kind { case you, alter, sys, ok, warn, err, brand }
    let time: String
    let kind: Kind
    let text: String

    var tag: String {
        switch kind {
        case .you: "you"
        case .alter: "alter"
        case .sys: "sys"
        case .ok: "ok"
        case .warn: "warn"
        case .err: "err"
        case .brand: "»"
        }
    }

    var tagColor: RGB {
        switch kind {
        case .you: Pal.text
        case .alter: Pal.cyan
        case .sys: Pal.dim
        case .ok: Pal.hi
        case .warn: Pal.amber
        case .err: Pal.red
        case .brand: Pal.hi
        }
    }

    var textColor: RGB {
        switch kind {
        case .you: Pal.text
        case .alter: Pal.cyan
        case .sys: Pal.mid
        case .ok: Pal.hi
        case .warn: Pal.amber
        case .err: Pal.red
        case .brand: Pal.text
        }
    }
}

/// A one-line editor: cursor movement, word delete, insert anywhere.
struct LineInput {
    var chars: [Character] = []
    var cursor = 0
    var text: String { String(chars) }
    var isEmpty: Bool { chars.isEmpty }

    mutating func insert(_ s: String) {
        let new = Array(s)
        chars.insert(contentsOf: new, at: cursor)
        cursor += new.count
    }
    mutating func backspace() { if cursor > 0 { chars.remove(at: cursor - 1); cursor -= 1 } }
    mutating func delete() { if cursor < chars.count { chars.remove(at: cursor) } }
    mutating func left() { cursor = max(0, cursor - 1) }
    mutating func right() { cursor = min(chars.count, cursor + 1) }
    mutating func home() { cursor = 0 }
    mutating func end() { cursor = chars.count }
    mutating func killToStart() { chars.removeFirst(cursor); cursor = 0 }
    mutating func killToEnd() { chars.removeLast(chars.count - cursor) }
    mutating func deleteWord() {
        while cursor > 0 && chars[cursor - 1] == " " { backspace() }
        while cursor > 0 && chars[cursor - 1] != " " { backspace() }
    }
    mutating func set(_ s: String) { chars = Array(s); cursor = chars.count }
    mutating func clear() { set("") }
}

/// A question asked on the prompt line ("name for this voice?").
struct Ask {
    let prompt: String
    let placeholder: String
    let answer: (String) -> Void
    let cancel: () -> Void
}

struct Completion {
    let replace: String
    let label: String
    let detail: String
    let runs: Bool
}

struct Command {
    let name: String
    let args: String
    let help: String
}

struct ClipInfo {
    let url: URL
    let text: String
    let style: String
    let seconds: Double
}

struct Rect { var x: Int; var y: Int; var w: Int; var h: Int }

// MARK: - The app

/// ALTER for the terminal: a voice console. Type a line and press enter to hear it in your voice;
/// everything else is a /command, with a menu, tab completion and history.
@MainActor
final class AlterApp {
    static var current: AlterApp?

    enum Mode: Equatable { case boot, console, recording, selecting, quitting }

    let term = Terminal.shared
    let canvas = Canvas()
    let renderer = Renderer()
    private var parser = KeyParser()
    let client = EngineClient()
    let mic = MicRecorder()
    let player = StreamPlayer()

    var mode: Mode = .boot
    let started = Date()
    private(set) var now = 0.0

    // Engine
    var engineError: String?
    var engineReady = false
    var melodies: [MelodyInfo] = [
        .init(id: "pop", label: "Pop", bpm: 100), .init(id: "ballad", label: "Ballad", bpm: 72),
        .init(id: "lullaby", label: "Lullaby", bpm: 84), .init(id: "soul", label: "Soul", bpm: 80),
        .init(id: "anthem", label: "Anthem", bpm: 116),
    ]
    struct BootLine { let label: String; var value: String; var ok: Bool?; let at: Double }
    var bootLines: [BootLine] = []
    private var bootTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?

    // Voices and clips
    var voices: [Voice] = []
    var selectedVoiceID: String?
    var selectedVoice: Voice? { voices.first { $0.id == selectedVoiceID } }
    var clips: [ClipInfo] = []
    var lastClip: URL?

    // Settings
    var styleIndex = 0
    var profileIndex = 0
    var melodyIndex = 0
    var rapBPM = 90
    var singBPM: Int?
    var style: VoiceStyle { StyleCatalog.all[styleIndex] }

    // Speaking
    var generating = false
    var synthStatus = ""
    var synthStarted = 0.0
    private var speakTask: Task<Void, Never>?

    // Console
    var log: [LogLine] = []
    var scroll = 0
    var input = LineInput()
    var history: [String] = []
    var historyIndex: Int?
    var menuIndex = 0
    var menuHidden = false
    var ask: Ask?

    // Sessions
    var enroll: Enroll?
    var importer: ImportSession?
    var importerName = ""
    private var lastEnrollState = ""

    // Visuals
    var level = 0.0
    var demoScope: (samples: [Float], label: String, color: RGB)?      // snapshots only
    var flashUntil = 0.0
    var scopeGain: Float = 0.05
    private var rain = Rain()
    private var rainSize = (w: 1, h: 1)
    private var bootRain = Rain()
    private var signals: [DispatchSourceSignal] = []

    static let profiles: [(id: String, label: String)] = [("quality", "best"), ("fast", "fast"), ("realtime", "realtime")]
    static let greeting = "Hey, it's me. Well, the digital version of me. Pretty wild, right?"
    static let mediaExtensions: Set<String> = ["wav", "mp3", "m4a", "aac", "flac", "ogg", "oga", "opus", "aif", "aiff", "caf",
                                               "wma", "mp4", "m4v", "mov", "mkv", "webm", "avi", "amr", "3gp"]

    static let commands: [Command] = [
        Command(name: "help", args: "", help: "list every command"),
        Command(name: "new", args: "[name]", help: "clone your voice with the mic: read 6 short lines"),
        Command(name: "clone", args: "<file>", help: "clone a voice from an audio or video file"),
        Command(name: "add", args: "<mood> <file>", help: "teach this voice a mood from a file"),
        Command(name: "redo", args: "<mood>", help: "re-record one take with the mic"),
        Command(name: "voices", args: "", help: "list your voices"),
        Command(name: "use", args: "<number|name>", help: "switch voice"),
        Command(name: "rename", args: "<name>", help: "rename this voice"),
        Command(name: "delete", args: "", help: "delete this voice"),
        Command(name: "mood", args: "<mood>", help: "set how lines are said (tab cycles)"),
        Command(name: "clips", args: "", help: "list recent clips"),
        Command(name: "play", args: "[number]", help: "replay the last clip, or clip number"),
        Command(name: "finder", args: "[number]", help: "show a clip in Finder"),
        Command(name: "quality", args: "best|fast|realtime", help: "trade quality for speed"),
        Command(name: "melody", args: "<name>", help: "melody for /sing"),
        Command(name: "tempo", args: "<bpm>", help: "tempo for /sing and /rap"),
        Command(name: "mic", args: "[number]", help: "list or pick a microphone"),
        Command(name: "clear", args: "", help: "clear the log"),
        Command(name: "quit", args: "", help: "exit"),
    ] + StyleCatalog.all.map { s -> Command in
        let help: String
        switch s.id {
        case "natural": help = "say it as yourself"
        case "sing": help = "sing it: split lyric lines with /"
        case "rap": help = "rap it over a beat: split bars with /"
        case "whisper": help = "whisper it"
        case "robot": help = "say it like a robot"
        default: help = "say it \(s.label.lowercased())"
        }
        return Command(name: s.id, args: "[text]", help: help)
    }

    // MARK: Lifecycle

    func start() {
        if ProcessInfo.processInfo.environment["ALTER_MUTE"] != nil { player.muted = true }
        term.enter()
        atexit { Terminal.shared.restore() }
        for sig in [SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { AlterApp.current?.quit() } }
            source.resume()
            signals.append(source)
        }
        Thread {
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(STDIN_FILENO, &buffer, buffer.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                let bytes = Array(buffer[0..<n])
                DispatchQueue.main.async { MainActor.assumeIsolated { AlterApp.current?.input(bytes) } }
            }
        }.start()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { AlterApp.current?.frame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        frame()
        bootTask = Task { await boot() }
    }

    func frame() {
        let size = term.size()
        var full = false
        if size.w != canvas.w || size.h != canvas.h {
            canvas.resize(size.w, size.h)
            full = true
        }
        compose(time: Date().timeIntervalSince(started))
        term.write(renderer.present(canvas, full: full))
    }

    func compose(time: Double) {
        let dt = max(0, min(0.1, time - now))
        now = time
        update(dt)
        draw()
    }

    func quit() {
        guard mode != .quitting else { return }
        mode = .quitting
        enroll?.cancel()
        speakTask?.cancel()
        bootTask?.cancel()
        healthTask?.cancel()
        player.stop()
        mic.stop()
        frame()
        let launched = EngineProcess.shared.launched
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if launched { EngineProcess.shared.stop() }
            Terminal.shared.restore()
            print(AlterApp.goodbye())
            exit(0)
        }
    }

    nonisolated static func goodbye() -> String {
        "\n  \u{1B}[1;38;2;61;255;127mALTER\u{1B}[0m\u{1B}[38;2;31;145;76m  session closed · made by \u{1B}[1;38;2;212;255;221mArdit\u{1B}[0m\u{1B}[38;2;31;145;76m · open source project\u{1B}[0m\n"
    }

    // MARK: Engine

    func bootLine(_ label: String, _ value: String, ok: Bool?) {
        if let i = bootLines.firstIndex(where: { $0.label == label }) {
            bootLines[i].value = value
            bootLines[i].ok = ok
        } else {
            bootLines.append(BootLine(label: label, value: value, ok: ok, at: now))
        }
    }

    func boot() async {
        bootLine("alter", "voice terminal 2.0 · runs 100% on this Mac", ok: true)
        bootLine("engine", "connecting to 127.0.0.1:7863", ok: nil)
        var launched = false
        while !Task.isCancelled {
            do {
                let health = try await client.health()
                if let error = health.error {
                    engineError = error
                    bootLine("engine", error, ok: false)
                    return
                }
                if health.ready {
                    if let m = health.melodies, !m.isEmpty { melodies = m }
                    break
                }
                bootLine("engine", health.stage.lowercased() + "…", ok: nil)
            } catch {
                if !launched && !EngineProcess.shared.isRunning {
                    do {
                        try EngineProcess.shared.launch()
                        launched = true
                        bootLine("engine", "starting the local engine…", ok: nil)
                    } catch {
                        engineError = error.localizedDescription
                        bootLine("engine", error.localizedDescription, ok: false)
                        return
                    }
                } else if !EngineProcess.shared.isRunning {
                    engineError = "The engine stopped while starting. Log: \(EngineProcess.logURL.path)"
                    bootLine("engine", "stopped while starting", ok: false)
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !Task.isCancelled else { return }
        engineReady = true
        bootLine("engine", "online · 127.0.0.1:7863", ok: true)
        bootLine("model", "IndexTTS2 · MLX 8-bit", ok: true)
        await refreshVoices()
        bootLine("voices", voices.isEmpty ? "none yet" : "\(voices.count) loaded", ok: true)
        loadClips()
        bootLine("clips", "\(clips.count) saved", ok: true)
        mic.refreshDevices()
        bootLine("mic", mic.deviceName, ok: true)
        let wait = 3.8 - Date().timeIntervalSince(started)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard mode == .boot else { return }
        enterConsole()
    }

    func enterConsole() {
        guard mode == .boot else { return }
        mode = .console
        enterConsoleLines()
        watchHealth()
    }

    func enterConsoleLines() {
        say(.brand, "ALTER voice terminal · made by Ardit · open source project")
        say(.sys, "type anything and press enter to hear it in your voice. type / for commands.")
        if let v = selectedVoice {
            say(.sys, "voice \(v.name) · \(v.takes.count)/6 takes · mood \(style.id) · tab changes the mood")
        } else {
            say(.warn, "no voices yet. /new records yours with the mic, or drag an audio file into this window to clone one.")
        }
    }

    /// If the engine goes away (the app quit and took it along), start it again.
    private func watchHealth() {
        healthTask?.cancel()
        healthTask = Task {
            var misses = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !generating else { continue }
                if (try? await client.health())?.ready == true {
                    if !engineReady { engineReady = true; say(.ok, "engine back online") }
                    misses = 0
                    continue
                }
                misses += 1
                if misses == 2 {
                    engineReady = false
                    say(.warn, "the engine went away. starting it again…")
                    if !EngineProcess.shared.isRunning { try? EngineProcess.shared.launch() }
                }
            }
        }
    }

    func refreshVoices() async {
        if let list = try? await client.voices() { voices = list.filter { !$0.takes.isEmpty } }
        if selectedVoice == nil { selectedVoiceID = voices.first(where: \.ready)?.id ?? voices.first?.id }
    }

    func updateVoice(_ voice: Voice) {
        if let i = voices.firstIndex(where: { $0.id == voice.id }) { voices[i] = voice } else { voices.insert(voice, at: 0) }
    }

    func loadClips() {
        guard let folder = EngineProcess.engineDirectory?.appendingPathComponent("outputs/cloner"),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        var found: [ClipInfo] = []
        for json in files where json.pathExtension == "json" {
            let wav = json.deletingPathExtension().appendingPathExtension("wav")
            guard FileManager.default.fileExists(atPath: wav.path), let data = try? Data(contentsOf: json),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            found.append(ClipInfo(url: wav, text: meta["text"] as? String ?? "", style: meta["style"] as? String ?? "natural",
                                  seconds: meta["seconds"] as? Double ?? 0))
        }
        clips = found.sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }   // names start with a timestamp
    }

    /// Clip numbers count up from the oldest, so a number never changes.
    func clip(number: Int) -> ClipInfo? {
        let i = clips.count - number
        return clips.indices.contains(i) ? clips[i] : nil
    }

    // MARK: Log

    static let clockFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    func say(_ kind: LogLine.Kind, _ text: String) {
        log.append(LogLine(time: Self.clockFormat.string(from: Date()), kind: kind, text: text))
        if log.count > 600 { log.removeFirst(log.count - 600) }
        if scroll > 0 { scroll += 1 }
    }

    func flash(_ text: String) { say(.err, text) }
    func celebrate() { flashUntil = now + 0.5 }

    // MARK: Speaking

    func speak(_ raw: String, style s: VoiceStyle) {
        guard engineReady else { say(.warn, "the engine is still starting. give it a moment."); return }
        guard let voice = selectedVoice else {
            say(.warn, "no voice yet. /new records yours, or drag an audio file in to clone one.")
            return
        }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = s.sample }
        if s.id == "sing" || s.id == "rap" {
            text = text.replacingOccurrences(of: " / ", with: "\n").replacingOccurrences(of: "/", with: "\n")
        }
        stopSpeaking(quiet: true)
        say(.you, "[\(s.id)] " + text.replacingOccurrences(of: "\n", with: " / "))
        generating = true
        synthStarted = now
        synthStatus = "warming up \(voice.name)"
        player.beginStream()
        let profile = Self.profiles[profileIndex].id
        let performs = s.id == "sing" || s.id == "rap"
        let melody = melodies[min(melodyIndex, melodies.count - 1)]
        let request = SpeakRequest(voiceId: voice.id, text: text, style: s.id, intensity: 0.8,
                                   profile: performs && profile == "realtime" ? "fast" : profile,
                                   seed: nil, melody: melody.id,
                                   bpm: s.id == "rap" ? rapBPM : (s.id == "sing" ? singBPM : nil),
                                   harmony: true, backing: true, reduceNoise: true)
        speakTask = Task {
            do {
                for try await event in client.speak(request) {
                    switch event {
                    case .status(let message):
                        synthStatus = message == "Speaking" ? "synthesizing" : message.lowercased()
                    case .chunk(let samples):
                        player.enqueue(samples)
                        synthStatus = "playing"
                    case .done(let path, _, let summary):
                        lastClip = URL(fileURLWithPath: path)
                        loadClips()
                        say(.alter, "\(s.id) · \(summary) · clip #\(clips.count) · /play replays it")
                    case .failed(let message):
                        say(.err, message)
                    }
                }
            } catch {
                if !Task.isCancelled && (error as? URLError)?.code != .cancelled { say(.err, error.localizedDescription) }
            }
            player.endStream()
            generating = false
        }
    }

    func stopSpeaking(quiet: Bool = false) {
        let busy = generating || player.playing
        speakTask?.cancel()
        speakTask = nil
        player.stop()
        generating = false
        if busy && !quiet { say(.sys, "stopped") }
    }

    func setMood(_ index: Int, announce: Bool = true) {
        let count = StyleCatalog.all.count
        styleIndex = (index + count) % count
        if announce { say(.sys, "mood → \(style.id)") }
    }

    // MARK: Recording with the mic

    func newVoice(named name: String) {
        guard engineReady else { say(.warn, "the engine is still starting."); return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            guard await MicRecorder.requestAccess() else {
                say(.err, "ALTER needs the microphone. Allow your terminal app in System Settings › Privacy & Security › Microphone.")
                return
            }
            do {
                let voice = try await client.createVoice(name: trimmed.isEmpty ? "My voice" : String(trimmed.prefix(60)))
                updateVoice(voice)
                startEnrollment(voice, steps: EnrollStep.all, single: false)
            } catch {
                say(.err, error.localizedDescription)
            }
        }
    }

    func rerecord(_ kind: String) {
        guard let voice = selectedVoice else { say(.warn, "no voice selected."); return }
        let steps = EnrollStep.all.filter { $0.kind == kind }
        guard !steps.isEmpty else { say(.err, "no take called \(kind). takes: \(ImportSession.kinds.joined(separator: " "))"); return }
        Task {
            guard await MicRecorder.requestAccess() else {
                say(.err, "ALTER needs the microphone. Allow your terminal app in System Settings › Privacy & Security › Microphone.")
                return
            }
            startEnrollment(voice, steps: steps, single: true)
        }
    }

    private func startEnrollment(_ voice: Voice, steps: [EnrollStep], single: Bool) {
        stopSpeaking(quiet: true)
        enroll?.cancel()
        let session = Enroll(app: self, voice: voice, steps: steps, single: single)
        enroll = session
        lastEnrollState = ""
        mode = .recording
        say(.sys, single
            ? "re-recording the \(steps[0].label.lowercased()) take for \(voice.name). read the line out loud."
            : "recording \(voice.name): read each line out loud. it starts and stops by itself.")
        session.begin()
    }

    func enrollmentCompleted() {
        if let e = enroll { finishEnrollment(voiceID: e.voiceID, greet: true) }
    }

    func finishEnrollment(voiceID: String, greet: Bool) {
        enroll?.cancel()
        enroll = nil
        selectedVoiceID = voiceID
        mode = .console
        if let v = selectedVoice { say(.ok, "voice \(v.name) ready · \(v.takes.count)/6 takes") }
        if greet { setMood(0, announce: false); speak(Self.greeting, style: style) }
    }

    func cancelEnrollment() {
        guard let session = enroll else { return }
        session.cancel()
        enroll = nil
        mode = .console
        say(.sys, "recording cancelled")
        let id = session.voiceID
        Task {
            if !session.single, voices.first(where: { $0.id == id })?.takes.isEmpty ?? true {
                try? await client.deleteVoice(id: id)
                voices.removeAll { $0.id == id }
            }
            if selectedVoice == nil { selectedVoiceID = voices.first?.id }
        }
    }

    /// Log what the hands-free recorder is doing.
    private func trackEnrollment() {
        guard let e = enroll else { return }
        let key = "\(e.index)|\(e.phase)"
        guard key != lastEnrollState else { return }
        lastEnrollState = key
        switch e.phase {
        case .listening where !e.single:
            say(.sys, "take \(e.index + 1)/\(e.steps.count) · \(e.step.label.lowercased()) · listening")
        case .accepted(let warnings):
            say(.ok, "\(e.step.label.lowercased()) take saved")
            for w in warnings { say(.warn, w) }
        case .rejected(let message):
            say(.err, message)
        default:
            break
        }
    }

    func cycleMic() {
        mic.refreshDevices()
        let devices = mic.devices
        guard devices.count > 1 else { say(.sys, "only one microphone: \(mic.deviceName)"); return }
        let i = devices.firstIndex { $0.uid == mic.selectedUID } ?? -1
        mic.selectedUID = devices[(i + 1) % devices.count].uid
        say(.sys, "mic → \(mic.deviceName)")
        if let e = enroll {
            switch e.phase {
            case .listening, .recording, .rejected: e.listen()
            default: break
            }
        }
    }

    // MARK: Input

    func input(_ bytes: [UInt8]) {
        for key in parser.feed(bytes) { handle(key) }
    }

    func handle(_ key: Key) {
        if key == .ctrl("c") || key == .ctrl("q") { quit(); return }
        if ask != nil { promptKey(key); return }
        switch mode {
        case .boot:
            if key.lowered == .char("q") { quit() }
            if key.lowered == .char("r"), engineError != nil { engineError = nil; bootTask = Task { await boot() } }
            if engineReady, key == .enter || key == .char(" ") { enterConsole() }
        case .console:
            promptKey(key)
        case .recording:
            if let e = enroll { recordingKey(e, key.lowered) }
        case .selecting:
            selectingKey(key)
        case .quitting:
            break
        }
    }

    private func recordingKey(_ e: Enroll, _ key: Key) {
        switch (key, e.phase) {
        case (.esc, _): cancelEnrollment()
        case (.tab, _): cycleMic()
        case (.enter, .listening), (.enter, .recording): e.stopNow()
        case (.enter, .accepted): e.next()
        case (.enter, .rejected), (.char("r"), _): e.listen()
        case (.char("s"), _) where e.canSkip && e.phase != .checking: e.skip()
        default: break
        }
    }

    /// Keys for the prompt line (console, and any question being asked).
    private func promptKey(_ key: Key) {
        let menu = completions()
        let menuOpen = !menu.isEmpty && !menuHidden
        switch key {
        case .enter:
            if menuOpen, !input.text.contains(" "), menu.indices.contains(menuIndex), menu[menuIndex].replace != input.text {
                let pick = menu[menuIndex]
                input.set(pick.replace)
                menuIndex = 0
                if pick.runs { submit() }
            } else {
                submit()
            }
        case .tab:
            if menuOpen, menu.indices.contains(menuIndex) {
                input.set(menu[menuIndex].replace)
                menuIndex = 0
            } else if ask == nil && mode == .console {
                setMood(styleIndex + 1, announce: false)
            }
        case .backtab:
            if ask == nil && mode == .console { setMood(styleIndex - 1, announce: false) }
        case .up:
            if menuOpen { menuIndex = max(0, menuIndex - 1) } else { recall(-1) }
        case .down:
            if menuOpen { menuIndex = min(menu.count - 1, menuIndex + 1) } else { recall(1) }
        case .left: input.left()
        case .right:
            if input.cursor == input.chars.count, let ghost = ghostText() { input.insert(ghost) } else { input.right() }
        case .home, .ctrl("a"): input.home()
        case .end, .ctrl("e"): input.end()
        case .backspace: input.backspace(); menuHidden = false; menuIndex = 0
        case .delete: input.delete()
        case .ctrl("u"): input.killToStart()
        case .ctrl("k"): input.killToEnd()
        case .ctrl("w"): input.deleteWord()
        case .ctrl("l"): log.removeAll(); scroll = 0
        case .pageUp: scroll += max(3, canvas.h / 3)
        case .pageDown: scroll = max(0, scroll - max(3, canvas.h / 3))
        case .esc:
            if let a = ask { ask = nil; input.clear(); a.cancel() }
            else if menuOpen { menuHidden = true }
            else if generating || player.playing { stopSpeaking() }
            else { input.clear() }
        case .char(let c):
            input.insert(String(c))
            menuHidden = false
            menuIndex = 0
        case .paste(let text):
            let path = ImportSession.cleanPath(text)
            if ask == nil, mode == .console, input.isEmpty, isMediaFile(path) {
                say(.you, "[drop] " + path)
                startClone(path: path, kind: "natural", into: nil)
            } else {
                input.insert(text.replacingOccurrences(of: "\r\n", with: "\n").split(whereSeparator: \.isNewline).joined(separator: " / "))
            }
        case .newline:
            input.insert(" / ")
        default:
            break
        }
    }

    private func recall(_ step: Int) {
        guard !history.isEmpty else { return }
        let i = (historyIndex ?? history.count) + step
        if i >= history.count { historyIndex = nil; input.clear(); return }
        historyIndex = max(0, i)
        input.set(history[max(0, i)])
    }

    func isMediaFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && Self.mediaExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    private func submit() {
        let line = input.text.trimmingCharacters(in: .whitespaces)
        input.clear()
        historyIndex = nil
        menuIndex = 0
        menuHidden = false
        if let a = ask {
            ask = nil
            a.answer(line.isEmpty ? a.placeholder : line)
            return
        }
        guard !line.isEmpty else { return }
        if history.last != line { history.append(line) }
        scroll = 0
        if line.hasPrefix("/") { run(line); return }
        let path = ImportSession.cleanPath(line)
        if isMediaFile(path) { say(.you, "[file] " + path); startClone(path: path, kind: "natural", into: nil); return }
        speak(line, style: style)
    }

    func askUser(_ prompt: String, placeholder: String = "", cancel: @escaping () -> Void = {}, _ answer: @escaping (String) -> Void) {
        ask = Ask(prompt: prompt, placeholder: placeholder, answer: answer, cancel: cancel)
        input.clear()
    }

    // MARK: Commands

    private func run(_ line: String) {
        let body = line.dropFirst()
        let name = String(body.prefix { $0 != " " }).lowercased()
        let arg = body.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
        switch name {
        case "help", "h", "?": showHelp()
        case "new", "record": newVoice(named: arg)
        case "clone", "import":
            guard !arg.isEmpty else { say(.sys, "usage: /clone <file>. or just drag the file into this window."); return }
            startClone(path: ImportSession.cleanPath(arg), kind: "natural", into: nil)
        case "add":
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, ImportSession.kinds.contains(parts[0].lowercased()) else {
                say(.sys, "usage: /add <\(ImportSession.kinds.joined(separator: "|"))> <file>")
                return
            }
            guard let voice = selectedVoice else { say(.warn, "no voice selected."); return }
            startClone(path: ImportSession.cleanPath(parts[1]), kind: parts[0].lowercased(), into: voice)
        case "redo":
            guard !arg.isEmpty else { say(.sys, "usage: /redo <\(ImportSession.kinds.joined(separator: "|"))>"); return }
            rerecord(arg.lowercased())
        case "voices", "ls": listVoices()
        case "use": useVoice(arg)
        case "rename": renameVoice(arg)
        case "delete", "rm": deleteVoice()
        case "mood":
            if let i = StyleCatalog.all.firstIndex(where: { $0.id == arg.lowercased() }) { setMood(i) }
            else { say(.sys, "moods: " + StyleCatalog.all.map(\.id).joined(separator: " ")) }
        case "clips": listClips()
        case "play": playClip(arg)
        case "finder":
            guard let c = arg.isEmpty ? clips.first : Int(arg.replacingOccurrences(of: "#", with: "")).flatMap(clip(number:)) else {
                say(.warn, "no such clip")
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([c.url])
        case "quality":
            if let i = Self.profiles.firstIndex(where: { $0.label == arg.lowercased() || $0.id == arg.lowercased() }) {
                profileIndex = i
                say(.sys, "quality → \(Self.profiles[i].label)")
            } else {
                say(.sys, "quality is \(Self.profiles[profileIndex].label). options: best fast realtime")
            }
        case "melody":
            if let i = melodies.firstIndex(where: { $0.id == arg.lowercased() || $0.label.lowercased() == arg.lowercased() }) {
                melodyIndex = i
                say(.sys, "melody → \(melodies[i].id)")
            } else {
                say(.sys, "melodies: " + melodies.map(\.id).joined(separator: " "))
            }
        case "tempo":
            guard let bpm = Int(arg), (50...180).contains(bpm) else { say(.sys, "usage: /tempo <50–180>"); return }
            rapBPM = bpm
            singBPM = bpm
            say(.sys, "tempo → \(bpm) bpm")
        case "mic": pickMic(arg)
        case "clear", "cls": log.removeAll(); scroll = 0
        case "quit", "exit", "q": quit()
        default:
            if let i = StyleCatalog.all.firstIndex(where: { $0.id == name }) {
                if arg.isEmpty { setMood(i) } else { speak(arg, style: StyleCatalog.all[i]) }
            } else {
                say(.err, "unknown command /\(name). type /help")
            }
        }
    }

    private func showHelp() {
        say(.brand, "commands")
        for c in Self.commands where !StyleCatalog.all.contains(where: { $0.id == c.name }) {
            say(.sys, ("/" + c.name + " " + c.args).padding(toLength: 28, withPad: " ", startingAt: 0) + c.help)
        }
        say(.sys, "/<mood> [text]".padding(toLength: 28, withPad: " ", startingAt: 0) + "say it once in a mood: " + StyleCatalog.all.map(\.id).joined(separator: " "))
        say(.brand, "keys")
        say(.sys, "enter speak · tab mood · ↑↓ history · esc stop · pgup/pgdn scroll · ^L clear · ^C quit")
        say(.sys, "drag an audio or video file into the window to clone the voice in it")
    }

    private func listVoices() {
        guard !voices.isEmpty else { say(.sys, "no voices yet. /new or drag a file in."); return }
        for (i, v) in voices.enumerated() {
            let mark = v.id == selectedVoiceID ? "▸" : " "
            let takes = ImportSession.kinds.map { v.takes[$0] != nil ? String($0.prefix(1)).uppercased() : "·" }.joined()
            say(.sys, "\(mark) \(String(i + 1).padding(toLength: 3, withPad: " ", startingAt: 0))\(v.name.padding(toLength: 26, withPad: " ", startingAt: 0)) \(takes)  \(Int(v.pitchHz)) Hz")
        }
        say(.sys, "/use <number> switches")
    }

    private func useVoice(_ arg: String) {
        let match: Voice?
        if let n = Int(arg), voices.indices.contains(n - 1) {
            match = voices[n - 1]
        } else {
            match = voices.first { $0.name.lowercased() == arg.lowercased() } ?? voices.first { $0.name.lowercased().hasPrefix(arg.lowercased()) }
        }
        guard let v = match, !arg.isEmpty else { say(.sys, "usage: /use <number|name>. /voices lists them."); return }
        selectedVoiceID = v.id
        say(.ok, "voice → \(v.name) · \(v.takes.count)/6 takes")
    }

    private func renameVoice(_ name: String) {
        guard let v = selectedVoice, !name.isEmpty else { say(.sys, "usage: /rename <new name>"); return }
        Task {
            do {
                updateVoice(try await client.renameVoice(id: v.id, name: name))
                say(.ok, "renamed to \(name)")
            } catch {
                say(.err, error.localizedDescription)
            }
        }
    }

    private func deleteVoice() {
        guard let v = selectedVoice else { say(.sys, "no voice selected."); return }
        askUser("delete \(v.name)? its takes go, clips stay. type yes", placeholder: "no") { [weak self] answer in
            guard let self else { return }
            guard ["yes", "y"].contains(answer.lowercased()) else { self.say(.sys, "kept \(v.name)"); return }
            Task {
                do {
                    try await self.client.deleteVoice(id: v.id)
                    self.voices.removeAll { $0.id == v.id }
                    self.selectedVoiceID = self.voices.first?.id
                    self.say(.ok, "deleted \(v.name)")
                } catch {
                    self.say(.err, error.localizedDescription)
                }
            }
        }
    }

    private func listClips() {
        guard !clips.isEmpty else { say(.sys, "no clips yet"); return }
        for (i, c) in clips.enumerated().prefix(10).reversed() {
            let number = "#\(clips.count - i)".padding(toLength: 6, withPad: " ", startingAt: 0)
            let mood = c.style.padding(toLength: 10, withPad: " ", startingAt: 0)
            say(.sys, "\(number)\(mood)\(String(format: "%5.1fs", c.seconds))  \(c.text.replacingOccurrences(of: "\n", with: " / ").prefix(60))")
        }
        say(.sys, "/play <number> · /finder <number>")
    }

    private func playClip(_ arg: String) {
        let target: URL?
        if arg.isEmpty { target = lastClip ?? clips.first?.url }
        else { target = Int(arg.replacingOccurrences(of: "#", with: "")).flatMap(clip(number:))?.url }
        guard let url = target else { say(.warn, "no such clip. /clips lists them."); return }
        stopSpeaking(quiet: true)
        player.play(url: url)
        say(.alter, "playing \(url.lastPathComponent)")
    }

    private func pickMic(_ arg: String) {
        mic.refreshDevices()
        if let n = Int(arg), mic.devices.indices.contains(n - 1) {
            mic.selectedUID = mic.devices[n - 1].uid
            say(.ok, "mic → \(mic.deviceName)")
            return
        }
        for (i, d) in mic.devices.enumerated() {
            say(.sys, "\(d.uid == mic.selectedUID ? "▸" : " ") \(i + 1)  \(d.name)\(d.bluetooth ? "  (bluetooth: call quality)" : "")")
        }
        say(.sys, "/mic <number> switches")
    }

    // MARK: Completion

    func completions() -> [Completion] {
        let text = input.text
        guard mode == .console, ask == nil, text.hasPrefix("/") else { return [] }
        guard let space = text.firstIndex(of: " ") else {
            let typed = text.dropFirst().lowercased()
            let starts = Self.commands.filter { $0.name.hasPrefix(typed) }
            let contains = typed.isEmpty ? [] : Self.commands.filter { !$0.name.hasPrefix(typed) && $0.name.contains(typed) }
            return (starts + contains).map {
                Completion(replace: "/" + $0.name + ($0.args.isEmpty ? "" : " "), label: "/" + $0.name + " " + $0.args,
                           detail: $0.help, runs: $0.args.isEmpty)
            }
        }
        let command = text[text.index(after: text.startIndex)..<space].lowercased()
        let rest = String(text[text.index(after: space)...])
        let head = "/" + command + " "
        func words(_ options: [(String, String)]) -> [Completion] {
            options.filter { $0.0.hasPrefix(rest.lowercased()) && $0.0 != rest }
                .map { Completion(replace: head + $0.0, label: $0.0, detail: $0.1, runs: true) }
        }
        switch command {
        case "mood": return words(StyleCatalog.all.map { ($0.id, $0.label) })
        case "redo": return words(EnrollStep.all.map { ($0.kind, $0.instruction) })
        case "use": return words(voices.enumerated().map { ("\($0.offset + 1)", "\($0.element.name) · \($0.element.takes.count)/6 takes") })
        case "quality": return words([("best", "slowest, closest to you"), ("fast", "starts sooner"), ("realtime", "starts right away")])
        case "melody": return words(melodies.map { ($0.id, "\($0.bpm) bpm") })
        case "mic": return words(mic.devices.enumerated().map { ("\($0.offset + 1)", $0.element.name) })
        case "clone", "import": return pathCompletions(head: head, partial: rest)
        case "add":
            if let gap = rest.firstIndex(of: " ") {
                return pathCompletions(head: head + rest[..<gap] + " ", partial: String(rest[rest.index(after: gap)...]))
            }
            return EnrollStep.all.filter { $0.kind.hasPrefix(rest.lowercased()) }
                .map { Completion(replace: head + $0.kind + " ", label: $0.kind, detail: "teach this mood from a file", runs: false) }
        default: return []
        }
    }

    /// Tab completion for file paths: folders and audio or video files.
    private func pathCompletions(head: String, partial: String) -> [Completion] {
        let expanded = partial.hasPrefix("~") ? NSString(string: partial).expandingTildeInPath : partial
        let folder: String
        let stem: String
        if expanded.isEmpty || expanded.hasSuffix("/") {
            folder = expanded
            stem = ""
        } else {
            folder = (expanded as NSString).deletingLastPathComponent
            stem = (expanded as NSString).lastPathComponent
        }
        let base = folder.isEmpty ? FileManager.default.currentDirectoryPath : folder
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base) else { return [] }
        let typedFolder = partial.isEmpty || partial.hasSuffix("/") ? partial : (partial as NSString).deletingLastPathComponent
        let prefix = typedFolder.isEmpty ? "" : (typedFolder.hasSuffix("/") ? typedFolder : typedFolder + "/")
        var entries: [(name: String, folder: Bool)] = []
        for name in names where name.lowercased().hasPrefix(stem.lowercased()) && (stem.hasPrefix(".") || !name.hasPrefix(".")) {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: (base as NSString).appendingPathComponent(name), isDirectory: &isDirectory)
            let media = Self.mediaExtensions.contains((name as NSString).pathExtension.lowercased())
            if isDirectory.boolValue || media { entries.append((name, isDirectory.boolValue)) }
        }
        entries.sort { ($0.folder ? 0 : 1, $0.name.lowercased()) < ($1.folder ? 0 : 1, $1.name.lowercased()) }
        return entries.prefix(40).map { e in
            Completion(replace: head + prefix + e.name + (e.folder ? "/" : ""), label: e.name + (e.folder ? "/" : ""),
                       detail: e.folder ? "folder" : "audio/video", runs: !e.folder)
        }
    }

    func ghostText() -> String? {
        let menu = completions()
        guard !menuHidden, menu.indices.contains(menuIndex) else { return nil }
        let pick = menu[menuIndex].replace
        let typed = input.text
        guard pick.count > typed.count, pick.lowercased().hasPrefix(typed.lowercased()) else { return nil }
        return String(pick.dropFirst(typed.count))
    }

    // MARK: Frame state

    private func update(_ dt: Double) {
        trackEnrollment()
        var target = 0.0
        if mode == .recording, mic.running { target = mic.level } else if player.playing { target = player.level }
        level += (target - level) * (target > level ? 0.5 : 0.15)
        rain.update(w: rainSize.w, h: rainSize.h, dt: dt)
        bootRain.update(w: max(1, canvas.w), h: max(1, canvas.h), dt: dt)
        if let s = importer, let at = s.previewAt, !player.playing, now - at > 0.6 { s.previewAt = nil }
    }

    /// Short glitch bursts every few seconds.
    var glitch: Double {
        let cycle = now.truncatingRemainder(dividingBy: 4.3)
        return cycle < 0.16 ? 1 - cycle / 0.16 : 0
    }

    // MARK: Drawing

    private func draw() {
        let c = canvas
        c.clear()
        guard c.w > 0, c.h > 0 else { return }
        if c.w < 60 || c.h < 18 {
            drawCentered(c, y: c.h / 2, [("make the window bigger for ALTER", Pal.dim, 0)])
            return
        }
        switch mode {
        case .boot, .quitting: drawBoot()
        default: drawConsole()
        }
    }

    private func drawBoot() {
        let c = canvas
        bootRain.draw(c, x: 0, y: 0, t: now, intensity: 0.3, spacing: 3)
        let logoY = max(1, c.h / 2 - 9)
        let intro = mode == .quitting ? 99 : now
        if c.w >= Logo.width + 4 {
            let x = (c.w - Logo.width) / 2
            for row in 0..<(Logo.height + 3) {
                for col in -3..<(Logo.width + 3) { c.put(x + col, logoY - 1 + row, 32, Pal.text, bg: Pal.ink) }
            }
            Logo.draw(c, x: x, y: logoY, time: now, intro: intro, colors: [Pal.hi, RGB(hex: 0x9DFFB8), Pal.mid, Pal.cyan], glitch: glitch)
        } else {
            Logo.drawMini(c, x: (c.w - 19) / 2, y: logoY + 2, time: now, glitch: glitch)
        }
        drawCentered(c, y: logoY + Logo.height + 1, [("made by ", Pal.dim, 0), ("Ardit", Pal.text, Attr.bold), (" · open source project", Pal.dim, 0)])
        if mode == .quitting {
            drawCentered(c, y: logoY + Logo.height + 4, [(spinner(now), Pal.hi, 0), ("  closing session", Pal.dim, 0)])
            return
        }
        // Boot log, typed out.
        let w = min(64, c.w - 8), x = (c.w - w) / 2
        var y = logoY + Logo.height + 4
        for line in bootLines {
            let age = now - line.at
            guard age > 0 else { continue }
            for col in -1..<(w + 1) { c.put(x + col, y, 32, Pal.text, bg: Pal.ink) }
            let state: Seg = line.ok == true ? ("[  OK  ]", Pal.hi, Attr.bold)
                : line.ok == false ? ("[ FAIL ]", Pal.red, Attr.bold)
                : ("[ \(spinner(now)) .. ]", Pal.amber, Attr.bold)
            let label = " " + line.label + " "
            let value = " " + line.value
            let dots = String(repeating: ".", count: max(2, w - 9 - label.count - value.count))
            let full = label + dots + value
            let shown = String(full.prefix(Int(age * 90)))
            drawSegs(c, x: x, y: y, [state, (shown, Pal.mid, 0)])
            if line.ok != nil, shown.count == full.count {
                c.text(x + 8 + label.count + dots.count, y, value, line.ok == true ? Pal.text : Pal.red, attr: Attr.bold)
            }
            y += 1
        }
        if let error = engineError {
            for (i, l) in wrap(error, w).prefix(3).enumerated() { c.text(x, y + 1 + i, l, Pal.red) }
            drawCentered(c, y: c.h - 2, [("r", Pal.text, Attr.bold), (" retry   ", Pal.dim, 0), ("q", Pal.text, Attr.bold), (" quit", Pal.dim, 0)])
        } else if engineReady, Int(now * 2) % 2 == 0 {
            drawCentered(c, y: y + 1, [("▌ press enter", Pal.hi, Attr.bold)])
        }
    }

    /// A box with a title in its top border. Returns the inside.
    func panel(_ r: Rect, _ title: String, right: String = "", accent: RGB = Pal.mid) -> Rect {
        let c = canvas
        guard r.w > 3, r.h > 1 else { return Rect(x: r.x, y: r.y, w: 0, h: 0) }
        for k in 0..<r.w {
            c.put(r.x + k, r.y, k == 0 ? 0x250C : k == r.w - 1 ? 0x2510 : 0x2500, Pal.faint)
            c.put(r.x + k, r.y + r.h - 1, k == 0 ? 0x2514 : k == r.w - 1 ? 0x2518 : 0x2500, Pal.faint)
        }
        for row in 1..<max(1, r.h - 1) {
            c.put(r.x, r.y + row, 0x2502, Pal.faint)
            c.put(r.x + r.w - 1, r.y + row, 0x2502, Pal.faint)
        }
        c.text(r.x + 2, r.y, " \(title) ", accent, attr: Attr.bold, maxWidth: r.w - 4)
        if !right.isEmpty {
            let rw = Canvas.width(right) + 2
            if rw + Canvas.width(title) + 8 < r.w { c.text(r.x + r.w - rw - 2, r.y, " \(right) ", Pal.dim) }
        }
        return Rect(x: r.x + 2, y: r.y + 1, w: r.w - 4, h: r.h - 2)
    }

    private func drawConsole() {
        let c = canvas
        drawTitleBar()
        let rightW = c.w >= 104 ? min(46, max(36, c.w * 31 / 100)) : 0
        let leftW = c.w - rightW
        let bodyTop = 1, bodyBottom = c.h - 3
        let bodyH = bodyBottom - bodyTop + 1
        let scopeH = max(5, min(11, bodyH * 30 / 100))
        drawScopePanel(Rect(x: 0, y: bodyTop, w: leftW, h: scopeH))
        let main = Rect(x: 0, y: bodyTop + scopeH, w: leftW, h: bodyH - scopeH)
        switch mode {
        case .recording:
            let cardH = min(main.h, 13)
            drawRecordingCard(Rect(x: main.x, y: main.y, w: main.w, h: cardH))
            drawLog(Rect(x: main.x, y: main.y + cardH, w: main.w, h: main.h - cardH))
        case .selecting:
            let cardH = min(main.h, 12)
            drawCloneCard(Rect(x: main.x, y: main.y, w: main.w, h: cardH))
            drawLog(Rect(x: main.x, y: main.y + cardH, w: main.w, h: main.h - cardH))
        default:
            drawLog(main)
        }
        if rightW > 0 { drawSide(Rect(x: leftW, y: bodyTop, w: rightW, h: bodyH)) }
        drawPrompt(y: c.h - 2)
        drawStatusBar(y: c.h - 1)
        drawMenu(above: c.h - 2)
    }

    private func drawTitleBar() {
        let c = canvas
        for x in 0..<c.w { c.put(x, 0, 32, Pal.text, bg: Pal.ghost) }
        c.text(0, 0, " ALTER ", Pal.ink, bg: Pal.hi, attr: Attr.bold)
        c.text(8, 0, "voice terminal · made by Ardit", Pal.mid, bg: Pal.ghost)
        let clock = Self.clockFormat.string(from: Date())
        let engine: [Seg] = engineReady ? [("● online", Pal.hi, Attr.bold)] : [(spinner(now) + " starting", Pal.amber, Attr.bold)]
        let right: [Seg] = [("engine ", Pal.dim, 0)] + engine + [("   " + clock + " ", Pal.text, 0)]
        var x = c.w - segsWidth(right)
        for s in right { x += c.text(x, 0, s.text, s.color, bg: Pal.ghost, attr: s.attr) }
    }

    private func drawScopePanel(_ r: Rect) {
        let c = canvas
        let inner: Rect
        if let demo = demoScope {
            inner = panel(r, "SCOPE", right: demo.label, accent: demo.color == Pal.cyan ? Pal.cyan : Pal.red)
            drawScope(c, x: inner.x, y: inner.y, w: inner.w, h: inner.h, samples: demo.samples, rate: 48_000,
                      level: level, color: demo.color, gain: &scopeGain)
        } else if mode == .recording, mic.running {
            let live = enroll?.phase == .recording
            inner = panel(r, "SCOPE", right: live ? "● mic · recording" : "mic · listening", accent: live ? Pal.red : Pal.mid)
            let voice = mic.scope.latest(4096)
            drawScope(c, x: inner.x, y: inner.y, w: inner.w, h: inner.h, samples: voice.samples, rate: voice.rate,
                      level: level, color: Pal.hi, gain: &scopeGain)
        } else if player.playing {
            let preview = importer?.previewAt != nil
            inner = panel(r, "SCOPE", right: preview ? "recording · preview" : "alter · speaking", accent: Pal.cyan)
            let voice = player.scope.latest(4096)
            drawScope(c, x: inner.x, y: inner.y, w: inner.w, h: inner.h, samples: voice.samples, rate: voice.rate,
                      level: level, color: preview ? Pal.hi : Pal.cyan, gain: &scopeGain)
        } else if generating {
            inner = panel(r, "SCOPE", right: "synthesizing", accent: Pal.cyan)
            rainSize = (max(1, inner.w), max(1, inner.h))
            rain.draw(c, x: inner.x, y: inner.y, t: now, intensity: 1, color: Pal.cyan, spacing: 1)
            let label = " \(spinner(now)) \(synthStatus) · \(String(format: "%.1fs", now - synthStarted)) "
            c.text(inner.x + max(0, (inner.w - label.count) / 2), inner.y + inner.h / 2, label, Pal.ink, bg: Pal.cyan, attr: Attr.bold)
        } else {
            inner = panel(r, "SCOPE", right: "standby")
            drawScope(c, x: inner.x, y: inner.y, w: inner.w, h: inner.h, samples: [], rate: 48_000,
                      level: 0, color: Pal.dim, gain: &scopeGain)
        }
        if now < flashUntil {
            let k = 0.25 * (flashUntil - now) / 0.5
            for y in inner.y..<(inner.y + inner.h) { for x in inner.x..<(inner.x + inner.w) { c.tint(x, y, Pal.hi, k) } }
        }
    }

    private func drawLog(_ r: Rect) {
        let c = canvas
        let inner = panel(r, "LOG", right: scroll > 0 ? "↑ \(scroll) · pgdn" : "\(log.count) events")
        guard inner.h > 0 else { return }
        let textX = 15
        let width = max(10, inner.w - textX)
        var rows: [[Seg]] = []
        for line in log {
            let pieces = Canvas.width(line.text) <= width ? [line.text] : wrap(line.text, width)   // keep column spacing
            for (i, piece) in pieces.enumerated() {
                if i == 0 {
                    rows.append([(line.time + " ", Pal.faint, 0), (line.tag.padding(toLength: 6, withPad: " ", startingAt: 0), line.tagColor, Attr.bold),
                                 (piece, line.textColor, line.kind == .you || line.kind == .brand ? Attr.bold : 0)])
                } else {
                    rows.append([(String(repeating: " ", count: textX), Pal.faint, 0), (piece, line.textColor, 0)])
                }
            }
        }
        if generating {
            rows.append([(Self.clockFormat.string(from: Date()) + " ", Pal.faint, 0), ("synth ", Pal.cyan, Attr.bold),
                         ("\(spinner(now)) \(synthStatus) · \(String(format: "%.1fs", now - synthStarted)) ", Pal.cyan, 0),
                         (progressBar(width: 12), Pal.cyan, 0)])
        }
        scroll = min(scroll, max(0, rows.count - inner.h))
        let end = rows.count - scroll
        let start = max(0, end - inner.h)
        for (i, row) in rows[start..<end].enumerated() {
            drawSegs(c, x: inner.x, y: inner.y + i, fit(row, inner.w))
        }
    }

    private func progressBar(width: Int) -> String {
        let pos = Int(now * 10) % (width * 2)
        let p = pos < width ? pos : width * 2 - pos - 1
        return (0..<width).map { abs($0 - p) <= 1 ? "▓" : "░" }.joined()
    }

    private func drawRecordingCard(_ r: Rect) {
        guard let e = enroll else { return }
        let c = canvas
        let live = e.phase == .recording
        let title = e.single ? "RECORDING · redo \(e.step.label.lowercased())" : "RECORDING · \(e.voiceName)"
        let inner = panel(r, title, right: e.single ? "" : "take \(e.index + 1)/\(e.steps.count)", accent: live ? Pal.red : Pal.hi)
        guard inner.h > 4 else { return }
        var y = inner.y
        let tagWidth = c.text(inner.x, y, " \(e.step.label.uppercased()) ", Pal.ink, bg: live ? Pal.red : Pal.hi, attr: Attr.bold)
        c.text(inner.x + tagWidth + 1, y, e.step.instruction.lowercased(), Pal.mid, maxWidth: inner.w - tagWidth - 1)
        y += 2
        for line in wrap("“" + e.step.phrase + "”", inner.w - 2).prefix(max(1, inner.h - 6)) {
            c.text(inner.x + 1, y, line, Pal.text, attr: Attr.bold)
            y += 1
        }
        y = inner.y + inner.h - 3
        let pulse = Int(now * 2.5) % 2 == 0
        let status: [Seg]
        switch e.phase {
        case .listening:
            status = [(pulse ? "○" : "◌", Pal.hi, Attr.bold), (" listening · start reading whenever you're ready", Pal.mid, 0)]
        case .recording:
            status = [(pulse ? "●" : "○", Pal.red, Attr.bold), (" REC ", Pal.red, Attr.bold), (String(format: "%.1fs", e.heard), Pal.text, Attr.bold),
                      ("  · stop talking when you're done", Pal.mid, 0)]
        case .checking:
            status = [(spinner(now), Pal.hi, Attr.bold), (" checking the take…", Pal.mid, 0)]
        case .accepted(let warnings):
            status = warnings.isEmpty ? [("✓", Pal.hi, Attr.bold), (" saved", Pal.hi, Attr.bold)]
                : [("!", Pal.amber, Attr.bold), (" saved with a note · enter keeps it, r redoes it", Pal.amber, 0)]
        case .rejected:
            status = [("✕", Pal.red, Attr.bold), (" didn't work · r tries again", Pal.red, 0)]
        case .finished:
            status = [("✓", Pal.hi, Attr.bold), (" done", Pal.hi, 0)]
        }
        drawSegs(c, x: inner.x, y: y, fit(status, inner.w))
        y += 1
        if !e.single {
            var x = inner.x
            for (i, step) in e.steps.enumerated() {
                let done = e.done.contains(step.kind)
                let label = " \(step.label.lowercased()) "
                if i == e.index {
                    x += c.text(x, y, label, Pal.ink, bg: live ? Pal.red : Pal.hi, attr: Attr.bold)
                } else {
                    x += c.text(x, y, label, done ? Pal.hi : Pal.faint, attr: done ? Attr.bold : 0)
                }
                x += 1
            }
        }
        var micLine: [Seg] = [("mic ", Pal.faint, 0), (mic.deviceName, Pal.mid, 0), ("  ", Pal.faint, 0)]
        micLine += meterSegs(mic.level, [Pal.hi, Pal.hi, Pal.amber, Pal.red], count: 14)
        if mic.selectedDevice?.bluetooth == true { micLine.append(("  bluetooth mic: tab to switch", Pal.amber, 0)) }
        drawSegs(c, x: inner.x, y: y + 1, fit(micLine, inner.w))
    }

    private func drawSide(_ r: Rect) {
        let c = canvas
        var y = r.y
        let brand = panel(Rect(x: r.x, y: y, w: r.w, h: 5), "ALTER", right: "v2.0")
        Logo.drawMini(c, x: brand.x + max(0, (brand.w - 19) / 2), y: brand.y, time: now, glitch: glitch)
        drawSegs(c, x: brand.x + max(0, (brand.w - 35) / 2), y: brand.y + 2,
                 fit([("made by ", Pal.dim, 0), ("Ardit", Pal.text, Attr.bold), (" · open source project", Pal.dim, 0)], brand.w))
        y += 5
        let voicePanel = panel(Rect(x: r.x, y: y, w: r.w, h: 5), "VOICE", right: voices.count > 1 ? "\(voices.count) voices" : "")
        if let v = selectedVoice {
            c.text(voicePanel.x, voicePanel.y, v.name, Pal.text, attr: Attr.bold, maxWidth: voicePanel.w)
            var x = voicePanel.x
            x += c.text(x, voicePanel.y + 1, "takes ", Pal.faint)
            for step in EnrollStep.all {
                let has = v.takes[step.kind] != nil
                x += c.text(x, voicePanel.y + 1, String(step.label.prefix(1)), has ? Pal.ink : Pal.faint, bg: has ? Pal.hi : nil, attr: Attr.bold)
                x += 1
            }
            c.text(voicePanel.x, voicePanel.y + 2, "\(v.takes.count)/6 recorded · \(Int(v.pitchHz)) Hz", Pal.dim, maxWidth: voicePanel.w)
        } else {
            c.text(voicePanel.x, voicePanel.y, "no voice yet", Pal.amber)
            c.text(voicePanel.x, voicePanel.y + 1, "/new, or drag a file in", Pal.dim)
        }
        y += 5
        let all = StyleCatalog.all
        let rows = (all.count + 1) / 2
        let moodPanel = panel(Rect(x: r.x, y: y, w: r.w, h: rows + 3), "MOOD", right: "tab ⇄")
        let colW = moodPanel.w / 2
        for (i, s) in all.enumerated() {
            let x = moodPanel.x + (i / rows) * colW, yy = moodPanel.y + i % rows
            let own = s.take.map { $0 != "natural" && selectedVoice?.takes[$0] != nil } ?? false
            if i == styleIndex {
                c.text(x, yy, "▸\(s.id)".padding(toLength: colW - 1, withPad: " ", startingAt: 0), Pal.ink, bg: Pal.hi, attr: Attr.bold)
            } else {
                c.text(x, yy, " \(s.id)\(own ? "*" : "")", s.kind == .performance ? Pal.mid : Pal.dim)
            }
        }
        c.text(moodPanel.x, moodPanel.y + rows, "* learned from your own take", Pal.faint, maxWidth: moodPanel.w)
        y += rows + 3
        let left = r.y + r.h - y
        guard left >= 4 else { return }
        let clipPanel = panel(Rect(x: r.x, y: y, w: r.w, h: left), "CLIPS", right: "/play n")
        for (i, clip) in clips.prefix(clipPanel.h).enumerated() {
            let number = "#\(clips.count - i)".padding(toLength: 5, withPad: " ", startingAt: 0)
            let row: [Seg] = [(number, Pal.mid, Attr.bold), (clip.style.padding(toLength: 9, withPad: " ", startingAt: 0), Pal.dim, 0),
                              (clip.text.replacingOccurrences(of: "\n", with: " / "), Pal.faint, 0)]
            drawSegs(c, x: clipPanel.x, y: clipPanel.y + i, fit(row, clipPanel.w))
        }
    }

    private func drawPrompt(y: Int) {
        let c = canvas
        var x = 1
        var hint = ""
        if let a = ask {
            x += drawSegs(c, x: x, y: y, [("? ", Pal.amber, Attr.bold), (a.prompt, Pal.amber, 0), (" ❯ ", Pal.amber, Attr.bold)])
            hint = a.placeholder
        } else {
            switch mode {
            case .recording:
                drawSegs(c, x: x, y: y, [("rec ❯ ", Pal.red, Attr.bold), ("enter done · s skip · r redo · tab mic · esc cancel", Pal.dim, 0)])
                return
            case .selecting:
                drawSegs(c, x: x, y: y, fit([("clip ❯ ", Pal.hi, Attr.bold),
                                             ("←→ move · ⇧←→ or [ ] jump · space listen · tab mood · enter use it · esc cancel", Pal.dim, 0)], c.w - 2))
                return
            default:
                let voice = selectedVoice?.name.lowercased().replacingOccurrences(of: " ", with: "-") ?? "nobody"
                x += drawSegs(c, x: x, y: y, [("alter", Pal.hi, Attr.bold), ("@", Pal.faint, 0), (voice, Pal.text, 0),
                                               (" [\(style.id)]", style.kind == .performance ? Pal.cyan : Pal.mid, Attr.bold),
                                               (" ❯ ", Pal.hi, Attr.bold)])
                hint = "type something to hear it · / for commands · drag a file in to clone it"
            }
        }
        let available = c.w - x - 2
        let chars = input.chars
        let start = max(0, input.cursor - available + 1)
        let blink = Int(now * 2.2) % 2 == 0
        var cx = x
        for (i, ch) in chars.enumerated() where i >= start {
            if cx - x >= available { break }
            let isCursor = i == input.cursor && blink
            cx += c.text(cx, y, String(ch), isCursor ? Pal.ink : Pal.text, bg: isCursor ? Pal.hi : nil)
        }
        if chars.isEmpty && !hint.isEmpty {
            c.text(cx + 1, y, hint, Pal.faint, attr: Attr.italic, maxWidth: max(0, available - 1))
        }
        if input.cursor >= chars.count {
            if blink { c.put(cx, y, 32, Pal.ink, bg: Pal.hi) }
            if let ghost = ghostText() { c.text(cx + 1, y, ghost, Pal.faint, maxWidth: max(0, available - (cx - x) - 1)) }
        }
    }

    private func drawMenu(above y: Int) {
        let c = canvas
        let menu = completions()
        guard !menu.isEmpty, !menuHidden else { return }
        let visible = min(8, menu.count)
        let first = max(0, min(menuIndex - visible + 1, menu.count - visible))
        let labelW = min(30, (menu.map { Canvas.width($0.label) }.max() ?? 10) + 2)
        let w = min(c.w - 4, labelW + 4 + (menu.map { Canvas.width($0.detail) }.max() ?? 0) + 2)
        let r = Rect(x: 1, y: y - visible - 2, w: w, h: visible + 2)
        for row in r.y..<(r.y + r.h) { for xx in r.x..<(r.x + r.w) { c.put(xx, row, 32, Pal.text, bg: Pal.ink) } }
        let inner = panel(r, "COMMANDS", right: "↑↓ · tab · enter", accent: Pal.hi)
        for row in 0..<visible {
            let item = menu[first + row]
            let selected = first + row == menuIndex
            let label = item.label.padding(toLength: labelW, withPad: " ", startingAt: 0)
            if selected { for xx in (inner.x - 1)..<(inner.x + inner.w + 1) { c.put(xx, inner.y + row, 32, Pal.text, bg: Pal.hi) } }
            c.text(inner.x, inner.y + row, label, selected ? Pal.ink : Pal.hi, bg: selected ? Pal.hi : Pal.ink, attr: Attr.bold, maxWidth: inner.w)
            c.text(inner.x + labelW + 1, inner.y + row, item.detail, selected ? Pal.ink : Pal.dim, bg: selected ? Pal.hi : Pal.ink,
                   maxWidth: max(0, inner.w - labelW - 1))
        }
    }

    private func drawStatusBar(y: Int) {
        let c = canvas
        for x in 0..<c.w { c.put(x, y, 32, Pal.text, bg: Pal.ghost) }
        var segs: [(String, RGB, RGB)] = [(" ALTER ", Pal.ink, Pal.hi)]
        segs.append((" \(selectedVoice?.name ?? "no voice") ", Pal.text, Pal.faint))
        segs.append((" \(style.id) ", Pal.ink, style.kind == .performance ? Pal.cyan : Pal.mid))
        segs.append((" \(Self.profiles[profileIndex].label) ", Pal.text, Pal.ghost))
        if style.id == "sing" {
            segs.append((" \(melodies[min(melodyIndex, melodies.count - 1)].id)\(singBPM.map { " \($0) bpm" } ?? "") ", Pal.text, Pal.ghost))
        }
        if style.id == "rap" { segs.append((" \(rapBPM) bpm ", Pal.text, Pal.ghost)) }
        var x = 0
        for s in segs { x += c.text(x, y, s.0, s.1, bg: s.2, attr: Attr.bold) }
        let keys: String
        switch mode {
        case .recording: keys = "esc cancel · ^C quit "
        case .selecting: keys = "enter use it · esc cancel · ^C quit "
        default: keys = "enter speak · / commands · tab mood · esc stop · ^C quit "
        }
        if x + keys.count + 2 < c.w { c.text(c.w - keys.count, y, keys, Pal.dim, bg: Pal.ghost) }
    }
}
