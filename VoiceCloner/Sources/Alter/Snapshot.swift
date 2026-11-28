import AppKit
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `alter --snapshot <dir>`: renders each screen with demo data to PNG, approximating a terminal
/// (Menlo, block and braille characters drawn as shapes like terminals do).
@MainActor
enum Snapshot {
    static func renderAll(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let app = AlterApp()
        let size = (ProcessInfo.processInfo.environment["ALTER_SNAPSHOT_SIZE"] ?? "128x44").split(separator: "x").compactMap { Int($0) }
        app.canvas.resize(size.first ?? 128, size.last ?? 44)
        var t = 0.0
        func run(until end: Double, each: (Double) -> Void = { _ in }) {
            while t < end {
                each(t)
                app.compose(time: t)
                t += 1.0 / 30
            }
        }
        func save(_ name: String) {
            write(app.canvas, to: dir.appendingPathComponent(name + ".png"))
            print(dir.appendingPathComponent(name + ".png").path)
        }

        let takes = Dictionary(uniqueKeysWithValues: EnrollStep.all.map {
            ($0.kind, TakeInfo(seconds: 9, levelDb: -28, snrDb: 38, warnings: [], recorded: ""))
        })
        let voice = Voice(id: "demo", name: "Ardit", created: "", pitchHz: 132, takes: takes, ready: true)
        let second = Voice(id: "demo2", name: "Podcast guest", created: "", pitchHz: 97,
                           takes: ["natural": takes["natural"]!], ready: true)

        // Boot sequence.
        app.bootLine("alter", "voice terminal 2.0 · runs 100% on this Mac", ok: true)
        run(until: 0.5)
        app.bootLine("engine", "loading voice model…", ok: nil)
        run(until: 1.3); save("01-boot")
        app.engineReady = true
        app.bootLine("engine", "online · 127.0.0.1:7863", ok: true)
        app.bootLine("model", "IndexTTS2 · MLX 8-bit", ok: true)
        app.bootLine("voices", "11 loaded", ok: true)
        app.bootLine("clips", "106 saved", ok: true)
        app.bootLine("mic", "MacBook Pro Microphone", ok: true)
        run(until: 3.0); save("02-boot-ready")

        // Console.
        app.voices = [voice, second]
        app.selectedVoiceID = voice.id
        let lines = [("natural", "Hey, it's me. Just checking in, I hope your day is going great."),
                     ("angry", "I've had it. This is the last time I'm cleaning up your mess, do you hear me?"),
                     ("sing", "Under city lights we're dancing slow / Every star is shining just for you"),
                     ("whisper", "Come closer. I have a secret, and nobody else can know.")]
        app.clips = lines.reversed().enumerated().map { i, line in
            ClipInfo(url: URL(fileURLWithPath: "/tmp/2026112\(i)-demo-\(line.0).wav"), text: line.1, style: line.0, seconds: 4.2 + Double(i))
        }
        app.enterConsole()
        app.say(.you, "[natural] " + lines[0].1)
        app.say(.alter, "natural · 5.7s audio in 8.9s · clip #105 · /play replays it")
        app.say(.you, "[angry] " + lines[1].1)
        app.say(.alter, "angry · 4.9s audio in 7.2s · clip #106 · /play replays it")
        app.setMood(2, announce: false)
        app.input.set("i can't believe this actually works")
        run(until: 4.0); save("03-console")

        app.input.set("/cl")
        run(until: 4.4); save("04-command-menu")
        app.input.set("/clone ~/Des")
        run(until: 4.8); save("05-path-complete")
        app.input.set("/help")
        app.handle(.enter)
        run(until: 5.2); save("06-help")

        // Making a line.
        app.log.removeAll()
        app.enterConsoleLines()
        app.say(.you, "[sing] Under city lights we're dancing slow / Every star is shining just for you")
        app.setMood(StyleCatalog.all.firstIndex { $0.id == "sing" }!, announce: false)
        app.generating = true
        app.synthStatus = "voicing line 2 of 4"
        app.synthStarted = t - 3.2
        run(until: 6.5); save("07-synthesizing")
        app.generating = false
        app.demoScope = (vowel(f0: 196, seconds: 0.2), "alter · speaking", Pal.cyan)
        app.level = 0.8
        run(until: 7.0) { _ in app.level = 0.8 }
        save("08-alter-speaking")
        app.demoScope = nil

        // Recording with the mic.
        var fresh = voice
        fresh.takes = ["natural": takes["natural"]!]
        let e = Enroll(app: app, voice: fresh, steps: EnrollStep.all, single: false)
        e.index = 1
        e.done = ["natural"]
        app.enroll = e
        app.mode = .recording
        e.phase = .recording
        e.heard = 3.4
        app.demoScope = (vowel(f0: 132, seconds: 0.2), "● mic · recording", Pal.hi)
        app.mic.level = 0.7
        run(until: 8.0) { _ in app.level = 0.75 }
        save("09-recording")
        app.demoScope = nil
        app.enroll = nil
        app.mode = .console

        // Cloning from a file: ALTER_IMPORT_FILE=<audio or video> renders the real analysis of that file.
        if let file = ProcessInfo.processInfo.environment["ALTER_IMPORT_FILE"],
           let samples = try? ImportSession.decode(URL(fileURLWithPath: file)),
           let analysis = ImportSession.analyze(samples) {
            let session = ImportSession()
            session.fileName = URL(fileURLWithPath: file).lastPathComponent
            session.samples = samples
            session.peaks = ImportSession.peaks(samples, buckets: 2400)
            session.speechPrefix = analysis.prefix
            session.start = analysis.start
            session.length = analysis.length
            app.importer = session
            app.mode = .selecting
            app.say(.you, "[drop] ~/Desktop/" + session.fileName)
            app.say(.ok, "\(session.fileName) · \(ImportSession.clock(session.duration)) · picked \(ImportSession.clock(session.start))–\(ImportSession.clock(session.start + session.length)) · \(Int(session.speechShare * 100))% talking")
            run(until: 9.0); save("10-clone")
            app.askUser("name for this voice", placeholder: "podcast") { _ in }
            app.input.set("Podcast guest")
            run(until: 9.5); save("11-clone-name")
        }
    }

    /// A sung "ah": harmonics shaped by three vowel formants.
    static func vowel(f0: Double, seconds: Double, rate: Double = 48_000) -> [Float] {
        let n = Int(seconds * rate)
        var s = [Float](repeating: 0, count: n)
        let formants: [(Double, Double)] = [(730, 90), (1090, 110), (2440, 160)]
        for h in 1...24 {
            let f = f0 * Double(h)
            var amp = 0.0
            for (fc, bw) in formants { amp += 1 / (1 + pow((f - fc) / bw, 2)) }
            amp = amp / Double(h).squareRoot() * 0.3 + 0.02 / Double(h)
            for i in 0..<n { s[i] += Float(amp * sin(2 * .pi * f * Double(i) / rate + Double(h) * 0.9)) }
        }
        return s
    }

    // MARK: PNG

    private static func cg(_ c: RGB) -> CGColor {
        CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }

    static func write(_ canvas: Canvas, to url: URL) {
        let cw = 10, ch = 21
        let width = canvas.w * cw, height = canvas.h * ch
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        let regular = CTFontCreateWithName("Menlo" as CFString, 16.5, nil)
        let bold = CTFontCreateCopyWithSymbolicTraits(regular, 16.5, nil, .traitBold, .traitBold) ?? regular
        let italic = CTFontCreateCopyWithSymbolicTraits(regular, 16.5, nil, .traitItalic, .traitItalic) ?? regular

        for y in 0..<canvas.h {
            for x in 0..<canvas.w {
                let cell = canvas.cells[y * canvas.w + x]
                if cell.ch == 0 { continue }
                let span = cell.attr & Attr.wide != 0 ? 2 : 1
                let r = CGRect(x: x * cw, y: y * ch, width: cw * span, height: ch)
                ctx.setFillColor(cg(cell.bg))
                ctx.fill(r)
                guard cell.ch != 32 else { continue }
                ctx.setFillColor(cg(cell.fg))
                ctx.setStrokeColor(cg(cell.fg))
                if drawShape(cell.ch, in: r, ctx) { continue }
                let font = cell.attr & Attr.bold != 0 ? bold : cell.attr & Attr.italic != 0 ? italic : regular
                let s = String(UnicodeScalar(cell.ch).map(Character.init) ?? " ")
                let attributed = NSAttributedString(string: s, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): cg(cell.fg),
                ])
                let line = CTLineCreateWithAttributedString(attributed)
                ctx.saveGState()
                ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                ctx.textPosition = CGPoint(x: r.minX, y: r.minY + 15.5)
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            }
        }
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    /// Block, box and braille characters, drawn as geometry so they join up like in a real terminal.
    private static func drawShape(_ v: UInt32, in r: CGRect, _ ctx: CGContext) -> Bool {
        let midX = r.minX + r.width / 2, midY = r.minY + r.height / 2
        func hline(_ y: CGFloat, _ x0: CGFloat, _ x1: CGFloat, _ w: CGFloat = 1.6) { ctx.fill(CGRect(x: x0, y: y - w / 2, width: x1 - x0, height: w)) }
        func vline(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat, _ w: CGFloat = 1.6) { ctx.fill(CGRect(x: x - w / 2, y: y0, width: w, height: y1 - y0)) }
        let d: CGFloat = 2.2
        switch v {
        case 0x2588: ctx.fill(r)
        case 0x2590: ctx.fill(CGRect(x: midX, y: r.minY, width: r.width / 2, height: r.height))
        case 0x258C: ctx.fill(CGRect(x: r.minX, y: r.minY, width: r.width / 2, height: r.height))
        case 0x2580: ctx.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height / 2))
        case 0x2584: ctx.fill(CGRect(x: r.minX, y: midY, width: r.width, height: r.height / 2))
        case 0x2595: ctx.fill(CGRect(x: r.maxX - 2, y: r.minY, width: 2, height: r.height))
        case 0x258F: ctx.fill(CGRect(x: r.minX, y: r.minY, width: 2, height: r.height))
        case 0x2591, 0x2592, 0x2593:
            ctx.saveGState(); ctx.setAlpha(CGFloat(v - 0x2590) * 0.25); ctx.fill(r); ctx.restoreGState()
        case 0x2596: ctx.fill(CGRect(x: r.minX, y: midY, width: r.width / 2, height: r.height / 2))
        case 0x2597: ctx.fill(CGRect(x: midX, y: midY, width: r.width / 2, height: r.height / 2))
        case 0x259A, 0x259E:
            ctx.fill(CGRect(x: v == 0x259A ? r.minX : midX, y: r.minY, width: r.width / 2, height: r.height / 2))
            ctx.fill(CGRect(x: v == 0x259A ? midX : r.minX, y: midY, width: r.width / 2, height: r.height / 2))
        case 0x2500: hline(midY, r.minX, r.maxX)
        case 0x2501: hline(midY, r.minX, r.maxX, 3)
        case 0x2502: vline(midX, r.minY, r.maxY)
        case 0x256D, 0x256E, 0x2570, 0x256F:
            let right = v == 0x256D || v == 0x2570, down = v == 0x256D || v == 0x256E
            ctx.setLineWidth(1.6)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: right ? r.maxX : r.minX, y: midY))
            ctx.addQuadCurve(to: CGPoint(x: midX, y: down ? r.maxY : r.minY), control: CGPoint(x: midX, y: midY))
            ctx.strokePath()
        case 0x2550: hline(midY - d, r.minX, r.maxX); hline(midY + d, r.minX, r.maxX)
        case 0x2551: vline(midX - d, r.minY, r.maxY); vline(midX + d, r.minY, r.maxY)
        case 0x2554:  // ╔
            hline(midY - d, midX - d, r.maxX); hline(midY + d, midX + d, r.maxX)
            vline(midX - d, midY - d, r.maxY); vline(midX + d, midY + d, r.maxY)
        case 0x2557:  // ╗
            hline(midY - d, r.minX, midX + d); hline(midY + d, r.minX, midX - d)
            vline(midX + d, midY - d, r.maxY); vline(midX - d, midY + d, r.maxY)
        case 0x255A:  // ╚
            hline(midY + d, midX - d, r.maxX); hline(midY - d, midX + d, r.maxX)
            vline(midX - d, r.minY, midY + d); vline(midX + d, r.minY, midY - d)
        case 0x255D:  // ╝
            hline(midY + d, r.minX, midX + d); hline(midY - d, r.minX, midX - d)
            vline(midX + d, r.minY, midY + d); vline(midX - d, r.minY, midY - d)
        case 0x2801...0x28FF:
            let bits = Int(v - 0x2800)
            let order = [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2), (0, 3), (1, 3)]
            for (k, pos) in order.enumerated() where bits & (1 << k) != 0 {
                let cx = r.minX + (CGFloat(pos.0) + 0.5) * r.width / 2
                let cy = r.minY + (CGFloat(pos.1) + 0.5) * r.height / 4
                ctx.fillEllipse(in: CGRect(x: cx - 1.5, y: cy - 1.5, width: 3, height: 3))
            }
        default:
            return false
        }
        return true
    }
}
