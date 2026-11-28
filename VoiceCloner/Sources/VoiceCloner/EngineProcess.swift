import Foundation

/// Starts the Python cloning engine when the app opens (if it isn't already running) and stops it on quit.
final class EngineProcess: @unchecked Sendable {
    static let shared = EngineProcess()
    private var process: Process?

    static var logURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/VoiceCloner/engine.log")
    }

    /// VoiceEngine/indextts2: from $VOICE_CLONER_ENGINE, the path baked in at build time, or next to the app.
    static var engineDirectory: URL? {
        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["VOICE_CLONER_ENGINE"] { candidates.append(env) }
        if let baked = Bundle.main.object(forInfoDictionaryKey: "VCEnginePath") as? String { candidates.append(baked) }
        let here = Bundle.main.bundleURL.deletingLastPathComponent()
        candidates.append(here.appendingPathComponent("../VoiceEngine/indextts2").path)
        candidates.append(here.appendingPathComponent("../../VoiceEngine/indextts2").path)
        // Command-line builds (ALTER) live deeper, in .build/<arch>/release: walk up from the binary and the cwd.
        var roots = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath)]
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() { roots.append(exe.deletingLastPathComponent()) }
        for root in roots {
            var dir = root
            for _ in 0..<7 {
                candidates.append(dir.appendingPathComponent("VoiceEngine/indextts2").path)
                dir.deleteLastPathComponent()
            }
        }
        for path in candidates {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("cloner.sh").path) { return url }
        }
        return nil
    }

    var isRunning: Bool { process?.isRunning ?? false }
    var launched: Bool { process != nil }

    func launch() throws {
        if process?.isRunning == true { return }
        guard let dir = Self.engineDirectory else {
            throw EngineError(message: "Couldn't find the voice engine (VoiceEngine/indextts2/cloner.sh).")
        }
        let log = Self.logURL
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [dir.appendingPathComponent("cloner.sh").path]
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        // Apps opened from Finder get a minimal PATH; the engine needs Homebrew's ffmpeg.
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" + (env["PATH"].map { ":" + $0 } ?? "")
        p.environment = env
        p.standardOutput = handle
        p.standardError = handle
        try p.run()
        process = p
    }

    func stop() {
        guard let p = process, p.isRunning else { return }
        p.terminate()
        p.waitUntilExit()
    }
}
