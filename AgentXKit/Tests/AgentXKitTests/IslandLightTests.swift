import AppKit
import SwiftUI
import Testing
@testable import AgentXKit

@Suite("What the island glows in") struct IslandLightTests {
    /// `parts`: colours, and how many pixels of each.
    private func pixels(_ parts: [((UInt8, UInt8, UInt8), Int)]) -> [UInt8] {
        parts.flatMap { color, count in (0..<count).flatMap { _ in [color.0, color.1, color.2, 255] } }
    }

    @Test func theBiggerColourComesFirst() throws {
        let (first, second) = try #require(CoverColor.main(of: pixels([((230, 60, 40), 300), ((40, 60, 220), 200), ((20, 20, 20), 500)])))
        #expect(first.hue < 0.05)
        #expect(abs(second.hue - 0.65) < 0.05)
    }

    @Test func dullPartsDontHideTheColour() throws {
        let (first, _) = try #require(CoverColor.main(of: pixels([((128, 128, 128), 900), ((40, 200, 80), 100)])))
        #expect(abs(first.hue - 0.375) < 0.05)
    }

    @Test func oneColourGetsANeighbour() throws {
        let (first, second) = try #require(CoverColor.main(of: pixels([((40, 60, 220), 100)])))
        #expect(first.hue != second.hue && abs(first.hue - second.hue) < 0.1)
    }

    @Test("Without a colour it's white, not a random one", arguments: [UInt8(0), 128, 255])
    func blackAndWhite(grey: UInt8) throws {
        let (first, second) = try #require(CoverColor.main(of: pixels([((grey, grey, grey), 100)])))
        #expect(first.saturation == 0 && second.saturation == 0)
    }

    @Test func nothingAndHalfAPixel() {
        #expect(CoverColor.main(of: []) == nil)
        #expect(CoverColor.main(of: [1, 2, 3]) == nil)
        #expect(IslandLight(cover: Data("not a picture".utf8)) == nil)
    }

    @Test func numbersMatchTheSystems() {
        for (red, green, blue) in [(0.9, 0.2, 0.1), (0.1, 0.8, 0.3), (0.2, 0.3, 0.95), (0.9, 0.1, 0.8), (0.4, 0.4, 0.4), (0, 0, 0), (1, 1, 0)] {
            let ours = CoverColor(red: red, green: green, blue: blue), theirs = NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
            #expect(abs(ours.hue - theirs.hueComponent) < 0.001 && abs(ours.saturation - theirs.saturationComponent) < 0.001 && abs(ours.brightness - theirs.brightnessComponent) < 0.001)
        }
        #expect(abs(CoverColor(red: 1, green: 1, blue: 1).luminance - 1) < 0.001)
        #expect(abs(CoverColor(red: 0, green: 1, blue: 0).luminance - 0.7152) < 0.001)
        #expect(abs(CoverColor(red: 0, green: 0, blue: 1).luminance - 0.0722) < 0.001)
    }

    /// White words lie on the light: whatever the cover, they keep a contrast of 4.5 where it's strongest.
    @Test func whiteWordsStayReadable() throws {
        for step in 0..<36 {
            for saturation in [0.0, 0.3, 0.6, 1] {
                let color = CoverColor(hue: Double(step) / 36, saturation: saturation, brightness: 1)
                let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { NSColor(color.color).setFill(); $0.fill(); return true }
                let data = try #require(image.tiffRepresentation), light = try #require(IslandLight(cover: data))
                let shown = [light.first, light.second].map { side -> Double in
                    let ns = NSColor(side).usingColorSpace(.sRGB)!, part = 0.58 * light.strength
                    return CoverColor(red: ns.redComponent * part, green: ns.greenComponent * part, blue: ns.blueComponent * part).luminance
                }
                #expect(shown.allSatisfy { 1.05 / ($0 + 0.05) >= 4.5 }, "hue \(step), saturation \(saturation)")
            }
        }
    }

    @MainActor @Test func aCoverBringsItsLight() throws {
        let playing = NowPlaying()
        #expect(playing.light == .music)
        playing.receive(#"{"track":"1","title":"Song","playing":true}"#)
        let image = NSImage(size: NSSize(width: 40, height: 40), flipped: false) { NSColor.systemGreen.setFill(); $0.fill(); return true }
        let data = try #require(image.tiffRepresentation).base64EncodedString()
        playing.receive(#"{"cover":"\#(data)","track":"another"}"#)
        #expect(playing.light == .music)   // that one is over already
        playing.receive(#"{"cover":"\#(data)","track":"1"}"#)
        #expect(playing.light != .music && playing.cover != nil)
        playing.receive(#"{"track":"2","title":"Next","playing":true}"#)
        #expect(playing.light == .music && playing.cover == nil)
    }

    @MainActor @Test func eachPageHasItsOwn() {
        let scratch = ScratchDefaults("agentx-island")
        defer { scratch.remove() }
        let island = Island(defaults: scratch.defaults)
        #expect(Set(IslandPage.allCases.map(island.light(of:))).count == IslandPage.allCases.count)
        #expect(Island.light(of: .done) == .claude && Island.light(of: .failed) == .failed && Island.light(of: .meeting) == .calendar)
        #expect(island.light == nil)   // nothing's going on
    }

    @MainActor @Test func turningAnAppsRing() {
        let far = AppDial.travel
        #expect(AppDial.volume(from: 0.5, dragged: .zero) == 0.5)
        #expect(AppDial.volume(from: 0.5, dragged: CGSize(width: 0, height: -far / 4)) == 0.75)   // up
        #expect(AppDial.volume(from: 0.5, dragged: CGSize(width: far / 4, height: 0)) == 0.75)    // to the right
        #expect(AppDial.volume(from: 0.5, dragged: CGSize(width: 0, height: far * 3)) == 0)
        #expect(AppDial.volume(from: 0.5, dragged: CGSize(width: far * 3, height: 0)) == 1)
    }
}
