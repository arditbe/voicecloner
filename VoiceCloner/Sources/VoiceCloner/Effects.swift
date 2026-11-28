import SwiftUI

private func circle(_ c: CGPoint, _ r: CGFloat) -> Path {
    Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
}

// MARK: - Voice orb

/// The glass orb, with the live voice drawn inside it.
///
/// The voice isn't drawn as a waveform or bars. Each sample is plotted against the samples a
/// couple of milliseconds later, in three dimensions (a delay embedding), which turns every
/// pitch period into a loop. Vowels, pitch and rasp each make a different knot of light, and
/// the knot turns slowly in space. It's triggered on rising zero crossings, like an
/// oscilloscope, so a held note stands still instead of flickering.
struct VoiceOrb: View {
    var level: Double
    var colors: [Color]
    var scope: ScopeBuffer?
    var active = true
    /// Show the voice at full strength straight away (for still images like the app icon).
    var instant = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var gain = Gain()

    /// Slow automatic gain, so quiet and loud voices both fill the orb.
    final class Gain {
        var peak: Float = 0.05
        var shown: Double = 0
    }

    var body: some View {
        TimelineView(.animation(paused: reduceMotion && scope == nil)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                draw(&ctx, size: size, t: reduceMotion ? 0 : t, voice: scope?.latest(3200))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, t: Double, voice: (samples: [Float], rate: Double)?) {
        let palette = colors.isEmpty ? Theme.siri : colors
        let n = palette.count
        let lv = max(0, min(1, level))
        let side = min(size.width, size.height)
        let r = side * 0.36 * (1 + lv * 0.08 + 0.012 * sin(t * 1.7))
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let speed = active ? 1.0 : 0.5

        let target = smoothstep(0.035, 0.28, lv)
        gain.shown = instant ? target : gain.shown + (target - gain.shown) * 0.18
        let knotStrength = voice == nil ? 0 : gain.shown

        // Halo behind the sphere.
        ctx.drawLayer { g in
            g.addFilter(.blur(radius: side * 0.08))
            g.blendMode = .plusLighter
            for i in 0..<n {
                let a = t * (0.32 + 0.11 * Double(i)) * speed + Double(i) * 2 * .pi / Double(n)
                let off = CGPoint(x: cos(a) * r * 0.22, y: sin(a * 1.27) * r * 0.22)
                let rr = r * (1.02 + 0.2 * lv + 0.05 * sin(t * 2.1 + Double(i)))
                let p = CGPoint(x: c.x + off.x, y: c.y + off.y)
                g.fill(circle(p, rr), with: .radialGradient(
                    Gradient(colors: [palette[i].opacity(0.32 + 0.36 * lv), palette[i].opacity(0)]),
                    center: p, startRadius: 0, endRadius: rr))
            }
        }

        let sphere = circle(c, r)
        ctx.drawLayer { g in
            g.clip(to: sphere)
            g.fill(sphere, with: .color(Color(hex: 0x07060F)))
            // Colored light swirling inside; it steps back while the voice is drawn.
            g.drawLayer { inner in
                inner.addFilter(.blur(radius: r * 0.2))
                inner.blendMode = .plusLighter
                inner.opacity = 1 - 0.55 * knotStrength
                for i in 0..<n {
                    let fi = Double(i)
                    let a = t * (0.55 + 0.19 * fi) * speed + fi * 1.7
                    let b = t * (0.43 + 0.16 * fi) * speed + fi * 0.9
                    let dist = r * (0.36 + 0.18 * lv)
                    let p = CGPoint(x: c.x + cos(a) * dist, y: c.y + sin(b) * dist)
                    let br = r * (0.6 + 0.16 * sin(t * 1.3 + fi) + 0.2 * lv)
                    inner.fill(circle(p, br), with: .radialGradient(
                        Gradient(colors: [palette[i].opacity(0.95), palette[i].opacity(0)]),
                        center: p, startRadius: 0, endRadius: br))
                }
                inner.fill(circle(c, r * (0.42 + 0.2 * lv)), with: .radialGradient(
                    Gradient(colors: [Color.white.opacity(0.1 + 0.3 * lv * (1 - knotStrength)), .clear]),
                    center: c, startRadius: 0, endRadius: r * (0.42 + 0.2 * lv)))
            }
            if knotStrength > 0.01, let voice {
                drawKnot(&g, voice: voice, center: c, radius: r, t: t, strength: knotStrength, palette: palette)
            }
            // Glass highlight and a little shade at the bottom.
            let hl = CGRect(x: c.x - r * 0.62, y: c.y - r * 0.9, width: r * 1.24, height: r * 0.8)
            g.fill(Path(ellipseIn: hl), with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.2), .clear]),
                startPoint: CGPoint(x: hl.midX, y: hl.minY), endPoint: CGPoint(x: hl.midX, y: hl.maxY)))
            g.fill(sphere, with: .radialGradient(
                Gradient(colors: [.clear, .clear, Color.black.opacity(0.35)]),
                center: CGPoint(x: c.x, y: c.y - r * 0.15), startRadius: 0, endRadius: r * 1.1))
        }

        ctx.stroke(sphere, with: .linearGradient(
            Gradient(colors: [Color.white.opacity(0.5), Color.white.opacity(0.04), palette[0].opacity(0.55)]),
            startPoint: CGPoint(x: c.x, y: c.y - r), endPoint: CGPoint(x: c.x, y: c.y + r)),
            lineWidth: max(1, r * 0.012))
    }

    private func drawKnot(_ g: inout GraphicsContext, voice: (samples: [Float], rate: Double), center c: CGPoint,
                          radius r: CGFloat, t: Double, strength: Double, palette: [Color]) {
        let rate = max(8_000, voice.rate)
        // A gentle low-pass keeps the fundamental and first formant, which give round loops.
        var s = voice.samples
        let alpha = Float(1 - exp(-2 * .pi * 1400 / rate))
        var y: Float = 0
        for i in s.indices { y += alpha * (s[i] - y); s[i] = y }
        let tau = max(3, Int(rate * 0.0024))                 // a quarter or so of a typical pitch period
        let window = min(s.count - 2 * tau - 2, Int(rate * 0.024))
        guard window > 64 else { return }
        let searchEnd = s.count - window - 2 * tau - 1
        let searchStart = max(0, searchEnd - Int(rate * 0.014))
        var start = searchStart
        var steepest: Float = 0
        for i in searchStart..<max(searchStart, searchEnd) where s[i] <= 0 && s[i + 1] > 0 {
            let slope = s[i + 1] - s[i]
            if slope > steepest { steepest = slope; start = i }
        }
        var peak: Float = 0
        for i in start..<(start + window + 2 * tau) { peak = max(peak, abs(s[i])) }
        gain.peak = max(peak, gain.peak * 0.94, 0.012)
        let norm = Double(1 / gain.peak)

        // Slow tumble in 3D, then a gentle perspective.
        let yaw = t * 0.42, pitch = 0.55 * sin(t * 0.27) + 0.35
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        let step = max(1, window / 520)
        var points: [CGPoint] = []
        points.reserveCapacity(window / step + 1)
        for i in stride(from: start, to: start + window, by: step) {
            let a = Double(s[i]) * norm, b = Double(s[i + tau]) * norm, d = Double(s[i + 2 * tau]) * norm
            let x1 = a * cy + d * sy
            let z1 = -a * sy + d * cy
            let y2 = b * cp - z1 * sp
            let z2 = b * sp + z1 * cp
            let scale = r * 0.74 / (1.35 - 0.3 * z2)
            points.append(CGPoint(x: c.x + x1 * scale, y: c.y - y2 * scale))
        }
        guard points.count > 8 else { return }

        let runs = palette.count
        let runLength = points.count / runs
        g.drawLayer { glow in
            glow.addFilter(.blur(radius: r * 0.035))
            glow.blendMode = .plusLighter
            glow.opacity = 0.85 * strength
            for k in 0..<runs {
                glow.stroke(path(points, from: k * runLength, to: k == runs - 1 ? points.count : (k + 1) * runLength + 1),
                            with: .color(palette[k]), style: StrokeStyle(lineWidth: r * 0.03, lineCap: .round, lineJoin: .round))
            }
        }
        g.drawLayer { line in
            line.blendMode = .plusLighter
            line.opacity = strength
            for k in 0..<runs {
                let run = path(points, from: k * runLength, to: k == runs - 1 ? points.count : (k + 1) * runLength + 1)
                line.stroke(run, with: .color(palette[k]),
                            style: StrokeStyle(lineWidth: max(1.2, r * 0.011), lineCap: .round, lineJoin: .round))
                line.stroke(run, with: .color(.white.opacity(0.45)),
                            style: StrokeStyle(lineWidth: max(0.6, r * 0.005), lineCap: .round, lineJoin: .round))
            }
        }
    }

    private func path(_ points: [CGPoint], from: Int, to: Int) -> Path {
        var p = Path()
        guard from < min(to, points.count) else { return p }
        p.move(to: points[from])
        for i in (from + 1)..<min(to, points.count) { p.addLine(to: points[i]) }
        return p
    }

    private func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let u = max(0, min(1, (x - a) / (b - a)))
        return u * u * (3 - 2 * u)
    }
}

// MARK: - Success badge

struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.27, y: rect.minY + rect.height * 0.53))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.44, y: rect.minY + rect.height * 0.7))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.75, y: rect.minY + rect.height * 0.35))
        return p
    }
}

struct SuccessBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var colors: [Color]
    var size: CGFloat = 120
    @State private var shown = false

    var body: some View {
        let palette = colors.isEmpty ? Theme.siri : colors
        ZStack {
            Circle().fill(Color.black.opacity(0.35))
            Circle()
                .trim(from: 0, to: shown ? 1 : 0)
                .stroke(AngularGradient(colors: palette + [palette[0]], center: .center),
                        style: StrokeStyle(lineWidth: size * 0.05, lineCap: .round))
                .rotationEffect(.degrees(-90))
            CheckShape()
                .trim(from: 0, to: shown ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: size * 0.065, lineCap: .round, lineJoin: .round))
                .padding(size * 0.08)
        }
        .frame(width: size, height: size)
        .shadow(color: palette[0].opacity(0.9), radius: 18)
        .scaleEffect(shown ? 1 : 0.7)
        .onAppear { withAnimation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.7)) { shown = true } }
    }
}
