import Foundation

struct RGB: Equatable {
    var r: UInt8
    var g: UInt8
    var b: UInt8
}

extension RGB {
    init(hex: UInt32) {
        self.init(r: UInt8((hex >> 16) & 0xFF), g: UInt8((hex >> 8) & 0xFF), b: UInt8(hex & 0xFF))
    }

    /// Components 0…255 (clamped).
    init(_ r: Double, _ g: Double, _ b: Double) {
        self.init(r: RGB.byte(r), g: RGB.byte(g), b: RGB.byte(b))
    }

    static func byte(_ v: Double) -> UInt8 { UInt8(max(0, min(255, v.rounded()))) }

    func mix(_ o: RGB, _ t: Double) -> RGB {
        let t = max(0, min(1, t))
        return RGB(Double(r) + (Double(o.r) - Double(r)) * t,
                   Double(g) + (Double(o.g) - Double(g)) * t,
                   Double(b) + (Double(o.b) - Double(b)) * t)
    }

    func scaled(_ k: Double) -> RGB { RGB(Double(r) * k, Double(g) * k, Double(b) * k) }

    static let white = RGB(r: 255, g: 255, b: 255)
}

enum Attr {
    static let bold: UInt8 = 1
    static let italic: UInt8 = 2
    static let underline: UInt8 = 4
    static let wide: UInt8 = 0x80      // first half of a double-width character
}

struct Cell: Equatable {
    var ch: UInt32          // Unicode scalar; 0 = second half of a wide character
    var fg: RGB
    var bg: RGB
    var attr: UInt8
}

/// A grid of colored cells, drawn into every frame and then diffed onto the terminal.
final class Canvas {
    private(set) var w = 0
    private(set) var h = 0
    var cells: [Cell] = []
    private var base: [RGB] = []

    /// Resizes and repaints the background: a soft dark vignette, lighter behind the middle.
    func resize(_ w: Int, _ h: Int) {
        self.w = w
        self.h = h
        base = []
        base.reserveCapacity(w * h)
        let cx = Double(w) / 2, cy = Double(h) * 0.42
        for y in 0..<h {
            for x in 0..<w {
                let dx = (Double(x) - cx) / (Double(w) * 0.62)
                let dy = (Double(y) - cy) / (Double(h) * 0.8)
                let d = min(1, (dx * dx + dy * dy).squareRoot())
                // Banded so neighbouring cells share a color: far fewer color codes per frame.
                let band = ((1 - d * d) * 12).rounded() / 12
                let color = Pal.bgEdge.mix(Pal.bgCenter, band)
                base.append(y % 2 == 1 ? color.scaled(0.72) : color)      // faint CRT scanlines
            }
        }
        cells = base.map { Cell(ch: 32, fg: Pal.text, bg: $0, attr: 0) }
    }

    func clear() {
        for i in 0..<cells.count { cells[i] = Cell(ch: 32, fg: Pal.text, bg: base[i], attr: 0) }
    }

    @inline(__always) func inside(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h }

    func put(_ x: Int, _ y: Int, _ ch: UInt32, _ fg: RGB, bg: RGB? = nil, attr: UInt8 = 0) {
        guard inside(x, y) else { return }
        let i = y * w + x
        // Overwriting half of a wide character: blank the other half.
        if cells[i].ch == 0, x > 0 { cells[i - 1].ch = 32; cells[i - 1].attr &= ~Attr.wide }
        if cells[i].attr & Attr.wide != 0, x + 1 < w { cells[i + 1].ch = 32 }
        let wide = attr & Attr.wide != 0 && x + 1 < w
        cells[i].ch = attr & Attr.wide != 0 && !wide ? 32 : ch
        cells[i].fg = fg
        if let bg { cells[i].bg = bg }
        cells[i].attr = wide ? attr : attr & ~Attr.wide
        if wide {
            let j = i + 1
            if cells[j].attr & Attr.wide != 0, x + 2 < w { cells[j + 1].ch = 32 }
            cells[j].ch = 0
            cells[j].attr = 0
            cells[j].fg = fg
            cells[j].bg = cells[i].bg
        }
    }

    /// Draws text; returns the columns used.
    @discardableResult
    func text(_ x: Int, _ y: Int, _ s: String, _ fg: RGB, bg: RGB? = nil, attr: UInt8 = 0, maxWidth: Int = .max) -> Int {
        var cx = x
        for ch in s {
            guard let scalar = ch.unicodeScalars.first, scalar.value >= 32 else { continue }
            let cw = Canvas.isWide(scalar.value) ? 2 : 1
            if cx - x + cw > maxWidth { break }
            put(cx, y, scalar.value, fg, bg: bg, attr: cw == 2 ? attr | Attr.wide : attr)
            cx += cw
        }
        return cx - x
    }

    /// Blends the cell background toward `color` (quantized so the frame diff stays small).
    func tint(_ x: Int, _ y: Int, _ color: RGB, _ amount: Double) {
        guard inside(x, y), amount > 0.02 else { return }
        let q = (min(1, amount) * 16).rounded() / 16
        let i = y * w + x
        cells[i].bg = cells[i].bg.mix(color, q)
    }

    static func width(_ s: String) -> Int {
        s.reduce(0) { sum, ch in sum + ((ch.unicodeScalars.first.map { isWide($0.value) } ?? false) ? 2 : 1) }
    }

    static func isWide(_ v: UInt32) -> Bool {
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F680...0x1F6FF, 0x1F900...0x1F9FF,
             0x1FA70...0x1FAFF, 0x20000...0x3FFFD:
            return true
        default:
            return false
        }
    }
}

// MARK: - Braille sub-cell drawing (2×4 dots per cell)

struct Braille {
    let w: Int
    let h: Int
    private var bits: [UInt8]
    private var acc: [SIMD4<Double>]
    private static let map: [[UInt8]] = [[0x01, 0x08], [0x02, 0x10], [0x04, 0x20], [0x40, 0x80]]

    init(w: Int, h: Int) {
        self.w = max(0, w)
        self.h = max(0, h)
        bits = [UInt8](repeating: 0, count: self.w * self.h)
        acc = [SIMD4<Double>](repeating: .zero, count: self.w * self.h)
    }

    var dotsWide: Int { w * 2 }
    var dotsHigh: Int { h * 4 }

    mutating func dot(_ px: Int, _ py: Int, _ c: RGB, _ k: Double = 1) {
        guard px >= 0, py >= 0, px < w * 2, py < h * 4 else { return }
        let i = (py / 4) * w + px / 2
        bits[i] |= Braille.map[py % 4][px % 2]
        acc[i] += SIMD4(Double(c.r) * k, Double(c.g) * k, Double(c.b) * k, 1)
    }

    func blit(_ canvas: Canvas, _ x0: Int, _ y0: Int) {
        for cy in 0..<h {
            for cx in 0..<w {
                let i = cy * w + cx
                guard bits[i] != 0 else { continue }
                let a = acc[i]
                var color = RGB(a.x / a.w, a.y / a.w, a.z / a.w)
                let overlap = a.w / Double(bits[i].nonzeroBitCount)
                if overlap > 1.2 { color = color.mix(.white, min(0.35, (overlap - 1) * 0.12)) }
                canvas.put(x0 + cx, y0 + cy, 0x2800 + UInt32(bits[i]), color)
            }
        }
    }
}

// MARK: - Diff renderer

/// Sends only the cells that changed since the last frame, in one write, inside a synchronized update.
final class Renderer {
    private var front: [Cell] = []
    private var fw = 0
    private var fh = 0
    private static let numbers: [[UInt8]] = (0...255).map { Array(String($0).utf8) }

    func present(_ c: Canvas, full forced: Bool = false) -> [UInt8] {
        let full = forced || fw != c.w || fh != c.h || front.count != c.cells.count
        var out: [UInt8] = []
        out.reserveCapacity(full ? 256_000 : 24_000)
        out += [0x1B, 0x5B, 0x3F, 0x32, 0x30, 0x32, 0x36, 0x68]          // ESC[?2026h
        if full { out += Array("\u{1B}[0m\u{1B}[2J".utf8) }
        var fg: RGB?
        var bg: RGB?
        var attr: UInt8 = 0xFF
        var cx = -1, cy = -1
        var wrote = false
        let w = c.w
        for y in 0..<c.h {
            var x = 0
            while x < w {
                let i = y * w + x
                let cell = c.cells[i]
                if cell.ch == 0 { x += 1; continue }
                let span = cell.attr & Attr.wide != 0 && x + 1 < w ? 2 : 1
                // Skip cells that are unchanged or only a shade off (slow gradients): `front` keeps
                // what's actually on screen, so tiny drifts add up and get sent once they're visible.
                if !full && Self.same(front[i], cell) && (span == 1 || Self.same(front[i + 1], c.cells[i + 1])) {
                    x += span
                    continue
                }
                if !full {
                    front[i] = cell
                    if span == 2 { front[i + 1] = c.cells[i + 1] }
                }
                if cx != x || cy != y {
                    out += [0x1B, 0x5B]
                    Self.number(y + 1, &out)
                    out.append(0x3B)
                    Self.number(x + 1, &out)
                    out.append(0x48)
                }
                let a = cell.attr & 0x7F
                if a != attr {
                    out += [0x1B, 0x5B, 0x30]
                    if a & Attr.bold != 0 { out += [0x3B, 0x31] }
                    if a & Attr.italic != 0 { out += [0x3B, 0x33] }
                    if a & Attr.underline != 0 { out += [0x3B, 0x34] }
                    out.append(0x6D)
                    attr = a
                    fg = nil
                    bg = nil
                }
                if fg != cell.fg {
                    out += [0x1B, 0x5B, 0x33, 0x38, 0x3B, 0x32, 0x3B]
                    out += Self.numbers[Int(cell.fg.r)]; out.append(0x3B)
                    out += Self.numbers[Int(cell.fg.g)]; out.append(0x3B)
                    out += Self.numbers[Int(cell.fg.b)]; out.append(0x6D)
                    fg = cell.fg
                }
                if bg != cell.bg {
                    out += [0x1B, 0x5B, 0x34, 0x38, 0x3B, 0x32, 0x3B]
                    out += Self.numbers[Int(cell.bg.r)]; out.append(0x3B)
                    out += Self.numbers[Int(cell.bg.g)]; out.append(0x3B)
                    out += Self.numbers[Int(cell.bg.b)]; out.append(0x6D)
                    bg = cell.bg
                }
                Self.utf8(cell.ch, &out)
                wrote = true
                x += span
                cx = x
                cy = y
            }
        }
        if full { front = c.cells }
        fw = c.w
        fh = c.h
        if !wrote && !full { return [] }
        out += [0x1B, 0x5B, 0x3F, 0x32, 0x30, 0x32, 0x36, 0x6C]          // ESC[?2026l
        return out
    }

    @inline(__always) private static func same(_ a: Cell, _ b: Cell) -> Bool {
        a.ch == b.ch && a.attr == b.attr && close(a.fg, b.fg, 5) && close(a.bg, b.bg, 2)
    }

    @inline(__always) private static func close(_ a: RGB, _ b: RGB, _ tolerance: Int) -> Bool {
        abs(Int(a.r) - Int(b.r)) <= tolerance && abs(Int(a.g) - Int(b.g)) <= tolerance && abs(Int(a.b) - Int(b.b)) <= tolerance
    }

    @inline(__always) private static func number(_ n: Int, _ out: inout [UInt8]) {
        if n < 256 { out += numbers[n] } else { out += Array(String(n).utf8) }
    }

    @inline(__always) private static func utf8(_ v: UInt32, _ out: inout [UInt8]) {
        if v < 0x80 {
            out.append(UInt8(v))
        } else if v < 0x800 {
            out.append(UInt8(0xC0 | (v >> 6)))
            out.append(UInt8(0x80 | (v & 0x3F)))
        } else if v < 0x10000 {
            out.append(UInt8(0xE0 | (v >> 12)))
            out.append(UInt8(0x80 | ((v >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (v & 0x3F)))
        } else {
            out.append(UInt8(0xF0 | (v >> 18)))
            out.append(UInt8(0x80 | ((v >> 12) & 0x3F)))
            out.append(UInt8(0x80 | ((v >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (v & 0x3F)))
        }
    }
}
