@preconcurrency import AVFoundation
import Foundation

/// Cloning a voice from recordings that already exist: a voice memo, a podcast, an interview, a video.
/// ALTER reads the whole file, picks the clearest 14 seconds of speech, and lets you move the pick
/// and listen before it learns from it.
@MainActor
final class ImportSession {
    nonisolated static let rate = 22_050.0
    nonisolated static let window = 14.0
    static let kinds = EnrollStep.all.map(\.kind)

    var fileName = ""
    var samples: [Float] = []
    var peaks: [(Float, Float)] = []
    var speechPrefix: [Int] = []          // running count of speech frames (20 ms each)
    var start = 0.0
    var length = 0.0
    var kind = "natural"
    var voice: Voice?                     // nil: clone a new voice; set: teach it another mood
    var uploading = false
    var previewAt: Double?
    var previewFrom = 0.0

    var duration: Double { Double(samples.count) / Self.rate }

    func move(_ seconds: Double) {
        start = max(0, min(duration - length, start + seconds))
    }

    /// Share of the selection that is speech (0…1).
    var speechShare: Double {
        guard !speechPrefix.isEmpty else { return 0 }
        let a = min(speechPrefix.count - 1, Int(start / 0.02))
        let b = min(speechPrefix.count - 1, Int((start + length) / 0.02))
        return b > a ? Double(speechPrefix[b] - speechPrefix[a]) / Double(b - a) : 0
    }

    var selection: [Float] {
        let a = max(0, Int(start * Self.rate))
        let b = min(samples.count, Int((start + length) * Self.rate))
        return b > a ? Array(samples[a..<b]) : []
    }

    // MARK: Files

    /// Undo what dragging a file into a terminal does: quotes, backslash escapes, file:// URLs.
    nonisolated static func cleanPath(_ raw: String) -> String {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.count >= 2, let first = p.first, let last = p.last,
           (first == "'" && last == "'") || (first == "\"" && last == "\"") {
            p = String(p.dropFirst().dropLast())
        }
        if p.hasPrefix("file://"), let url = URL(string: p) { p = url.path }
        var out = ""
        var escaped = false
        for ch in p {
            if escaped { out.append(ch); escaped = false } else if ch == "\\" { escaped = true } else { out.append(ch) }
        }
        if out.hasPrefix("~") { out = NSString(string: out).expandingTildeInPath }
        return out
    }

    /// Any audio or video file to mono float samples at 22.05 kHz (first 30 minutes). Uses ffmpeg when
    /// it's installed, which reads nearly everything, and AVFoundation otherwise.
    nonisolated static func decode(_ url: URL) throws -> [Float] {
        let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
        if let ffmpeg {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("alter-import-\(UUID().uuidString).f32")
            defer { try? FileManager.default.removeItem(at: tmp) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = ["-v", "error", "-nostdin", "-y", "-i", url.path, "-t", "1800", "-vn",
                                 "-ac", "1", "-ar", "22050", "-f", "f32le", tmp.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0, let data = try? Data(contentsOf: tmp), data.count >= 4 {
                return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
        }
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        let frames = AVAudioFrameCount(min(file.length, Int64(source.sampleRate * 1800)))
        guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames) else {
            throw EngineError(message: "That file has no audio.")
        }
        try file.read(into: input, frameCount: frames)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: source, to: target),
              let output = AVAudioPCMBuffer(pcmFormat: target,
                                            frameCapacity: AVAudioFrameCount(Double(input.frameLength) * rate / source.sampleRate) + 4096)
        else { throw EngineError(message: "That file's audio format isn't supported.") }
        converter.downmix = true
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    /// Finds the 14-second stretch with the most talking and no distortion, starting on a word.
    nonisolated static func analyze(_ s: [Float]) -> (start: Double, length: Double, prefix: [Int])? {
        let hop = Int(rate * 0.02)
        let n = s.count / hop
        guard n > 100 else { return nil }
        var db = [Double](repeating: -120, count: n)
        var clipped = [Bool](repeating: false, count: n)
        s.withUnsafeBufferPointer { p in
            for i in 0..<n {
                var sum: Float = 0
                var peak: Float = 0
                for j in (i * hop)..<((i + 1) * hop) {
                    let v = p[j]
                    sum += v * v
                    peak = max(peak, abs(v))
                }
                db[i] = 20 * log10(Double((sum / Float(hop)).squareRoot()) + 1e-9)
                clipped[i] = peak > 0.985
            }
        }
        let sorted = db.sorted()
        let noise = max(-90, sorted[n / 10])
        let loud = sorted[min(n - 1, n * 97 / 100)]
        let threshold = max(noise + 9, loud - 32, -62)
        // Talking rises and falls with every syllable (about 6–9 dB between frames 40 ms apart);
        // singing over music or a steady noise bed barely moves (2–3 dB). Weight by that.
        var prefix = [Int](repeating: 0, count: n + 1)
        var clipPrefix = [Int](repeating: 0, count: n + 1)
        var swingPrefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n {
            let speech = db[i] > threshold
            prefix[i + 1] = prefix[i] + (speech ? 1 : 0)
            clipPrefix[i + 1] = clipPrefix[i] + (clipped[i] ? 1 : 0)
            swingPrefix[i + 1] = swingPrefix[i] + (speech && i >= 2 ? min(20, abs(db[i] - db[i - 2])) : 0)
        }
        guard prefix[n] >= 100 else { return nil }                    // under 2 s of speech
        // Each speech frame counts by how talk-like the second around it is.
        var talkPrefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n {
            var weight = 0.0
            if prefix[i + 1] > prefix[i] {
                let lo = max(0, i - 25), hi = min(n, i + 25)
                let swing = (swingPrefix[hi] - swingPrefix[lo]) / Double(max(1, prefix[hi] - prefix[lo]))
                let talky = min(1, swing / 6)
                weight = talky * talky
            }
            talkPrefix[i + 1] = talkPrefix[i] + weight
        }
        let win = min(n, Int(window / 0.02))
        var best = 0
        var bestScore = -Double.infinity
        for a in stride(from: 0, through: n - win, by: 5) {
            let score = (talkPrefix[a + win] - talkPrefix[a]) * 4 - Double(clipPrefix[a + win] - clipPrefix[a]) * 12
            if score > bestScore { bestScore = score; best = a }
        }
        var a = best
        while a < best + win - 1 && talkPrefix[a + 1] - talkPrefix[a] < 0.12 { a += 1 }   // start on talking, not a tone or held note
        a = max(0, a - 8)
        return (Double(a) * 0.02, Double(min(win, n - a)) * 0.02, prefix)
    }

    nonisolated static func peaks(_ s: [Float], buckets: Int) -> [(Float, Float)] {
        guard !s.isEmpty else { return [] }
        let size = max(1, s.count / buckets)
        return stride(from: 0, to: s.count, by: size).map { i in
            var lo: Float = 0, hi: Float = 0
            for v in s[i..<min(s.count, i + size)] { lo = min(lo, v); hi = max(hi, v) }
            return (lo, hi)
        }
    }

    nonisolated static func clock(_ t: Double) -> String {
        let m = Int(t) / 60
        let s = t - Double(m * 60)
        return String(format: "%d:%04.1f", m, s)
    }
}

// MARK: - Console flow

extension AlterApp {
    /// `/clone <file>`, `/add <mood> <file>`, or a file dropped into the window.
    func startClone(path: String, kind: String, into voice: Voice?) {
        guard engineReady else { say(.warn, "the engine is still starting."); return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            say(.err, "no file at \(path)")
            return
        }
        stopSpeaking(quiet: true)
        let session = ImportSession()
        session.fileName = URL(fileURLWithPath: path).lastPathComponent
        session.kind = kind
        session.voice = voice
        importer = session
        importerName = ""
        say(.sys, "reading \(session.fileName)…")
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[Float], Error> in
                Result { try ImportSession.decode(URL(fileURLWithPath: path)) }
            }.value
            guard importer === session else { return }
            switch result {
            case .success(let samples):
                let analysis = await Task.detached(priority: .userInitiated) { ImportSession.analyze(samples) }.value
                let peaks = await Task.detached(priority: .userInitiated) { ImportSession.peaks(samples, buckets: 2400) }.value
                guard let analysis else {
                    importer = nil
                    say(.err, "no clear speech in \(session.fileName). use a recording where one person talks.")
                    return
                }
                session.samples = samples
                session.peaks = peaks
                session.speechPrefix = analysis.prefix
                session.start = analysis.start
                session.length = analysis.length
                mode = .selecting
                say(.ok, "\(session.fileName) · \(ImportSession.clock(session.duration)) · picked \(ImportSession.clock(session.start))–\(ImportSession.clock(session.start + session.length)) · \(Int(session.speechShare * 100))% talking")
                say(.sys, "move it with ←→, listen with space, press enter to clone from it")
            case .failure(let error):
                importer = nil
                say(.err, "couldn't read \(session.fileName): \(error.localizedDescription)")
            }
        }
    }

    func selectingKey(_ key: Key) {
        guard let s = importer, !s.uploading else { return }
        switch key {
        case .left: s.move(-0.5); restartPreview()
        case .right: s.move(0.5); restartPreview()
        case .shiftLeft, .char("["): s.move(-5); restartPreview()
        case .shiftRight, .char("]"): s.move(5); restartPreview()
        case .char(" "): togglePreview()
        case .tab:
            if s.voice != nil, let i = ImportSession.kinds.firstIndex(of: s.kind) {
                s.kind = ImportSession.kinds[(i + 1) % ImportSession.kinds.count]
            }
        case .enter: confirmClone()
        case .esc:
            stopPreview()
            importer = nil
            mode = .console
            say(.sys, "clone cancelled")
        default: break
        }
    }

    private func confirmClone() {
        guard let s = importer else { return }
        stopPreview()
        let consent: () -> Void = { [weak self] in
            self?.askUser("is this your voice, or did the person agree to be cloned? y/n", placeholder: "n") { answer in
                guard let self else { return }
                if answer.lowercased().hasPrefix("y") {
                    self.uploadClone(s)
                } else {
                    self.say(.warn, "not cloned. only clone voices you have permission to use.")
                    self.importer = nil
                    self.mode = .console
                }
            }
        }
        if s.voice == nil {
            let stem = (s.fileName as NSString).deletingPathExtension
            askUser("name for this voice", placeholder: stem) { [weak self] name in
                self?.importerName = name
                consent()
            }
        } else {
            consent()
        }
    }

    private func uploadClone(_ s: ImportSession) {
        s.uploading = true
        let wav = WAV.encode(s.selection, sampleRate: Int(ImportSession.rate))
        let name = importerName.isEmpty ? (s.fileName as NSString).deletingPathExtension : importerName
        say(.sys, "learning \(s.kind) from \(ImportSession.clock(s.start))–\(ImportSession.clock(s.start + s.length)) of \(s.fileName)…")
        Task {
            var created = false
            do {
                if s.voice == nil {
                    s.voice = try await client.createVoice(name: String(name.prefix(60)))
                    created = true
                }
                guard let voice = s.voice else { return }
                let result = try await client.uploadTake(voiceID: voice.id, kind: s.kind, wav: wav)
                updateVoice(result.voice)
                for w in result.warnings { say(.warn, w) }
                importer = nil
                importerName = ""
                mode = .console
                celebrate()
                selectedVoiceID = voice.id
                say(.ok, "\(result.voice.name) learned \(s.kind) from \(s.fileName) · \(result.voice.takes.count)/6 takes")
                if created {
                    say(.sys, "teach it a mood from another file: /add happy <file>")
                    setMood(0, announce: false)
                    speak(Self.greeting, style: style)
                }
            } catch {
                s.uploading = false
                if created, let voice = s.voice {
                    try? await client.deleteVoice(id: voice.id)
                    s.voice = nil
                }
                say(.err, "\(error.localizedDescription) move the selection to a clearer part and press enter again.")
            }
        }
    }

    private func togglePreview() {
        guard let s = importer else { return }
        if s.previewAt != nil { stopPreview(); return }
        let clip = s.selection
        guard !clip.isEmpty else { return }
        player.beginStream()
        player.enqueue(clip)
        player.endStream()
        s.previewAt = now
        s.previewFrom = s.start
    }

    private func restartPreview() {
        guard importer?.previewAt != nil else { return }
        stopPreview()
        togglePreview()
    }

    private func stopPreview() {
        if importer?.previewAt != nil { player.stop() }
        importer?.previewAt = nil
    }

    /// The whole recording as a waveform, with the stretch ALTER will learn from lit up.
    func drawCloneCard(_ r: Rect) {
        guard let s = importer else { return }
        let c = canvas
        let target = s.voice.map { "teaching \($0.name) \(s.kind)" } ?? "new voice"
        let inner = panel(r, "CLONE · \(s.fileName)", right: "\(ImportSession.clock(s.duration)) · \(target)", accent: Pal.hi)
        guard inner.h >= 6, s.duration > 0 else { return }
        let w = inner.w, x = inner.x
        let h = max(3, inner.h - 5)
        let wy = inner.y
        let selA = s.start / s.duration, selB = (s.start + s.length) / s.duration
        let cx0 = max(0, Int(selA * Double(w))), cx1 = min(w - 1, Int(selB * Double(w)))
        for cx in cx0...max(cx0, cx1) { for cy in 0..<h { c.tint(x + cx, wy + cy, Pal.hi, 0.12) } }
        var br = Braille(w: w, h: h)
        let W = br.dotsWide, H = br.dotsHigh
        let mid = Double(H - 1) / 2
        let buckets = s.peaks.count
        var top: Float = 0.0001
        for p in s.peaks { top = max(top, max(-p.0, p.1)) }
        for px in 0..<W where buckets > 0 {
            let b0 = px * buckets / W
            let b1 = max(b0 + 1, (px + 1) * buckets / W)
            var amp: Float = 0
            for b in b0..<min(b1, buckets) { amp = max(amp, max(-s.peaks[b].0, s.peaks[b].1)) }
            let u = (Double(px) + 0.5) / Double(W)
            let inside = u >= selA && u <= selB
            let half = max(0.5, Double(amp / top) * (Double(H) / 2 - 0.5))
            for py in Int((mid - half).rounded())...Int((mid + half).rounded()) { br.dot(px, py, inside ? Pal.hi : Pal.faint) }
        }
        br.blit(c, x, wy)
        for cy in 0..<h {
            c.put(x + cx0, wy + cy, 0x258F, Pal.text)
            c.put(x + cx1, wy + cy, 0x2595, Pal.text)
        }
        if let at = s.previewAt {
            let px = x + Int((s.previewFrom + now - at) / s.duration * Double(w))
            if px > x + cx0 && px < x + cx1 { for cy in 0..<h { c.put(px, wy + cy, 0x2502, Pal.cyan, attr: Attr.bold) } }
        }
        let ry = wy + h
        let end = ImportSession.clock(s.duration)
        let label = "\(ImportSession.clock(s.start)) – \(ImportSession.clock(s.start + s.length))"
        let lw = Canvas.width(label)
        let lx = max(x, min(x + w - lw, x + (cx0 + cx1) / 2 - lw / 2))
        if lx > x + 6 { c.text(x, ry, "0:00", Pal.faint) }
        if lx + lw < x + w - Canvas.width(end) - 2 { c.text(x + w - Canvas.width(end), ry, end, Pal.faint) }
        c.text(lx, ry, label, Pal.text, attr: Attr.bold)
        var info = x
        info += c.text(info, ry + 2, "using ", Pal.dim)
        info += c.text(info, ry + 2, String(format: "%.1f s", s.length), Pal.text, attr: Attr.bold)
        info += c.text(info, ry + 2, " · \(Int(s.speechShare * 100))% talking · as ", Pal.dim)
        info += c.text(info, ry + 2, " \(s.kind.uppercased()) ", Pal.ink, bg: Pal.hi, attr: Attr.bold)
        if s.voice != nil { c.text(info + 1, ry + 2, "tab changes it", Pal.faint) }
        c.text(x, ry + 3, s.uploading ? "\(spinner(now)) learning the voice…" : "only one person should talk in the lit part",
               s.uploading ? Pal.hi : Pal.faint, maxWidth: w)
    }
}
