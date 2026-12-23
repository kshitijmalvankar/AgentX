import AppKit
import AudioToolbox
import CoreAudio
import Observation

/// The Mac's volume and output, and a volume and an output of its own for every app that plays.
@MainActor
@Observable
final class SoundMixer {
    struct Output: Identifiable, Equatable, Sendable {
        enum Kind: Sendable { case speakers, headphones, bluetooth, display, usb, airPlay, other }
        var object: AudioObjectID
        /// The same after unplugging and plugging it in again.
        var id: String
        var name: String
        var kind: Kind

        var symbol: String {
            switch kind {
            case .speakers: "laptopcomputer"
            case .headphones: "headphones"
            case .bluetooth: name.localizedCaseInsensitiveContains("airpods") ? "airpods" : name.localizedCaseInsensitiveContains("speaker") ? "hifispeaker.fill" : "headphones"
            case .display: "display"
            case .usb: "cable.connector"
            case .airPlay: "airplayaudio"
            case .other: "speaker.wave.2.fill"
            }
        }
    }

    struct App: Identifiable, Equatable {
        /// Its bundle identifier.
        var id: String
        var name: String
        var pid: pid_t
        var sources: [AudioObjectID]
        var isPlaying: Bool
    }

    /// What you chose for an app. Kept for the next time it plays.
    struct Choice: Codable, Equatable, Sendable {
        var volume: Float = 1
        var isMuted = false
        /// nil: wherever the Mac plays.
        var output: String?
        var isUntouched: Bool { volume >= 0.995 && !isMuted && output == nil }
        var level: Float { isMuted ? 0 : Self.loudness(volume) }

        /// Ears hear steps, not amplitude: half way on the slider sounds half as loud.
        static func loudness(_ slider: Float) -> Float {
            let slider = min(1, max(0, slider))
            return slider * slider
        }
    }

    /// Whether macOS lets AgentX take an app's sound (System Settings → Privacy → Screen & System Audio Recording).
    enum Access { case allowed, denied, notAsked }

    private(set) var outputs: [Output] = []
    private(set) var output: Output?
    /// nil: the output has no volume of its own (many displays).
    private(set) var volume: Float?
    private(set) var isMuted = false
    private(set) var apps: [App] = []
    private(set) var choices: [String: Choice]
    private(set) var access = Access.notAsked
    private(set) var problem: String?
    /// Another app that can change apps' volumes is playing: if both do, sound can double.
    private(set) var otherMixer: String?

    /// The app Now Playing shows: listed though it's paused, so you can choose before you press play.
    @ObservationIgnored var nowPlaying: () -> String? = { nil }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var watches: [AudioWatch] = []
    @ObservationIgnored private var outputWatches: [AudioWatch] = []
    @ObservationIgnored private var sourceWatches: [AudioObjectID: AudioWatch] = [:]
    @ObservationIgnored private var taps: [String: AppTap] = [:]
    @ObservationIgnored private var lastPlayed: [String: Date] = [:]
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var isOn = false
    /// Off while only the Mac's own volume is needed.
    @ObservationIgnored private var hasApps = false
    /// Another output, which may not have a volume to change.
    @ObservationIgnored var outputChanged: () -> Void = {}

    private static let key = "appSound"
    private static let mixers = ["com.vorssaint.utils": "Vorssaint", "com.rogueamoeba.soundsource": "SoundSource", "com.bearisdriving.BGM.App": "Background Music"]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choices = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Choice].self, from: $0) } ?? [:]
    }

    /// `apps`: also each app's sound, not only the Mac's.
    func start(apps: Bool = true) {
        guard !isOn || hasApps != apps else { return }
        stop()
        (isOn, hasApps) = (true, apps)
        access = AudioAccess.status
        watches = [
            AudioWatch(AudioProperty.system, kAudioHardwarePropertyDevices) { [weak self] in self?.refreshOutputs(); self?.refreshSoon() },
            AudioWatch(AudioProperty.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.refreshOutputs(); self?.refreshSoon() },
        ]
        if apps { watches.append(AudioWatch(AudioProperty.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.refreshSoon() }) }
        refreshOutputs()
        refreshApps()
    }

    /// Every app plays as it always did.
    func stop() {
        guard isOn else { return }
        isOn = false
        refreshing?.cancel()
        (watches, outputWatches, sourceWatches) = ([], [], [:])
        taps.values.forEach { $0.stop() }
        (taps, apps) = ([:], [])
    }

    // MARK: The whole Mac

    var canSetVolume: Bool { output.map { AudioProperty.canSet($0.object, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput) } ?? false }
    var canMute: Bool { output.map { AudioProperty.canSet($0.object, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput) } ?? false }

    func setVolume(_ level: Float, unmutes: Bool = true) {
        guard let output else { return }
        let level = min(1, max(0, level))
        if AudioProperty.set(output.object, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput, to: level) { volume = level }
        if unmutes, level > 0, isMuted { setMuted(false) }
    }

    func setMuted(_ muted: Bool) {
        guard let output else { return }
        if AudioProperty.set(output.object, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, to: UInt32(muted ? 1 : 0)) { isMuted = muted }
    }

    func use(_ output: Output) {
        AudioProperty.set(AudioProperty.system, kAudioHardwarePropertyDefaultOutputDevice, to: output.object)
    }

    private func refreshOutputs() {
        outputs = AudioProperty.list(AudioProperty.system, kAudioHardwarePropertyDevices).compactMap(Self.output)
        let current = AudioProperty.value(AudioProperty.system, kAudioHardwarePropertyDefaultOutputDevice, as: AudioObjectID(0))
        let output = outputs.first { $0.object == current }
        if output != self.output || outputWatches.isEmpty {
            self.output = output
            outputWatches = output.map { output in
                [AudioWatch(output.object, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput) { [weak self] in self?.readVolume() },
                 AudioWatch(output.object, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput) { [weak self] in self?.readVolume() }]
            } ?? []
            readVolume()
            return outputChanged()
        }
        readVolume()
    }

    private func readVolume() {
        guard let output else { (volume, isMuted) = (nil, false); return }
        volume = AudioProperty.value(output.object, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput, as: Float(0))
        isMuted = AudioProperty.value(output.object, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, as: UInt32(0)) == 1
    }

    /// nil for microphones, and for the devices apps like this one make for themselves.
    private static func output(_ object: AudioObjectID) -> Output? {
        guard !AudioProperty.list(object, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty,
              let id = AudioProperty.text(object, kAudioDevicePropertyDeviceUID), let name = AudioProperty.text(object, kAudioObjectPropertyName),
              AudioProperty.value(object, kAudioDevicePropertyIsHidden, as: UInt32(0)) != 1 else { return nil }
        let transport = AudioProperty.value(object, kAudioDevicePropertyTransportType, as: UInt32(0)) ?? 0
        guard let kind = kind(transport: transport, id: id, name: name) else { return nil }
        return Output(object: object, id: id, name: name, kind: kind)
    }

    static func kind(transport: UInt32, id: String, name: String) -> Output.Kind? {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: id.localizedCaseInsensitiveContains("headphone") || name.localizedCaseInsensitiveContains("headphone") ? .headphones : .speakers
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeThunderbolt: .display
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: nil
        default: .other
        }
    }

    // MARK: Each app

    func choice(for app: App) -> Choice { choices[app.id] ?? Choice() }

    func set(_ choice: Choice, for app: App) {
        choices[app.id] = choice.isUntouched ? nil : choice
        if let data = try? JSONEncoder().encode(choices) { defaults.set(data, forKey: Self.key) }
        if access == .notAsked, !choice.isUntouched {
            // macOS asks you, once. Until you've answered, the app plays as it was.
            Task {
                access = await AudioAccess.ask() ? .allowed : .denied
                applyChoices()
            }
        } else {
            applyChoices()
        }
    }

    /// The output an app plays on now: its own while that's connected, else the Mac's.
    func output(for app: App) -> Output? {
        choices[app.id]?.output.flatMap { id in outputs.first { $0.id == id } } ?? output
    }

    private func refreshSoon() {
        refreshing?.cancel()
        refreshing = Task {
            try? await Task.sleep(for: .milliseconds(60))   // changes come in bursts
            if !Task.isCancelled { refreshApps() }
        }
    }

    func refreshApps() {
        guard isOn, hasApps else { return }
        let current = nowPlaying()
        let sources = AudioProperty.list(AudioProperty.system, kAudioHardwarePropertyProcessObjectList)
        for source in sources where sourceWatches[source] == nil {
            sourceWatches[source] = AudioWatch(source, kAudioProcessPropertyIsRunningOutput) { [weak self] in self?.refreshSoon() }
        }
        for gone in Set(sourceWatches.keys).subtracting(sources) { sourceWatches[gone] = nil }

        var found: [String: App] = [:], mixer: String?
        for source in sources {
            guard let pid = AudioProperty.value(source, kAudioProcessPropertyPID, as: pid_t(0)), pid > 0,
                  let owner = NSRunningApplication(processIdentifier: ResponsibleProcess.pid(for: pid)) ?? NSRunningApplication(processIdentifier: pid),
                  owner != .current, owner.activationPolicy != .prohibited, let id = owner.bundleIdentifier else { continue }
            let isPlaying = AudioProperty.value(source, kAudioProcessPropertyIsRunningOutput, as: UInt32(0)) == 1
            if let name = Self.mixers[id] {
                if isPlaying { mixer = name }
                continue
            }
            var app = found[id] ?? App(id: id, name: owner.localizedName ?? id, pid: owner.processIdentifier, sources: [], isPlaying: false)
            app.sources.append(source)
            app.isPlaying = app.isPlaying || isPlaying
            found[id] = app
        }
        let now = Date()
        for app in found.values where app.isPlaying { lastPlayed[app.id] = now }
        // What plays, what played a moment ago, what Now Playing shows, and what you gave a volume of its own.
        let shown = found.values.filter { app in
            app.isPlaying || app.id == current || choices[app.id] != nil || lastPlayed[app.id].map { now.timeIntervalSince($0) < 300 } == true
        }.map { app in
            var app = app
            app.sources.sort()
            return app
        }.sorted { ($0.isPlaying ? 0 : 1, $0.name.lowercased()) < ($1.isPlaying ? 0 : 1, $1.name.lowercased()) }
        if shown != apps { apps = shown }
        if mixer != otherMixer { otherMixer = mixer }
        applyChoices()
    }

    /// Take the sound of the apps you changed, and only of those.
    private func applyChoices() {
        guard isOn, hasApps else { return }
        var wanted: Set<String> = []
        for app in apps {
            guard let choice = choices[app.id], !app.sources.isEmpty, access == .allowed, let output = output(for: app) else { continue }
            wanted.insert(app.id)
            if let tap = taps[app.id], tap.sources == app.sources, tap.outputUID == output.id {
                tap.volume = choice.level
                continue
            }
            taps[app.id]?.stop()
            taps[app.id] = nil
            do {
                taps[app.id] = try AppTap(sources: app.sources, outputUID: output.id, volume: choice.level)
                problem = nil
            } catch {
                problem = "\(app.name) couldn't be given its own sound. It plays as usual."
            }
        }
        for id in taps.keys where !wanted.contains(id) {
            taps[id]?.stop()
            taps[id] = nil
        }
    }
}

/// The app a helper process belongs to: Chrome's and Safari's sound comes from processes of their own.
enum ResponsibleProcess {
    private typealias Lookup = @convention(c) (pid_t) -> pid_t
    private static let lookup: Lookup? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Lookup.self) }

    static func pid(for pid: pid_t) -> pid_t {
        let owner = lookup?(pid) ?? pid
        return owner > 0 ? owner : pid
    }
}

/// Whether AgentX may take apps' sound. Asking shows macOS's own question.
enum AudioAccess {
    private typealias Check = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Ask = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static var service: CFString { "kTCCServiceAudioCapture" as CFString }

    private static func function<T>(_ name: String, as type: T.Type) -> T? {
        guard let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW), let symbol = dlsym(library, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    static var status: SoundMixer.Access {
        // Where macOS doesn't say, it asks by itself when the sound is first taken.
        guard let check = function("TCCAccessPreflight", as: Check.self) else { return .allowed }
        return switch check(service, nil) {
        case 0: .allowed
        case 1: .denied
        default: .notAsked
        }
    }

    static func ask() async -> Bool {
        guard let ask = function("TCCAccessRequest", as: Ask.self) else { return true }
        return await withCheckedContinuation { answer in
            ask(service, nil) { answer.resume(returning: $0) }
        }
    }
}
