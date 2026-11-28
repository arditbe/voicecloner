import AppKit
import Foundation
import SwiftUI

/// Green phosphor on black. Cyan is your alter's voice; amber and red are for warnings and errors.
enum Pal {
    static let bgCenter = RGB(hex: 0x08140C)
    static let bgEdge = RGB(hex: 0x020604)
    static let text = RGB(hex: 0xD4FFDD)
    static let hi = RGB(hex: 0x3DFF7F)
    static let mid = RGB(hex: 0x26C462)
    static let dim = RGB(hex: 0x1F914C)
    static let faint = RGB(hex: 0x166236)
    static let ghost = RGB(hex: 0x0C2F19)
    static let ink = RGB(hex: 0x020604)
    static let green = RGB(hex: 0x3DFF7F)
    static let red = RGB(hex: 0xFF4D4D)
    static let amber = RGB(hex: 0xFFB020)
    static let cyan = RGB(hex: 0x62F6FF)
    static let siri: [RGB] = [RGB(hex: 0x3DFF7F), RGB(hex: 0x9DFFB8), RGB(hex: 0x26C462), RGB(hex: 0x62F6FF)]
}

/// RGB versions of the SwiftUI colors in Catalog.swift.
@MainActor
enum StyleColors {
    private static var cache: [String: [RGB]] = [:]

    static func of(_ style: VoiceStyle) -> [RGB] { lookup("style." + style.id, style.colors) }
    static func of(_ step: EnrollStep) -> [RGB] { lookup("step." + step.kind, step.colors) }

    private static func lookup(_ key: String, _ colors: [Color]) -> [RGB] {
        if let hit = cache[key] { return hit }
        let rgb = colors.map { color -> RGB in
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
            return RGB(Double(ns.redComponent) * 255, Double(ns.greenComponent) * 255, Double(ns.blueComponent) * 255)
        }
        let value = rgb.isEmpty ? Pal.siri : rgb
        cache[key] = value
        return value
    }
}

// MARK: - Math helpers

func clamp01(_ v: Double) -> Double { max(0, min(1, v)) }

func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = clamp01((x - a) / (b - a))
    return t * t * (3 - 2 * t)
}

/// Deterministic pseudo-random number in 0…1.
func hash01(_ a: Int, _ b: Int = 0, _ c: Int = 0) -> Double {
    var h = UInt64(bitPattern: Int64(a)) &* 0x9E37_79B9_7F4A_7C15
    h ^= UInt64(bitPattern: Int64(b)) &* 0xC2B2_AE3D_27D4_EB4F
    h ^= UInt64(bitPattern: Int64(c)) &* 0x1656_67B1_9E37_79F9
    h ^= h >> 29
    h &*= 0xBF58_476D_1CE4_E5B9
    h ^= h >> 32
    return Double(h & 0xFF_FFFF) / Double(0xFF_FFFF)
}

/// Smooth value noise in 0…1.
func smoothNoise(_ t: Double, seed: Int = 0) -> Double {
    let i = Int(floor(t))
    let f = t - floor(t)
    let u = f * f * (3 - 2 * f)
    return hash01(i, seed) * (1 - u) + hash01(i + 1, seed) * u
}

/// Looping gradient through `colors`.
func cyclic(_ colors: [RGB], _ t: Double) -> RGB {
    guard !colors.isEmpty else { return Pal.text }
    var u = t.truncatingRemainder(dividingBy: 1)
    if u < 0 { u += 1 }
    let f = u * Double(colors.count)
    let i = Int(f) % colors.count
    return colors[i].mix(colors[(i + 1) % colors.count], f - floor(f))
}

private let spinnerFrames: [String] = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
func spinner(_ t: Double) -> String { spinnerFrames[Int(t * 12) % spinnerFrames.count] }

// MARK: - Rich text

typealias Seg = (text: String, color: RGB, attr: UInt8)

func segsWidth(_ segs: [Seg]) -> Int { segs.reduce(0) { $0 + Canvas.width($1.text) } }

/// Cuts segments to fit `width` columns, ending with "…" when cut.
func fit(_ segs: [Seg], _ width: Int) -> [Seg] {
    guard segsWidth(segs) > width, width > 1 else { return segs }
    var out: [Seg] = []
    var used = 0
    for s in segs {
        let w = Canvas.width(s.text)
        if used + w <= width - 1 { out.append(s); used += w; continue }
        var piece = ""
        for ch in s.text {
            let cw = Canvas.width(String(ch))
            if used + cw > width - 1 { break }
            piece.append(ch)
            used += cw
        }
        out.append((piece + "…", s.color, s.attr))
        break
    }
    return out
}

@discardableResult
func drawSegs(_ c: Canvas, x: Int, y: Int, _ segs: [Seg]) -> Int {
    var cx = x
    for s in segs { cx += c.text(cx, y, s.text, s.color, attr: s.attr) }
    return cx - x
}

func drawCentered(_ c: Canvas, y: Int, _ segs: [Seg], maxWidth: Int? = nil) {
    let fitted = fit(segs, maxWidth ?? (c.w - 4))
    drawSegs(c, x: max(0, (c.w - segsWidth(fitted)) / 2), y: y, fitted)
}

/// Word wrap (keeps explicit line breaks).
func wrap(_ text: String, _ width: Int) -> [String] {
    let width = max(4, width)
    var lines: [String] = []
    for para in text.split(separator: "\n", omittingEmptySubsequences: false) {
        var line = ""
        for word in para.split(separator: " ", omittingEmptySubsequences: true) {
            let w = String(word)
            if line.isEmpty {
                line = w
            } else if Canvas.width(line) + 1 + Canvas.width(w) <= width {
                line += " " + w
            } else {
                lines.append(line)
                line = w
            }
            while Canvas.width(line) > width {
                lines.append(String(line.prefix(width)))
                line = String(line.dropFirst(width))
            }
        }
        lines.append(line)
    }
    return lines
}

// MARK: - Logo

enum Logo {
    private static let glyphs: [[String]] = [
        [" █████╗ ", "██╔══██╗", "███████║", "██╔══██║", "██║  ██║", "╚═╝  ╚═╝"],          // A
        ["██╗     ", "██║     ", "██║     ", "██║     ", "███████╗", "╚══════╝"],          // L
        ["████████╗", "╚══██╔══╝", "   ██║   ", "   ██║   ", "   ██║   ", "   ╚═╝   "],    // T
        ["███████╗", "██╔════╝", "█████╗  ", "██╔══╝  ", "███████╗", "╚══════╝"],          // E
        ["██████╗ ", "██╔══██╗", "██████╔╝", "██╔══██╗", "██║  ██║", "╚═╝  ╚═╝"],          // R
    ]
    static let rows: [[UInt32]] = (0..<6).map { r in
        glyphs.map { $0[r] }.joined(separator: " ").unicodeScalars.map(\.value)
    }
    static let width = rows[0].count
    static let height = 6
    private static let scramble: [UInt32] = [0x2591, 0x2592, 0x2593, 0x2588, 0x259A, 0x259E, 0x2596, 0x2597, 0x2580, 0x2584]

    /// The big gradient logo. `intro` (seconds) drives the decode-in animation; a light sweep passes every few seconds.
    static func draw(_ c: Canvas, x: Int, y: Int, time t: Double, intro: Double, colors: [RGB], glitch: Double = 0) {
        let W = Double(width)
        let tick = Int(t * 20)
        let sweep = t.truncatingRemainder(dividingBy: 5.5) / 5.5 * (W + 40) - 20
        for (r, row) in rows.enumerated() {
            for (col, ch) in row.enumerated() where ch != 32 {
                let solid = ch == 0x2588
                let reveal = 0.25 + Double(col) / W * 0.95 + Double(r) * 0.035
                if intro < reveal - 0.45 { continue }
                var color = cyclic(colors, Double(col) / (W * 1.7) - t * 0.06 + Double(r) * 0.015)
                if !solid { color = color.scaled(0.42) }
                var glyph = ch
                if intro < reveal {
                    glyph = scramble[Int(hash01(col, r, Int(t * 24)) * Double(scramble.count)) % scramble.count]
                    color = color.scaled(0.5)
                } else if intro < reveal + 0.4 {
                    color = color.mix(.white, 1 - (intro - reveal) / 0.4)
                }
                let d = Double(col) - sweep - Double(r) * 1.4
                if abs(d) < 5 { color = color.mix(.white, (1 - abs(d) / 5) * (solid ? 0.6 : 0.3)) }
                var shift = 0
                if glitch > 0 {
                    if hash01(r, tick, 3) < glitch * 0.45 { shift = hash01(r, tick, 4) < 0.5 ? -2 : 2 }
                    if hash01(col, r, tick) < glitch * 0.12 {
                        glyph = scramble[Int(hash01(col, r, tick + 1) * Double(scramble.count)) % scramble.count]
                        color = Pal.cyan
                    }
                }
                c.put(x + col + shift, y + r, glyph, color)
            }
        }
    }

    /// Two-row version for panels.
    static let mini = ["▄▀█ █   ▀█▀ █▀▀ █▀█", "█▀█ █▄▄  █  ██▄ █▀▄"].map { Array($0.unicodeScalars.map(\.value)) }

    static func drawMini(_ c: Canvas, x: Int, y: Int, time t: Double, glitch: Double = 0) {
        let tick = Int(t * 20)
        for (r, row) in mini.enumerated() {
            let shift = glitch > 0 && hash01(r, tick, 5) < glitch * 0.5 ? (hash01(r, tick, 6) < 0.5 ? -1 : 1) : 0
            for (col, ch) in row.enumerated() where ch != 32 {
                var color = Pal.hi.mix(Pal.text, 0.25 + 0.25 * sin(t * 2 + Double(col) * 0.3))
                var glyph = ch
                if glitch > 0 && hash01(col, r, tick) < glitch * 0.15 { glyph = scramble[col % scramble.count]; color = Pal.cyan }
                c.put(x + col + shift, y + r, glyph, color, attr: Attr.bold)
            }
        }
    }

    static func drawSmall(_ c: Canvas, x: Int, y: Int, time t: Double, colors: [RGB]) {
        for (i, ch) in "A L T E R".unicodeScalars.enumerated() where ch != " " {
            c.put(x + i, y, ch.value, cyclic(colors, Double(i) / 14 - t * 0.07), attr: Attr.bold)
        }
    }
}

// MARK: - Siri wave

/// Overlapping sine waves with Siri's bell-shaped attenuation, drawn in braille, with a soft glow behind.
/// `reveal` (0…1) draws the line out from the middle.
func drawWave(_ c: Canvas, x: Int, y: Int, w: Int, h: Int, colors: [RGB], level: Double,
              phases: [Double], glow: Double, reveal: Double = 1) {
    guard w > 4, h > 0 else { return }
    var br = Braille(w: w, h: h)
    let W = br.dotsWide, H = br.dotsHigh
    let mid = Double(H - 1) / 2
    let maxAmp = Double(H) / 2 - 1
    let freqs = [1.35, 2.15, 2.9, 1.1]
    let amps = [1.0, 0.72, 0.5, 0.86]
    var envelope = [Double](repeating: 0, count: W)
    let lvl = pow(clamp01(level), 0.8)
    for (i, color) in colors.prefix(4).enumerated() {
        let wobble = 0.72 + 0.28 * sin(phases[i % phases.count] * 0.37 + Double(i) * 2.1)
        let a = maxAmp * lvl * amps[i] * wobble
        var prev: Double?
        for px in 0..<W {
            let u = Double(px) / Double(W - 1)
            if abs(u - 0.5) > reveal / 2 { prev = nil; continue }
            let xx = u * 4 - 2
            let att = pow(2 / (2 + pow(xx, 4)), 2)
            let dy = a * att * sin(2 * .pi * freqs[i] * u + phases[i % phases.count])
            let yy = mid + dy
            envelope[px] = max(envelope[px], abs(dy))
            let from = prev ?? yy
            let lo = Int(min(from, yy).rounded()), hi = Int(max(from, yy).rounded())
            let k = 0.22 + 0.78 * att
            for py in lo...hi { br.dot(px, py, color, k) }
            prev = yy
        }
    }
    if glow > 0 {
        for cx in 0..<w {
            let u = Double(cx) / Double(max(1, w - 1))
            if abs(u - 0.5) > reveal / 2 { continue }
            let env = max(envelope[cx * 2], envelope[min(cx * 2 + 1, W - 1)]) / 4
            let color = cyclic(colors, u * 0.9 + 0.05)
            let att = pow(2 / (2 + pow(u * 4 - 2, 4)), 2)
            for cy in 0..<h {
                let dist = abs(Double(cy) + 0.5 - Double(h) / 2)
                let reach = env + 1.0
                let falloff = clamp01((reach - dist) / reach)
                let strength = clamp01(0.12 + env / 2.2)
                c.tint(x + cx, y + cy, color, glow * falloff * falloff * strength * (0.15 + 0.85 * att))
            }
        }
    }
    br.blit(c, x, y)
}

/// A scrolling, mirrored amplitude trace: the newest sample on the right.
func drawVoiceprint(_ c: Canvas, x: Int, y: Int, w: Int, h: Int, history: [Double], colors: [RGB], reveal: Double = 1) {
    guard w > 4, h > 0 else { return }
    var br = Braille(w: w, h: h)
    let W = br.dotsWide, H = br.dotsHigh
    let mid = Double(H - 1) / 2
    let n = min(history.count, W)
    for i in 0..<n {
        let px = W - n + i
        let u = Double(px) / Double(W - 1)
        if abs(u - 0.5) > reveal / 2 { continue }
        let v = clamp01(history[history.count - n + i])
        let amp = max(0.4, v * (Double(H) / 2 - 0.3))
        let fade = 0.25 + 0.75 * u
        let color = cyclic(colors, u * 0.85 + 0.1)
        for py in Int((mid - amp).rounded())...Int((mid + amp).rounded()) { br.dot(px, py, color, fade) }
    }
    br.blit(c, x, y)
}

// MARK: - Stars

/// A few faint drifting sparkles behind everything.
struct Starfield {
    private struct Star { var x: Double; var y: Double; var speed: Double; var phase: Double; var hue: Double }
    private var stars: [Star] = []
    private var size = (w: 0, h: 0)

    mutating func update(w: Int, h: Int, dt: Double) {
        if size.w != w || size.h != h {
            size = (w, h)
            let count = max(10, w * h / 150)
            stars = (0..<count).map { i in
                Star(x: hash01(i, 1) * Double(w), y: hash01(i, 2) * Double(h), speed: 0.12 + hash01(i, 3) * 0.45,
                     phase: hash01(i, 4) * 6.283, hue: hash01(i, 5))
            }
        }
        for i in stars.indices {
            stars[i].y -= stars[i].speed * dt
            stars[i].x += sin(stars[i].phase + stars[i].y * 0.35) * dt * 0.25
            if stars[i].y < 0 {
                stars[i].y += Double(h)
                stars[i].x = Double.random(in: 0..<Double(max(1, w)))
            }
        }
    }

    func draw(_ c: Canvas, t: Double, colors: [RGB]) {
        for s in stars {
            let twinkle = 0.5 + 0.5 * sin(t * (1.1 + s.speed * 2.5) + s.phase)
            let brightness = 0.1 + 0.38 * twinkle * twinkle
            let glyph: UInt32 = twinkle > 0.9 ? 0x2022 : 0x00B7
            c.put(Int(s.x), Int(s.y), glyph, cyclic(colors, s.hue).scaled(brightness))
        }
    }
}

// MARK: - Widgets

/// A rounded box whose border is a slowly running gradient. `intensity` 0 = grey, 1 = full color.
func drawBox(_ c: Canvas, x: Int, y: Int, w: Int, h: Int, colors: [RGB], t: Double, intensity: Double) {
    guard w > 2, h > 2 else { return }
    let perimeter = Double(2 * (w + h))
    func color(_ p: Int) -> RGB { Pal.faint.mix(cyclic(colors, Double(p) / perimeter * 2 - t * 0.12), intensity) }
    for k in 0..<w {
        c.put(x + k, y, k == 0 ? 0x256D : k == w - 1 ? 0x256E : 0x2500, color(k))
        c.put(x + k, y + h - 1, k == 0 ? 0x2570 : k == w - 1 ? 0x256F : 0x2500, color(w + h + (w - 1 - k)))
    }
    for r in 1..<(h - 1) {
        c.put(x + w - 1, y + r, 0x2502, color(w + r))
        c.put(x, y + r, 0x2502, color(2 * w + h + (h - 1 - r)))
        for k in 1..<(w - 1) { c.put(x + k, y + r, 32, Pal.text) }
    }
}

/// A filled gradient pill with half-block caps. Returns its width.
@discardableResult
func drawPill(_ c: Canvas, x: Int, y: Int, label: String, colors: [RGB], t: Double, ink: RGB = Pal.ink) -> Int {
    let inner = Array(" " + label + " ")
    let n = inner.count
    func color(_ k: Int) -> RGB { cyclic(colors, Double(k) / Double(n + 2) * 0.7 - t * 0.12) }
    c.put(x, y, 0x2590, color(0))
    for (k, ch) in inner.enumerated() {
        c.put(x + 1 + k, y, ch.unicodeScalars.first!.value, ink, bg: color(k + 1), attr: Attr.bold)
    }
    c.put(x + 1 + n, y, 0x258C, color(n + 1))
    return n + 2
}

func pillWidth(_ label: String) -> Int { label.count + 4 }

/// A thin line with a bright spot sliding along it (indeterminate progress).
func drawShimmerBar(_ c: Canvas, y: Int, w: Int, colors: [RGB], t: Double) {
    let x0 = (c.w - w) / 2
    let pos = (t * 0.42).truncatingRemainder(dividingBy: 1) * Double(w + 20) - 10
    for k in 0..<w {
        let glow = max(0, 1 - abs(Double(k) - pos) / 8)
        let color = Pal.ghost.mix(cyclic(colors, Double(k) / Double(w) - t * 0.1), 0.18 + 0.82 * glow)
        c.put(x0 + k, y, 0x2501, color)
    }
}

func meterSegs(_ level: Double, _ colors: [RGB], count: Int = 12) -> [Seg] {
    (0..<count).map { k in
        let lit = Double(k) + 0.5 < clamp01(level) * Double(count)
        return ("▮", lit ? cyclic(colors, Double(k) / Double(count) * 0.8) : Pal.ghost, 0)
    }
}


// MARK: - Hacker visuals

/// Falling columns of hex and symbols. Heads are bright; trails fade out.
struct Rain {
    private struct Column { var y: Double; var speed: Double; var length: Int }
    private var columns: [Column] = []
    private var size = (w: 0, h: 0)
    private static let glyphs = Array("0123456789ABCDEF<>/\\|=+*#%$&@:;".unicodeScalars.map(\.value))

    mutating func update(w: Int, h: Int, dt: Double) {
        if size.w != w || size.h != h {
            size = (w, h)
            columns = (0..<max(0, w)).map { i in
                Column(y: -hash01(i, 9) * Double(h) * 1.5, speed: 5 + hash01(i, 11) * 14, length: 4 + Int(hash01(i, 13) * 12))
            }
        }
        for i in columns.indices {
            columns[i].y += columns[i].speed * dt
            if columns[i].y - Double(columns[i].length) > Double(h) {
                columns[i].y = -Double.random(in: 0...max(1, Double(h) / 2))
                columns[i].speed = 5 + Double.random(in: 0...14)
            }
        }
    }

    func draw(_ c: Canvas, x: Int, y: Int, t: Double, intensity: Double, color: RGB = Pal.hi, spacing: Int = 2) {
        for (i, column) in columns.enumerated() where i % spacing == 0 {
            let head = Int(column.y)
            for k in 0..<column.length {
                let row = head - k
                guard row >= 0, row < size.h else { continue }
                let glyph = Rain.glyphs[Int(hash01(i, row, Int(t * 9) + k) * Double(Rain.glyphs.count)) % Rain.glyphs.count]
                let fade = 1 - Double(k) / Double(column.length)
                let tint = k == 0 ? Pal.text : color.scaled(0.2 + 0.8 * fade)
                c.put(x + i, y + row, glyph, tint.scaled(intensity), attr: k == 0 ? Attr.bold : 0)
            }
        }
    }
}

/// An oscilloscope trace of real samples, in braille, triggered on a rising zero crossing so a held
/// sound stands still. `level` (0…1) scales it, so a quiet room draws a flat line, not amplified hiss.
func drawScope(_ c: Canvas, x: Int, y: Int, w: Int, h: Int, samples: [Float], rate: Double,
               level: Double, color: RGB, gain: inout Float) {
    guard w > 4, h > 0 else { return }
    // Graticule.
    for gy in 0..<h {
        for gx in 0..<w {
            let onX = gx % max(4, w / 10) == 0, onY = gy == h / 2
            if onX && onY { c.put(x + gx, y + gy, 0x253C, Pal.ghost) }
            else if onY { c.put(x + gx, y + gy, 0x2508, Pal.ghost) }
            else if onX && gy % 2 == 0 { c.put(x + gx, y + gy, 0x00B7, Pal.ghost) }
        }
    }
    var br = Braille(w: w, h: h)
    let W = br.dotsWide, H = br.dotsHigh
    let mid = Double(H - 1) / 2
    let span = min(samples.count / 2, Int(rate * 0.028))
    var points = [Int](repeating: Int(mid.rounded()), count: W)
    if span > 32 {
        var start = samples.count - span - 1
        let earliest = max(1, samples.count - span - Int(rate * 0.02))
        var i = samples.count - span - 1
        while i >= earliest {
            if samples[i - 1] <= 0 && samples[i] > 0 { start = i; break }
            i -= 1
        }
        var peak: Float = 0
        for j in start..<(start + span) { peak = max(peak, abs(samples[j])) }
        gain = max(peak, gain * 0.94, 0.01)
        let scale = min(1, level * 1.6) * (mid - 0.5) * 0.9
        for px in 0..<W {
            let v = Double(samples[start + px * span / W] / gain)
            points[px] = Int((mid - v * scale).rounded())
        }
    }
    var previous = points[0]
    for px in 0..<W {
        let p = points[px]
        for yy in min(previous, p)...max(previous, p) { br.dot(px, yy, color) }
        previous = p
    }
    // Phosphor glow under the trace.
    for cx in 0..<w {
        let row = Int(Double(points[min(W - 1, cx * 2)]) / 4)
        c.tint(x + cx, y + row, color, 0.04 + 0.12 * min(1, level * 1.5))
    }
    br.blit(c, x, y)
}
