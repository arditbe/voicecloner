import Foundation

struct Health: Decodable {
    let ready: Bool
    let loading: Bool
    let stage: String
    let error: String?
    let melodies: [MelodyInfo]?
}

struct MelodyInfo: Decodable, Hashable, Identifiable {
    let id: String
    let label: String
    let bpm: Int
}

struct TakeInfo: Decodable, Hashable {
    let seconds: Double
    let levelDb: Double
    let snrDb: Double
    let warnings: [String]
    let recorded: String
}

struct Voice: Decodable, Identifiable, Hashable {
    let id: String
    var name: String
    let created: String
    let pitchHz: Double
    var takes: [String: TakeInfo]
    let ready: Bool
}

struct VoiceList: Decodable { let voices: [Voice] }

struct TakeResult: Decodable {
    let voice: Voice
    let take: String
    let seconds: Double
    let warnings: [String]
}

struct SpeakRequest: Encodable {
    var voiceId: String
    var text: String
    var style: String
    var intensity: Double
    var profile: String
    var seed: Int?
    var melody: String
    var bpm: Int?
    var harmony: Bool
    var backing: Bool
    var reduceNoise: Bool = true
}

enum SpeakEvent {
    case status(String)
    case chunk([Float])
    case done(path: String, seconds: Double, status: String)
    case failed(String)
}

struct Clip: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let text: String
    let style: String
    let voiceName: String
    let seconds: Double
    let created: Date
}

struct EngineError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
