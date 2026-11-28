import AppKit
import AVFoundation
import SwiftUI

// The app is a voice booth: warm charcoal felt, one backlit VU meter, a red tally light that
// only comes on while the mic is live, and the words you'll hear set in a serif.

enum Booth {
    static let felt = Color(hex: 0x272421)        // main room
    static let shelf = Color(hex: 0x1D1B19)       // side walls: voices, takes
    static let raised = Color(hex: 0x34302B)      // selected rows, fields
    static let rule = Color(hex: 0x3B3631)
    static let ink = Color(hex: 0xEDE7DB)
    static let dust = Color(hex: 0xA39A8C)
    static let faint = Color(hex: 0x6F675D)
    static let lamp = Color(hex: 0xF1E2B0)        // meter backlight, selection
    static let tally = Color(hex: 0xE2492F)       // recording
    static let good = Color(hex: 0xA9C98F)
}

extension Font {
    /// The words that get spoken: scripts, lines to read, voice names on the page.
    static func spoken(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

/// "Alter", set in the serif with a little tracking.
struct Wordmark: View {
    var size: CGFloat = 19
    var body: some View {
        Text("Alter")
            .font(.spoken(size, .semibold))
            .tracking(0.4)
            .foregroundStyle(Booth.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Buttons

struct BoothButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, stop }
    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: kind == .secondary ? .medium : .semibold))
            .padding(.horizontal, 16)
            .frame(minHeight: 32)
            .foregroundStyle(foreground)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill(configuration.isPressed)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(kind == .secondary ? Booth.rule : .clear, lineWidth: 1))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }

    private var foreground: Color {
        switch kind {
        case .primary: Booth.shelf
        case .stop: Color.white
        case .secondary: Booth.ink
        }
    }

    private func fill(_ pressed: Bool) -> Color {
        switch kind {
        case .primary: Booth.ink.opacity(pressed ? 0.8 : 1)
        case .stop: Booth.tally.opacity(pressed ? 0.8 : 1)
        case .secondary: pressed ? Booth.raised : Booth.felt.opacity(0.001)
        }
    }
}

extension ButtonStyle where Self == BoothButtonStyle {
    static var boothPrimary: BoothButtonStyle { BoothButtonStyle(kind: .primary) }
    static var boothSecondary: BoothButtonStyle { BoothButtonStyle(kind: .secondary) }
    static var boothStop: BoothButtonStyle { BoothButtonStyle(kind: .stop) }
}

/// Plain text button that brightens on hover.
struct TextLink: View {
    let title: String
    var symbol: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title)
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(hover ? Booth.ink : Booth.dust)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hover = $0 }
    }
}

// MARK: - Fields

struct BoothField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Booth.faint))
            .textFieldStyle(.plain)
            .font(.spoken(19))
            .foregroundStyle(Booth.ink)
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Booth.shelf))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(focused ? Booth.lamp.opacity(0.7) : Booth.rule, lineWidth: 1))
            .focused($focused)
            .onSubmit(onSubmit)
            .onAppear { focused = true }
    }
}

// MARK: - Indicator lamp

/// A small panel lamp: off, lit (ivory) or live (red, breathing).
struct Lamp: View {
    enum State { case off, lit, live, next }
    let state: State
    var size: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: state != .live || reduceMotion)) { timeline in
            let pulse = state == .live && !reduceMotion
                ? 0.6 + 0.4 * sin(timeline.date.timeIntervalSinceReferenceDate * 5) : 1
            ZStack {
                switch state {
                case .off:
                    Circle().fill(Booth.shelf).overlay(Circle().strokeBorder(Booth.rule, lineWidth: 1))
                case .next:
                    Circle().fill(Booth.shelf).overlay(Circle().strokeBorder(Booth.lamp.opacity(0.8), lineWidth: 1.2))
                case .lit:
                    Circle().fill(Booth.lamp).shadow(color: Booth.lamp.opacity(0.55), radius: size * 0.5)
                case .live:
                    Circle().fill(Booth.tally).opacity(pulse)
                        .shadow(color: Booth.tally.opacity(0.8 * pulse), radius: size * 0.7)
                }
            }
            .frame(width: size, height: size)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Flow layout

/// Lays children left to right and wraps, like words in a paragraph.
struct FlowLayout: Layout {
    var spacing: CGFloat = 16
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += line + lineSpacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += line + lineSpacing
                x = bounds.minX
                line = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

// MARK: - Microphone

/// Microphone menu plus the two warnings that matter for a clean clone.
struct MicrophoneControl: View {
    @Environment(AppModel.self) private var model
    var onChange: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "mic").font(.system(size: 12)).foregroundStyle(Booth.dust)
                Picker("Microphone", selection: Binding(
                    get: { model.mic.selectedUID },
                    set: { model.mic.selectedUID = $0; onChange() }
                )) {
                    ForEach(model.mic.devices) { device in
                        Text(device.name).tag(Optional(device.uid))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            if model.mic.running && model.mic.micMode != .standard {
                HStack(spacing: 6) {
                    Text("Mic Mode isn’t Standard, so the recording will sound processed.")
                        .foregroundStyle(Booth.lamp)
                    Button("Change") { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
                        .buttonStyle(.link)
                }
                .font(.system(size: 12))
            }
            if model.mic.selectedDevice?.bluetooth == true {
                Text("Bluetooth headsets record in call quality. The Mac’s own microphone gives a clearer voice.")
                    .font(.system(size: 12))
                    .foregroundStyle(Booth.dust)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The note every screen ends with.
struct PrivacyNote: View {
    var body: some View {
        Label("Recordings and voices stay on this Mac", systemImage: "lock")
            .font(.system(size: 11.5))
            .foregroundStyle(Booth.faint)
    }
}
