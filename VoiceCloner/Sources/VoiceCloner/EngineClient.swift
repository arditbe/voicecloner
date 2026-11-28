import Foundation

/// Talks to the local cloning engine (VoiceEngine/indextts2/cloner_server.py) on 127.0.0.1.
final class EngineClient: @unchecked Sendable {
    static let port = 7863
    let base = URL(string: "http://127.0.0.1:\(EngineClient.port)")!
    private let session: URLSession
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return e
    }()

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 3600
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    private func request(_ path: String, method: String = "GET", body: Data? = nil,
                         contentType: String = "application/json", timeout: TimeInterval = 600) -> URLRequest {
        var req = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        req.httpMethod = method
        if let body {
            req.httpBody = body
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw EngineError(message: "No response from the voice engine.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let detail = json?["detail"] as? String
            throw EngineError(message: detail ?? "The voice engine returned error \(http.statusCode).")
        }
    }

    private func send<T: Decodable>(_ req: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await session.data(for: req)
        try check(response, data)
        return try decoder.decode(T.self, from: data)
    }

    func health() async throws -> Health {
        try await send(request("/health", timeout: 3), as: Health.self)
    }

    func voices() async throws -> [Voice] {
        try await send(request("/voices", timeout: 10), as: VoiceList.self).voices
    }

    func createVoice(name: String) async throws -> Voice {
        let body = try JSONSerialization.data(withJSONObject: ["name": name])
        return try await send(request("/voices", method: "POST", body: body), as: Voice.self)
    }

    func renameVoice(id: String, name: String) async throws -> Voice {
        let body = try JSONSerialization.data(withJSONObject: ["name": name])
        return try await send(request("/voices/\(id)", method: "PATCH", body: body), as: Voice.self)
    }

    func deleteVoice(id: String) async throws {
        let (data, response) = try await session.data(for: request("/voices/\(id)", method: "DELETE"))
        try check(response, data)
    }

    func uploadTake(voiceID: String, kind: String, wav: Data) async throws -> TakeResult {
        let req = request("/voices/\(voiceID)/takes/\(kind)", method: "POST", body: wav, contentType: "audio/wav")
        return try await send(req, as: TakeResult.self)
    }

    func takeURL(voiceID: String, kind: String) -> URL {
        base.appendingPathComponent("voices/\(voiceID)/takes/\(kind)")
    }

    func downloadTake(voiceID: String, kind: String) async throws -> Data {
        let (data, response) = try await session.data(for: URLRequest(url: takeURL(voiceID: voiceID, kind: kind)))
        try check(response, data)
        return data
    }

    /// Streams `/speak`: status lines, PCM chunks (float32 mono 22.05 kHz), then done or an error.
    func speak(_ body: SpeakRequest) -> AsyncThrowingStream<SpeakEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let req = request("/speak", method: "POST", body: try encoder.encode(body))
                    let (bytes, response) = try await session.bytes(for: req)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        try check(response, data)
                    }
                    var it = bytes.makeAsyncIterator()
                    while let head = try await Self.read(4, &it) {
                        let metaData = try await Self.readRequired(Int(Self.u32(head)), &it)
                        let pcmLength = Int(Self.u32(try await Self.readRequired(4, &it)))
                        let pcm = pcmLength > 0 ? try await Self.readRequired(pcmLength, &it) : Data()
                        let meta = (try? JSONSerialization.jsonObject(with: metaData) as? [String: Any]) ?? [:]
                        switch meta["type"] as? String {
                        case "status":
                            continuation.yield(.status(meta["message"] as? String ?? ""))
                        case "chunk":
                            var floats = [Float](repeating: 0, count: pcm.count / 4)
                            _ = floats.withUnsafeMutableBytes { pcm.copyBytes(to: $0) }
                            continuation.yield(.chunk(floats))
                        case "done":
                            continuation.yield(.done(path: meta["wav"] as? String ?? "",
                                                     seconds: meta["seconds"] as? Double ?? 0,
                                                     status: meta["status"] as? String ?? ""))
                        case "error":
                            continuation.yield(.failed(meta["message"] as? String ?? "Generation failed."))
                        default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func u32(_ data: Data) -> UInt32 {
        let b = [UInt8](data.prefix(4))
        let low = UInt32(b[0]) | (UInt32(b[1]) << 8)
        let high = (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
        return low | high
    }

    private static func read(_ count: Int, _ it: inout URLSession.AsyncBytes.AsyncIterator) async throws -> Data? {
        var data = Data(capacity: count)
        while data.count < count {
            guard let byte = try await it.next() else {
                if data.isEmpty { return nil }
                throw EngineError(message: "The voice engine stopped mid-sentence.")
            }
            data.append(byte)
        }
        return data
    }

    private static func readRequired(_ count: Int, _ it: inout URLSession.AsyncBytes.AsyncIterator) async throws -> Data {
        guard let data = try await read(count, &it) else {
            throw EngineError(message: "The voice engine stopped mid-sentence.")
        }
        return data
    }
}
