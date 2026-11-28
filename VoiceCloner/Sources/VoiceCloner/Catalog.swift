import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

enum Theme {
    static let background = Color(hex: 0x05050A)
    static let siri: [Color] = [Color(hex: 0xFF2D92), Color(hex: 0xA259FF), Color(hex: 0x2E7CF6),
                                Color(hex: 0x00D4FF), Color(hex: 0xFF9F0A)]
    static let text = Color.white.opacity(0.94)
    static let dim = Color.white.opacity(0.55)
    static let faint = Color.white.opacity(0.32)
}

/// A way to say something. IDs match STYLES in cloner_server.py.
struct VoiceStyle: Identifiable, Hashable {
    enum Kind { case emotion, performance }
    let id: String
    let label: String
    let icon: String
    let colors: [Color]
    let kind: Kind
    let take: String?          // the enrollment take that teaches this style, if any
    let action: String         // label of the main button
    let sample: String
}

enum StyleCatalog {
    static let all: [VoiceStyle] = [
        .init(id: "natural", label: "Natural", icon: "waveform", colors: [Color(hex: 0x00D4FF), Color(hex: 0x2E7CF6), Color(hex: 0xA259FF), Color(hex: 0xFF2D92)],
              kind: .emotion, take: "natural", action: "Speak",
              sample: "Hey, it's me. Just checking in, I hope your day is going great."),
        .init(id: "happy", label: "Happy", icon: "sun.max.fill", colors: [Color(hex: 0xFFD60A), Color(hex: 0xFF9F0A), Color(hex: 0xFF6B3D), Color(hex: 0xFFE680)],
              kind: .emotion, take: "happy", action: "Speak",
              sample: "We actually did it! I can't believe it worked on the very first try!"),
        .init(id: "angry", label: "Angry", icon: "flame.fill", colors: [Color(hex: 0xFF2D2D), Color(hex: 0xFF6A00), Color(hex: 0xB00020), Color(hex: 0xFF3D71)],
              kind: .emotion, take: "angry", action: "Speak",
              sample: "I've had it. This is the last time I'm cleaning up your mess, do you hear me?"),
        .init(id: "sad", label: "Sad", icon: "cloud.rain.fill", colors: [Color(hex: 0x2E7CF6), Color(hex: 0x4A5BD8), Color(hex: 0x1D3A8A), Color(hex: 0x7FA7FF)],
              kind: .emotion, take: "sad", action: "Speak",
              sample: "I waited by the window all night, but you never came home."),
        .init(id: "excited", label: "Excited", icon: "sparkles", colors: [Color(hex: 0xFF2D92), Color(hex: 0xFF9F0A), Color(hex: 0xFFD60A), Color(hex: 0xFF5EDB)],
              kind: .emotion, take: "hype", action: "Speak",
              sample: "Oh my gosh, we're going to the concert tonight! Front row! Let's go!"),
        .init(id: "scared", label: "Scared", icon: "exclamationmark.triangle.fill", colors: [Color(hex: 0x8E5CFF), Color(hex: 0x3D2E8F), Color(hex: 0x5AC8FA), Color(hex: 0x6E40C9)],
              kind: .emotion, take: nil, action: "Speak",
              sample: "Did you hear that? Something's moving downstairs. Please tell me you locked the door."),
        .init(id: "calm", label: "Calm", icon: "leaf.fill", colors: [Color(hex: 0x30D5C8), Color(hex: 0x34C759), Color(hex: 0x2E7CF6), Color(hex: 0x8EF0D0)],
              kind: .emotion, take: nil, action: "Speak",
              sample: "Take a slow breath in, and let it all go. Everything is going to be just fine."),
        .init(id: "surprised", label: "Surprised", icon: "exclamationmark.bubble.fill", colors: [Color(hex: 0xFFD60A), Color(hex: 0x00D4FF), Color(hex: 0xFF2D92), Color(hex: 0xFFFFFF)],
              kind: .emotion, take: nil, action: "Speak",
              sample: "Wait, what? You built this whole thing yourself? No way!"),
        .init(id: "sinister", label: "Sinister", icon: "moon.stars.fill", colors: [Color(hex: 0x6E00FF), Color(hex: 0x00C27A), Color(hex: 0x2A0A4A), Color(hex: 0x9D4EDD)],
              kind: .emotion, take: nil, action: "Speak",
              sample: "Oh, don't worry. I already know exactly where you'll be tonight."),
        .init(id: "flirty", label: "Flirty", icon: "heart.fill", colors: [Color(hex: 0xFF2D92), Color(hex: 0xFF7EB3), Color(hex: 0xC644FC), Color(hex: 0xFFB3D1)],
              kind: .emotion, take: nil, action: "Speak",
              sample: "So, are you going to keep staring, or are you going to say hi?"),
        .init(id: "sarcastic", label: "Sarcastic", icon: "face.smiling.inverse", colors: [Color(hex: 0xA3E635), Color(hex: 0x34C759), Color(hex: 0xFFD60A), Color(hex: 0x5E9E2F)],
              kind: .emotion, take: nil, action: "Speak",
              sample: "Oh great, another Monday. Exactly what I was hoping for."),
        .init(id: "sing", label: "Sing", icon: "music.mic", colors: [Color(hex: 0xC644FC), Color(hex: 0xFF2D92), Color(hex: 0x5E5CE6), Color(hex: 0xFF9FF3)],
              kind: .performance, take: "happy", action: "Sing it",
              sample: "Under city lights we're dancing slow\nEvery star is shining just for you\nHold me close and never let me go\nTonight the whole wide world is new"),
        .init(id: "rap", label: "Rap", icon: "music.note.list", colors: [Color(hex: 0xFF9F0A), Color(hex: 0xFFD60A), Color(hex: 0xFF3B30), Color(hex: 0xFFB340)],
              kind: .performance, take: "hype", action: "Drop the verse",
              sample: "Woke up early had a vision made a plan\nNow I'm moving through the city with the mic in my hand\nThey said I couldn't do it now they all understand\nEvery single word I say is in demand"),
        .init(id: "whisper", label: "Whisper", icon: "ear.fill", colors: [Color(hex: 0xC7C7FF), Color(hex: 0x8E8EF5), Color(hex: 0xE0E7FF), Color(hex: 0x6B6BD6)],
              kind: .performance, take: "whisper", action: "Whisper it",
              sample: "Come closer. I have a secret, and nobody else can know."),
        .init(id: "robot", label: "Robot", icon: "cpu.fill", colors: [Color(hex: 0x00D4FF), Color(hex: 0x8E9AAF), Color(hex: 0x00FFC6), Color(hex: 0x3A86FF)],
              kind: .performance, take: "natural", action: "Compute",
              sample: "Greetings, human. I have analyzed your schedule. You need more snacks."),
    ]

    static func style(_ id: String) -> VoiceStyle { all.first { $0.id == id } ?? all[0] }
    static var emotions: [VoiceStyle] { all.filter { $0.kind == .emotion } }
    static var performances: [VoiceStyle] { all.filter { $0.kind == .performance } }
}

/// One "Hey Siri"-style recording step. Kinds match TAKES in cloner_server.py.
struct EnrollStep: Identifiable, Hashable {
    var id: String { kind }
    let kind: String
    let label: String
    let instruction: String
    let phrase: String
    let colors: [Color]
    let icon: String
    let quiet: Bool

    static let all: [EnrollStep] = [
        .init(kind: "natural", label: "Natural", instruction: "Just talk like you normally do.",
              phrase: "Hey, it's me. I'm recording this so my Mac can learn how I really sound: the way I say my words, how fast I talk, all of it. I'm just going to keep talking normally for a few more seconds, like I'm telling a friend about my day.",
              colors: StyleCatalog.style("natural").colors, icon: "waveform", quiet: false),
        .init(kind: "happy", label: "Happy", instruction: "Now say it like you just got amazing news.",
              phrase: "No way, are you serious? That's the best thing I've heard all week! I honestly can't stop smiling right now!",
              colors: StyleCatalog.style("happy").colors, icon: "sun.max.fill", quiet: false),
        .init(kind: "angry", label: "Angry", instruction: "Say this one like you're furious.",
              phrase: "Are you kidding me? I told you three times already! Don't touch my stuff, and don't you dare blame this on me!",
              colors: StyleCatalog.style("angry").colors, icon: "flame.fill", quiet: false),
        .init(kind: "sad", label: "Sad", instruction: "Say it like your heart is breaking.",
              phrase: "I really thought it would work out this time... but it didn't. I guess some things just aren't meant to be.",
              colors: StyleCatalog.style("sad").colors, icon: "cloud.rain.fill", quiet: false),
        .init(kind: "whisper", label: "Whisper", instruction: "Whisper it, like it's a secret.",
              phrase: "Come closer... I have to tell you something, but nobody else can know. Promise me you'll keep it quiet.",
              colors: StyleCatalog.style("whisper").colors, icon: "ear.fill", quiet: true),
        .init(kind: "hype", label: "Hype", instruction: "Bring the energy, like you're on stage.",
              phrase: "Let's go! Hands up, turn it all the way up, this is the moment we've been waiting for all night!",
              colors: StyleCatalog.style("rap").colors, icon: "bolt.fill", quiet: false),
    ]
}
