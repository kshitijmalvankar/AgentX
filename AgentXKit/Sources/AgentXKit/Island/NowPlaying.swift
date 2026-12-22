import AppKit
import CoreImage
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

        /// Seconds into it at `date`.
        func position(at date: Date = Date()) -> Double {
            let now = elapsed + (isPlaying ? max(0, date.timeIntervalSince(measuredAt)) * (rate > 0 ? rate : 1) : 0)
            return duration > 0 ? min(duration, max(0, now)) : max(0, now)
        }
    }

    enum Command: Equatable {
        case toggle, next, previous, seek(Double)
        var line: String {
            switch self {
            case .toggle: "toggle"
            case .next: "next"
            case .previous: "previous"
            case .seek(let seconds): "seek \(String(format: "%.2f", seconds))"
            }
        }
    }

    private(set) var track: Track?
    private(set) var cover: NSImage?
    /// The cover's main colour, light enough for a dark background.
    private(set) var tint = Color.white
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
            var duration, elapsed, rate: Double?
            var playing: Bool?
        }
        guard let message = try? JSONDecoder().decode(Message.self, from: Data(line.utf8)) else { return nil }
        if let error = message.error { return .problem(error) }
        if let cover = message.cover, let track = message.track { return Data(base64Encoded: cover).map { .cover($0, track: track) } }
        guard let id = message.track, let title = message.title else { return message.playing == nil ? nil : .nothing }
        return .track(Track(id: id, title: title, artist: message.artist ?? "", album: message.album ?? "",
                            duration: max(0, message.duration ?? 0), elapsed: max(0, message.elapsed ?? 0),
                            measuredAt: now, rate: message.rate ?? 1, isPlaying: message.playing ?? false, app: message.app ?? ""))
    }

    private func receive(_ line: String) {
        switch Self.parse(line) {
        case .track(let new):
            if new.id != track?.id { (cover, tint) = (nil, .white) }
            track = new
        case .nothing: (track, cover, tint) = (nil, nil, .white)
        case .cover(let data, let id):
            guard id == track?.id, let image = NSImage(data: data) else { return }
            cover = image
            tint = Self.mainColor(of: data) ?? .white
        case .problem(let why): problem = why
        case nil: break
        }
    }

    /// A picture's average colour, brightened until it reads on black.
    nonisolated static func mainColor(of data: Data) -> Color? {
        guard let image = CIImage(data: data), !image.extent.isEmpty,
              let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent)]),
              let average = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(average, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var (hue, saturation, brightness, alpha) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        // An average is duller than the picture looks.
        return Color(hue: hue, saturation: min(0.75, saturation * 1.35), brightness: max(0.82, brightness))
    }
}
