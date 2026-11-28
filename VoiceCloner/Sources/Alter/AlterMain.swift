import Darwin
import Foundation

@main
enum AlterMain {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--help") || args.contains("-h") {
            print("""
            ALTER · clone your voice from the terminal. Made by Ardit, open source.

              alter               start (launches the local voice engine if it isn't running)
              alter --snapshot D  render every screen to PNG files in folder D

            Keys are shown at the bottom of every screen. Ctrl+C quits.
            """)
            return
        }
        if let i = args.firstIndex(of: "--snapshot") {
            let dir = URL(fileURLWithPath: i + 1 < args.count ? args[i + 1] : "alter-snapshots")
            MainActor.assumeIsolated { Snapshot.renderAll(to: dir) }
            return
        }
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
            fputs("ALTER needs an interactive terminal.\n", stderr)
            exit(1)
        }
        // Framework chatter on stderr would scribble over the screen: send it to a log instead.
        let log = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/VoiceCloner/alter.log")
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        freopen(log.path, "a", stderr)

        MainActor.assumeIsolated {
            let app = AlterApp()
            AlterApp.current = app
            app.start()
        }
        RunLoop.main.run()
    }
}
