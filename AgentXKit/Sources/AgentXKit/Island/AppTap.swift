import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Takes one app's sound, and plays it at its own volume on the output of your choice.
///
/// macOS hands AgentX the app's sound (a process tap) and keeps it off the speakers
/// meanwhile. If AgentX quits, the tap is gone and the app plays as before. Nothing is
/// recorded: each few milliseconds go straight to the output.
final class AppTap {
    struct Failure: Error { let step: String, status: OSStatus }

    let sources: [AudioObjectID]
    let outputUID: String
    private let level: Level
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var loop: AudioDeviceIOProcID?

    /// How loud it should be, shared with the audio thread without a lock.
    final class Level: Sendable {
        private let bits: Atomic<UInt32>
        init(_ value: Float) { bits = Atomic(value.bitPattern) }
        var value: Float {
            get { Float(bitPattern: bits.load(ordering: .relaxed)) }
            set { bits.store(newValue.bitPattern, ordering: .relaxed) }
        }
    }

    init(sources: [AudioObjectID], outputUID: String, volume: Float) throws {
        self.sources = sources
        self.outputUID = outputUID
        level = Level(volume)
        do { try start(from: volume) } catch {
            stop()
            throw error
        }
    }

    deinit { stop() }

    var volume: Float {
        get { level.value }
        set { level.value = newValue }
    }

    private func start(from volume: Float) throws {
        func check(_ status: OSStatus, _ step: String) throws { if status != noErr { throw Failure(step: step, status: status) } }
        let description = CATapDescription(stereoMixdownOfProcesses: sources)
        description.uuid = UUID()
        description.name = "AgentX volume"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(description, &tap), "tap")

        // A device only AgentX sees: the app's sound goes in, your output comes out.
        let parts: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AgentX volume",
            kAudioAggregateDeviceUIDKey: "dev.agentx.volume.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        try check(AudioHardwareCreateAggregateDevice(parts as CFDictionary, &device), "device")
        try check(AudioDeviceCreateIOProcIDWithBlock(&loop, device, nil, Self.player(level, from: volume)), "player")
        try check(AudioDeviceStart(device, loop), "start")
    }

    func stop() {
        if device != kAudioObjectUnknown {
            if let loop {
                AudioDeviceStop(device, loop)
                AudioDeviceDestroyIOProcID(device, loop)
            }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        (tap, device, loop) = (AudioObjectID(kAudioObjectUnknown), AudioObjectID(kAudioObjectUnknown), nil)
    }

    /// Runs on the audio thread, every few milliseconds: no locks, no memory, no waiting.
    private static func player(_ level: Level, from start: Float) -> AudioDeviceIOBlock {
        let last = Level(start)
        return { _, input, _, output, _ in
            let target = level.value
            mix(input, into: output, from: last.value, to: target)
            last.value = target
        }
    }

    /// Copy the app's sound (stereo, the last of the inputs) into the output's first two
    /// channels, gliding to a new volume so it never clicks. A mono output gets both sides.
    static func mix(_ input: UnsafePointer<AudioBufferList>, into output: UnsafeMutablePointer<AudioBufferList>, from start: Float, to end: Float) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)), outputs = UnsafeMutableAudioBufferListPointer(output)
        for buffer in outputs { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        guard let source = inputs.last, let from = source.mData?.assumingMemoryBound(to: Float.self), source.mNumberChannels > 0 else { return }
        let sourceChannels = Int(source.mNumberChannels), sourceFrames = Int(source.mDataByteSize) / (MemoryLayout<Float>.size * sourceChannels)

        var side = 0   // outputs with a buffer for each channel take left, then right
        for buffer in outputs {
            guard side < 2, let to = buffer.mData?.assumingMemoryBound(to: Float.self), buffer.mNumberChannels > 0 else { continue }
            let channels = Int(buffer.mNumberChannels), frames = min(sourceFrames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels))
            guard frames > 0 else { continue }
            let step = (end - start) / Float(frames)
            let isMono = channels == 1 && outputs.count == 1
            for frame in 0..<frames {
                let volume = start + step * Float(frame + 1)
                let left = from[frame * sourceChannels], right = sourceChannels > 1 ? from[frame * sourceChannels + 1] : left
                if isMono {
                    to[frame] = (left + right) / 2 * volume
                } else if channels == 1 {
                    to[frame] = (side == 0 ? left : right) * volume
                } else {
                    to[frame * channels] = left * volume
                    to[frame * channels + 1] = right * volume
                }
            }
            side += channels
        }
    }
}
