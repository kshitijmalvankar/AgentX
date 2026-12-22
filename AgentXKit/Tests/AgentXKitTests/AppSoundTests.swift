import CoreAudio
import Foundation
import Testing
@testable import AgentXKit

@Suite("Island: each app's sound")
struct AppSoundTests {
    /// `player`'s mixing with plain arrays: buffers of interleaved samples in, the same out.
    private func mix(_ input: [Float], channels: UInt32, outputs: [(channels: UInt32, frames: Int)], from: Float, to: Float) -> [[Float]] {
        var source = input
        var targets = outputs.map { [Float](repeating: 9, count: Int($0.channels) * $0.frames) }
        source.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: channels, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            let out = AudioBufferList.allocate(maximumBuffers: outputs.count)
            defer { free(out.unsafeMutablePointer) }
            let memory = targets.map { target in
                let copy = UnsafeMutableBufferPointer<Float>.allocate(capacity: target.count)
                _ = copy.initialize(from: target)
                return copy
            }
            for (n, part) in memory.enumerated() {
                out[n] = AudioBuffer(mNumberChannels: outputs[n].channels, mDataByteSize: UInt32(part.count * 4), mData: part.baseAddress)
            }
            AppTap.mix(&list, into: out.unsafeMutablePointer, from: from, to: to)
            targets = memory.map(Array.init)
            memory.forEach { $0.deallocate() }
        }
        return targets
    }

    @Test func playsAtItsVolume() {
        #expect(mix([1, -1, 0.5, -0.5], channels: 2, outputs: [(2, 2)], from: 0.5, to: 0.5) == [[0.5, -0.5, 0.25, -0.25]])
        #expect(mix([1, -1, 1, -1], channels: 2, outputs: [(2, 2)], from: 0, to: 0) == [[0, 0, 0, 0]])
    }

    @Test func glidesToANewVolume() {
        #expect(mix([1, 1, 1, 1], channels: 1, outputs: [(2, 4)], from: 0, to: 1) == [[0.25, 0.25, 0.5, 0.5, 0.75, 0.75, 1, 1]])
    }

    @Test func fitsAnyOutput() {
        // More channels than two: the rest stay silent.
        #expect(mix([1, 0.5], channels: 2, outputs: [(4, 1)], from: 1, to: 1) == [[1, 0.5, 0, 0]])
        // A buffer for each channel.
        #expect(mix([1, 0.5, 1, 0.5], channels: 2, outputs: [(1, 2), (1, 2)], from: 1, to: 1) == [[1, 1], [0.5, 0.5]])
        // One speaker gets both sides.
        #expect(mix([1, 0.5], channels: 2, outputs: [(1, 1)], from: 1, to: 1) == [[0.75]])
        // Less sound than there's room for: silence, never old noise.
        #expect(mix([1, 1], channels: 2, outputs: [(2, 3)], from: 1, to: 1) == [[1, 1, 0, 0, 0, 0]])
        #expect(mix([], channels: 2, outputs: [(2, 1)], from: 1, to: 1) == [[0, 0]])
    }

    @Test func anUntouchedAppIsLeftAlone() {
        #expect(SoundMixer.Choice().isUntouched)
        #expect(!SoundMixer.Choice(volume: 0.5).isUntouched)
        #expect(!SoundMixer.Choice(output: "BT-1").isUntouched)
        #expect(SoundMixer.Choice(volume: 1, isMuted: true).level == 0)
        #expect(SoundMixer.Choice.loudness(1) == 1 && SoundMixer.Choice.loudness(0) == 0 && SoundMixer.Choice.loudness(0.5) == 0.25)
    }

    @Test @MainActor func tellsOutputsApart() {
        #expect(SoundMixer.kind(transport: kAudioDeviceTransportTypeBuiltIn, id: "BuiltInSpeakerDevice", name: "MacBook Air Speakers") == .speakers)
        #expect(SoundMixer.kind(transport: kAudioDeviceTransportTypeBuiltIn, id: "BuiltInHeadphoneOutputDevice", name: "External Headphones") == .headphones)
        #expect(SoundMixer.kind(transport: kAudioDeviceTransportTypeBluetooth, id: "AA-BB", name: "AirPods Pro") == .bluetooth)
        // The devices apps make for themselves (AgentX's own among them) aren't places to play.
        #expect(SoundMixer.kind(transport: kAudioDeviceTransportTypeAggregate, id: "x", name: "AgentX volume") == nil)
    }
}
