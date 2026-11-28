import SwiftUI
import UniformTypeIdentifiers

extension VoiceStyle {
    /// The delivery as a script direction: "(furious)".
    func direction(melody: String, bpm: Int) -> String {
        switch id {
        case "natural": "as yourself"
        case "happy": "happily"
        case "angry": "furious"
        case "sad": "sadly"
        case "excited": "excited"
        case "scared": "scared"
        case "calm": "calmly"
        case "surprised": "surprised"
        case "sinister": "menacing"
        case "flirty": "flirting"
        case "sarcastic": "sarcastic"
        case "sing": "singing, to the \(melody.lowercased()) melody"
        case "rap": "rapping, \(bpm) bpm"
        case "whisper": "whispering"
        case "robot": "as a robot"
        default: label.lowercased()
        }
    }

    /// What the main button does for this delivery.
    var verb: String {
        switch id {
        case "sing": "Sing"
        case "rap": "Rap"
        case "whisper": "Whisper"
        default: "Speak"
        }
    }
}

struct StudioView: View {
    @Environment(AppModel.self) private var model
    @State private var recordingsVisible = false

    var body: some View {
        HStack(spacing: 0) {
            VoiceShelf(showRecordings: { recordingsVisible = true })
                .frame(width: 212)
                .background(Booth.shelf)
            ScriptDesk(showRecordings: { recordingsVisible = true })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            OrbColumn()
                .frame(width: 318)
                .background(Booth.shelf)
        }
        .ignoresSafeArea()
        .sheet(isPresented: $recordingsVisible) {
            if let voice = model.selectedVoice { VoiceRecordingsView(voice: voice) }
        }
    }
}

// MARK: - Voices

private struct VoiceShelf: View {
    @Environment(AppModel.self) private var model
    let showRecordings: () -> Void
    @State private var renaming: Voice?
    @State private var newName = ""
    @State private var deleting: Voice?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Wordmark()
                .padding(.top, 44)
                .padding(.horizontal, 22)
                .padding(.bottom, 26)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.voices) { voice in
                        VoiceRow(voice: voice, selected: voice.id == model.selectedVoiceID) {
                            model.selectedVoiceID = voice.id
                        }
                        .contextMenu {
                            Button("Rename…") { newName = voice.name; renaming = voice }
                            Button("Takes…") { model.selectedVoiceID = voice.id; showRecordings() }
                            Menu("Record a take") {
                                ForEach(EnrollStep.all) { step in
                                    Button(step.label) { Task { await model.recordTake(step.kind, for: voice) } }
                                }
                            }
                            Divider()
                            Button("Delete voice…", role: .destructive) { deleting = voice }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.never)
            VStack(alignment: .leading, spacing: 14) {
                TextLink(title: "New voice", symbol: "plus") {
                    model.lastError = nil
                    model.stopSpeaking()
                    model.phase = .welcome
                }
                Label("Stays on this Mac", systemImage: "lock")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Booth.faint)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
            .padding(.top, 12)
        }
        .alert("Rename voice", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let voice = renaming { model.rename(voice, to: newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "this voice")?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete voice", role: .destructive) { if let voice = deleting { model.delete(voice) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("Its recorded takes are removed. Clips you already made are kept.")
        }
    }
}

private struct VoiceRow: View {
    let voice: Voice
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(voice.name)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Booth.ink : Booth.ink.opacity(0.8))
                    .lineLimit(1)
                Text("\(voice.takes.count) of 6 takes")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Booth.faint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? Booth.raised : hover ? Booth.raised.opacity(0.45) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - Script

private struct ScriptDesk: View {
    @Environment(AppModel.self) private var model
    let showRecordings: () -> Void
    @FocusState private var editorFocused: Bool

    private var lyrical: Bool { model.styleID == "sing" || model.styleID == "rap" }
    private var melodyName: String { model.melodies.first { $0.id == model.melody }?.label ?? "pop" }
    private var melodyBPM: Double { Double(model.melodies.first { $0.id == model.melody }?.bpm ?? 100) }
    private var busy: Bool { model.generating || model.player.playing }

    var body: some View {
        @Bindable var model = model
        if let voice = model.selectedVoice {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(voice.name)
                        .textCase(.uppercase)
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(1.8)
                    Spacer()
                    TextLink(title: "Takes", symbol: "waveform", action: showRecordings)
                }
                .padding(.top, 46)
                Text("(\(model.style.direction(melody: melodyName, bpm: Int(model.rapTempo))))")
                    .font(.spoken(19).italic())
                    .foregroundStyle(Booth.dust)
                    .padding(.top, 8)
                    .animation(nil, value: model.styleID)

                ZStack(alignment: .topLeading) {
                    if model.script.isEmpty {
                        Text(lyrical ? "Write the lyrics, one line per phrase." : "Write what you want to hear.")
                            .font(.spoken(25))
                            .foregroundStyle(Booth.faint)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $model.script)
                        .font(.spoken(25))
                        .lineSpacing(8)
                        .foregroundStyle(Booth.ink)
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.never)
                        .focused($editorFocused)
                        .onAppear { editorFocused = true }
                        .accessibilityLabel(lyrical ? "Lyrics" : "Script")
                }
                .padding(.top, 14)
                .frame(minHeight: 120, maxHeight: .infinity)

                HStack {
                    Text(lyrical ? "Each line becomes a phrase of the song." : "\(model.script.count) of 2,000 characters")
                        .foregroundStyle(model.script.count > 2000 ? Booth.tally : Booth.faint)
                        .monospacedDigit()
                    Spacer()
                    if model.script != model.style.sample {
                        TextLink(title: "Use the example line") { model.script = model.style.sample }
                    }
                }
                .font(.system(size: 12))
                .padding(.bottom, 18)

                Rectangle().fill(Booth.rule).frame(height: 1)

                DeliveryPicker()
                    .padding(.top, 20)

                HStack(alignment: .center, spacing: 18) {
                    OptionsRow(melodyBPM: melodyBPM)
                    Spacer(minLength: 10)
                    Text("⌘↩").font(.system(size: 12)).foregroundStyle(Booth.faint)
                    if busy {
                        Button { model.stopSpeaking() } label: { Label("Stop", systemImage: "stop.fill") }
                            .buttonStyle(.boothStop)
                            .keyboardShortcut(.escape, modifiers: [])
                    } else {
                        Button(model.style.verb) { model.speak() }
                            .buttonStyle(.boothPrimary)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(model.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.script.count > 2000)
                    }
                }
                .padding(.top, 22)
            }
            .padding(.horizontal, 44)
            .padding(.bottom, 28)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("Pick a voice on the left.").font(.spoken(30))
                Text("Or record a new one with New voice.").font(.system(size: 14)).foregroundStyle(Booth.dust)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct DeliveryPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FlowLayout(spacing: 20, lineSpacing: 10) {
                ForEach(StyleCatalog.emotions) { style in word(style) }
            }
            FlowLayout(spacing: 20, lineSpacing: 10) {
                ForEach(StyleCatalog.performances) { style in word(style) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func word(_ style: VoiceStyle) -> some View {
        let own = style.take.map { $0 != "natural" && model.selectedVoice?.takes[$0] != nil } ?? false
        return DeliveryWord(style: style, selected: model.styleID == style.id, own: own) {
            model.pick(style: style.id)
        }
    }
}

private struct DeliveryWord: View {
    let style: VoiceStyle
    let selected: Bool
    let own: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 3) {
                    Text(style.label)
                        .font(.system(size: 14.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected || hover ? Booth.ink : Booth.dust)
                    if own {
                        Circle().fill(Booth.lamp.opacity(selected ? 1 : 0.6)).frame(width: 4, height: 4)
                            .padding(.top, 3)
                    }
                }
                Rectangle()
                    .fill(selected ? Booth.lamp : .clear)
                    .frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(own ? "Uses your own \(style.take ?? "") take" : style.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct OptionsRow: View {
    @Environment(AppModel.self) private var model
    let melodyBPM: Double

    var body: some View {
        @Bindable var model = model
        FlowLayout(spacing: 22, lineSpacing: 10) {
            if model.styleID == "sing" {
                option("Melody") {
                    Picker("Melody", selection: $model.melody) {
                        ForEach(model.melodies) { melody in Text(melody.label).tag(melody.id) }
                    }
                    .labelsHidden().fixedSize()
                    .onChange(of: model.melody) { _, _ in model.singTempo = 0 }
                }
                option("Tempo \(Int(model.singTempo > 0 ? model.singTempo : melodyBPM))") {
                    Slider(value: Binding(get: { model.singTempo > 0 ? model.singTempo : melodyBPM },
                                          set: { model.singTempo = $0 }), in: 60...140)
                        .frame(width: 96).controlSize(.small)
                }
                Toggle("Harmony", isOn: $model.harmony).toggleStyle(.checkbox)
                Toggle("Music", isOn: $model.backing).toggleStyle(.checkbox)
            } else if model.styleID == "rap" {
                option("Tempo \(Int(model.rapTempo))") {
                    Slider(value: $model.rapTempo, in: 70...130).frame(width: 96).controlSize(.small)
                }
                Toggle("Beat", isOn: $model.backing).toggleStyle(.checkbox)
            } else if model.styleID != "natural" {
                option("Intensity") {
                    Slider(value: $model.intensity, in: 0.2...1).frame(width: 96).controlSize(.small)
                }
            }
            option("Quality") {
                Picker("Quality", selection: $model.profile) {
                    Text("Best").tag("quality")
                    Text("Fast").tag("fast")
                    Text("Realtime").tag("realtime")
                }
                .labelsHidden().fixedSize()
            }
            if model.styleID != "whisper" {
                Toggle("Hum filter", isOn: $model.reduceNoise)
                    .toggleStyle(.checkbox)
                    .help("Removes low background hum from the generated voice")
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Booth.dust)
    }

    private func option<Control: View>(_ title: String, @ViewBuilder _ control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(title).monospacedDigit()
            control()
        }
    }
}

// MARK: - Orb and clips

private struct OrbColumn: View {
    @Environment(AppModel.self) private var model
    private var busy: Bool { model.generating || model.player.playing }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VoiceOrb(level: model.player.level + (model.generating && !model.player.playing ? 0.12 : 0),
                     colors: model.style.colors, scope: model.player.scope, active: busy)
                .animation(.easeInOut(duration: 0.35), value: model.styleID)
                .padding(.top, 34)
                .padding(.horizontal, 18)
            statusLine
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.top, 10)
            Rectangle().fill(Booth.rule).frame(height: 1)
            HStack(alignment: .firstTextBaseline) {
                Text("Clips").font(.spoken(18, .semibold))
                Spacer()
                Button { model.openClipsFolder() } label: {
                    Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(Booth.dust)
                }
                .buttonStyle(.plain)
                .help("Show clips in Finder")
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 8)
            if model.clips.isEmpty {
                Text("Every line you make is saved here, ready to play again or drag into another app.")
                    .font(.system(size: 13))
                    .foregroundStyle(Booth.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 22)
                    .padding(.top, 6)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.clips.enumerated()), id: \.element.id) { index, clip in
                            ClipRow(clip: clip, number: model.clips.count - index)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .scrollIndicators(.never)
            }
        }
    }

    @ViewBuilder private var statusLine: some View {
        if let error = model.lastError {
            Text(error)
                .font(.system(size: 12.5))
                .foregroundStyle(Booth.tally)
                .textSelection(.enabled)
                .lineLimit(3)
        } else if model.generating && !model.player.playing {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text(model.status).font(.system(size: 12.5)).foregroundStyle(Booth.dust).lineLimit(2)
            }
        } else if model.player.playing {
            Text("Playing").font(.system(size: 12.5)).foregroundStyle(Booth.ink)
        } else if !model.status.isEmpty {
            Text(model.status).font(.system(size: 12.5)).foregroundStyle(Booth.dust).lineLimit(2)
        } else {
            Text("Ready").font(.system(size: 12.5)).foregroundStyle(Booth.faint)
        }
    }
}

private struct ClipRow: View {
    @Environment(AppModel.self) private var model
    let clip: Clip
    let number: Int
    @State private var hover = false
    private var playing: Bool { model.player.currentURL == clip.url }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(playing ? Booth.lamp : Booth.faint)
                .frame(width: 24, alignment: .trailing)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(clip.text.replacingOccurrences(of: "\n", with: " / "))
                    .font(.spoken(14.5))
                    .foregroundStyle(Booth.ink)
                    .lineLimit(2)
                Text("\(StyleCatalog.style(clip.style).label), \(String(format: "%.1f", clip.seconds)) s")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Booth.dust)
            }
            Spacer(minLength: 4)
            Button { model.togglePlay(clip) } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(playing ? Booth.shelf : Booth.ink)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(playing ? Booth.lamp : .clear))
                    .overlay(Circle().strokeBorder(playing ? .clear : Booth.rule, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? "Stop clip \(number)" : "Play clip \(number)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(hover || playing ? Booth.raised.opacity(0.5) : .clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { model.togglePlay(clip) }
        .onDrag { NSItemProvider(contentsOf: clip.url) ?? NSItemProvider() }
        .contextMenu {
            Button(playing ? "Stop" : "Play") { model.togglePlay(clip) }
            Button("Show in Finder") { model.reveal(clip) }
            ShareLink(item: clip.url) { Text("Share…") }
            Button("Use this line again") { model.script = clip.text; model.pick(style: clip.style) }
            Divider()
            Button("Move to Trash", role: .destructive) { model.trash(clip) }
        }
        .help(clip.text)
    }
}

// MARK: - A voice's takes

struct VoiceRecordingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let voice: Voice

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(voice.name)’s takes")
                .font(.spoken(26))
                .padding(.horizontal, 28)
                .padding(.top, 28)
            Text("Natural is the voice itself. The others teach it how you sound in each mood.")
                .font(.system(size: 13))
                .foregroundStyle(Booth.dust)
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 18)
            VStack(spacing: 0) {
                ForEach(EnrollStep.all) { step in
                    let take = voice.takes[step.kind]
                    HStack(spacing: 14) {
                        Lamp(state: take == nil ? .off : .lit)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(step.label).font(.spoken(17))
                            Text(take.map { String(format: "%.1f seconds", $0.seconds) }
                                 ?? (step.kind == "natural" ? "Needed" : "Not recorded"))
                                .font(.system(size: 12))
                                .foregroundStyle(Booth.dust)
                        }
                        Spacer()
                        if take != nil {
                            Button { model.playTake(step.kind, of: voice) } label: {
                                Image(systemName: "play.fill").font(.system(size: 10, weight: .bold))
                                    .frame(width: 28, height: 28)
                                    .overlay(Circle().strokeBorder(Booth.rule, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play the \(step.label) take")
                        }
                        Button(take == nil ? "Record" : "Record again") {
                            dismiss()
                            Task { await model.recordTake(step.kind, for: voice) }
                        }
                        .buttonStyle(.boothSecondary)
                    }
                    .padding(.vertical, 11)
                    .padding(.horizontal, 28)
                    if step.id != EnrollStep.all.last?.id {
                        Rectangle().fill(Booth.rule).frame(height: 1).padding(.leading, 51)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.boothPrimary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(24)
        }
        .frame(width: 560)
        .background(Booth.felt)
        .foregroundStyle(Booth.ink)
        .tint(Booth.lamp)
        .preferredColorScheme(.dark)
        .onExitCommand { dismiss() }
    }
}
