import AppKit
import Observation
import SwiftUI

/// What's playing on this Mac, in any app, and its play, skip and seek buttons.
///
/// macOS tells only its own programs what's playing, so a small library of AgentX's
/// (NowPlayingHelper) runs inside one of them, /usr/bin/perl, and reports here.
@MainActor
@Observable
final class NowPlaying {
    struct Track: Equatable, Sendable {
        var id: String
        var title: String
        var artist: String
        var album: String
        /// 0 when the player doesn't say.
        var duration: Double
        var elapsed: Double
        var measuredAt: Date
        var rate: Double
        var isPlaying: Bool
        /// The app it plays in ("com.google.Chrome").
        var app: String
        /// What its player accepts right now, in macOS's numbers. Empty when it doesn't say.
        var accepts: Set<Int> = []
        /// How many seconds it likes to skip, or 0.
        var skip: Double = 0

        /// Seconds into it at `date`.
        func position(at date: Date = Date()) -> Double {
            let now = elapsed + (isPlaying ? max(0, date.timeIntervalSince(measuredAt)) * (rate > 0 ? rate : 1) : 0)
            return duration > 0 ? min(duration, max(0, now)) : max(0, now)
        }

        /// What the button before or after play does. A song has a next one; a video on a website often doesn't,
        /// and ignores the question, so the button skips some seconds there. `none`: neither works, as in a live stream.
        func step(forward: Bool) -> Step {
            if accepts.isEmpty || accepts.contains(forward ? 4 : 5) { return .track }
            guard skips(forward: forward) || duration > 0 else { return .none }
            return .seconds(skip > 0 ? skip.rounded() : 10)
        }

        func command(forward: Bool, at date: Date = Date()) -> Command? {
            switch step(forward: forward) {
            case .none: nil
            case .track: forward ? .next : .previous
            case .seconds(let seconds):
                skips(forward: forward) ? .skip(forward ? seconds : -seconds)
                    : .seek(min(duration, max(0, position(at: date) + (forward ? seconds : -seconds))))
            }
        }

        private func skips(forward: Bool) -> Bool { accepts.contains(forward ? 17 : 18) }
    }

    enum Step: Equatable { case track, seconds(Double), none }

    enum Command: Equatable {
        case toggle, next, previous, skip(Double), seek(Double)
        var line: String {
            switch self {
            case .toggle: "toggle"
            case .next: "next"
            case .previous: "previous"
            case .skip(let seconds): "skip \(String(format: "%.0f", seconds))"
            case .seek(let seconds): "seek \(String(format: "%.2f", seconds))"
            }
        }
    }

    private(set) var track: Track?
    private(set) var cover: NSImage?
    /// The cover's main colours.
    private(set) var light = IslandLight.music
    /// Why it can't say what's playing.
    private(set) var problem: String?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var isWanted = false
    @ObservationIgnored private var failures = 0

    nonisolated static let libraryName = "libAgentXNowPlaying.dylib"

    static var library: URL? {
        let url = Bundle.main.privateFrameworksURL?.appendingPathComponent(libraryName)
        return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Loads the library named by the first argument and runs it.
    private static let loader = """
    use strict; use DynaLoader;
    my $library = DynaLoader::dl_load_file($ARGV[0], 0) or exit 3;
    my $start = DynaLoader::dl_find_symbol($library, "agentx_now_playing") or exit 4;
    DynaLoader::dl_install_xsub("main::start", $start);
    main::start();
    """

    func start() {
        guard !isWanted else { return }
        isWanted = true
        failures = 0
        launch()
    }

    func stop() {
        isWanted = false
        reader?.cancel()
        try? input?.close()   // it ends by itself
        process?.terminate()
        (process, input, track, cover) = (nil, nil, nil, nil)
    }

    func send(_ command: Command) {
        guard let input else { return }
        try? input.write(contentsOf: Data((command.line + "\n").utf8))
        // The buttons answer at once; the player says how it went a moment later.
        guard var now = track else { return }
        switch command {
        case .toggle:
            (now.elapsed, now.measuredAt) = (now.position(), Date())
            now.isPlaying.toggle()
        case .skip(let seconds): (now.elapsed, now.measuredAt) = (max(0, now.position() + seconds), Date())
        case .seek(let seconds): (now.elapsed, now.measuredAt) = (seconds, Date())
        case .next, .previous: return
        }
        track = now
    }

    private func launch() {
        guard let library = Self.library else {
            problem = "This build of AgentX doesn't have its Now Playing helper."
            return
        }
        let process = Process(), output = Pipe(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", Self.loader, library.path]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardOutput = output
        process.standardInput = input
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            problem = "Now Playing couldn't start: \(error.localizedDescription)"
            return
        }
        self.process = process
        self.input = input.fileHandleForWriting
        problem = nil
        let started = Date()
        reader = Task { [weak self] in
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard !Task.isCancelled else { return }
                    self?.receive(line)
                }
            } catch {}
            guard !Task.isCancelled else { return }
            self?.ended(after: Date().timeIntervalSince(started))
        }
    }

    private func ended(after seconds: TimeInterval) {
        (process, input, track, cover) = (nil, nil, nil, nil)
        guard isWanted else { return }
        failures = seconds > 60 ? 1 : failures + 1
        if failures > 3 { problem = problem ?? "macOS isn't saying what's playing right now." }
        // Soon at first, then now and then: whatever it stumbled over may be gone by then.
        let wait = failures > 3 ? 60 : Double(failures) * 3
        Task {
            try? await Task.sleep(for: .seconds(wait))
            if isWanted, process == nil { launch() }
        }
    }

    // MARK: What it reports

    enum Report: Equatable {
        case nothing, track(Track), cover(Data, track: String), problem(String)
    }

    nonisolated static func parse(_ line: String, now: Date = Date()) -> Report? {
        struct Message: Decodable {
            var track, title, artist, album, app, cover, error: String?
            var duration, elapsed, rate, skip: Double?
            var accepts: [Int]?
            var playing: Bool?
        }
        guard let message = try? JSONDecoder().decode(Message.self, from: Data(line.utf8)) else { return nil }
        if let error = message.error { return .problem(error) }
        if let cover = message.cover, let track = message.track { return Data(base64Encoded: cover).map { .cover($0, track: track) } }
        guard let id = message.track, let title = message.title else { return message.playing == nil ? nil : .nothing }
        return .track(Track(id: id, title: title, artist: message.artist ?? "", album: message.album ?? "",
                            duration: max(0, message.duration ?? 0), elapsed: max(0, message.elapsed ?? 0),
                            measuredAt: now, rate: message.rate ?? 1, isPlaying: message.playing ?? false, app: message.app ?? "",
                            accepts: Set(message.accepts ?? []), skip: max(0, message.skip ?? 0)))
    }

    func receive(_ line: String) {
        switch Self.parse(line) {
        case .track(let new):
            if new.id != track?.id { (cover, light) = (nil, .music) }
            track = new
        case .nothing: (track, cover, light) = (nil, nil, .music)
        case .cover(let data, let id):
            guard id == track?.id, let image = NSImage(data: data) else { return }
            cover = image
            light = IslandLight(cover: data) ?? .music
        case .problem(let why): problem = why
        case nil: break
        }
    }
}
