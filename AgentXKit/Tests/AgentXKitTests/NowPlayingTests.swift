import Foundation
import Testing
@testable import AgentXKit

@MainActor
@Suite("Island: Now Playing")
struct NowPlayingTests {
    private let line = #"{"track":"com.google.Chrome|Song|Band|","title":"Song","artist":"Band","album":"","app":"com.google.Chrome","duration":200,"playing":true,"rate":1,"elapsed":30}"#

    @Test func readsWhatsPlaying() throws {
        let now = Date()
        guard case .track(let track) = NowPlaying.parse(line, now: now) else { Issue.record("no track"); return }
        #expect(track.title == "Song" && track.artist == "Band" && track.app == "com.google.Chrome" && track.isPlaying)
        #expect(track.position(at: now) == 30)
        #expect(track.position(at: now + 10) == 40)
        #expect(track.position(at: now + 1000) == 200)
    }

    @Test("Chrome doesn't always give a length: the helper leaves it at 0, and nothing pretends to know")
    func playsWithoutALength() throws {
        for json in [line.replacingOccurrences(of: #""duration":200"#, with: #""duration":0"#), line.replacingOccurrences(of: #""duration":200,"#, with: "")] {
            guard case .track(let track) = NowPlaying.parse(json) else { Issue.record("no track"); return }
            #expect(track.duration == 0 && track.isPlaying && track.title == "Song")
        }
    }

    @Test func standsStillWhilePaused() {
        var track = NowPlaying.Track(id: "1", title: "Song", artist: "", album: "", duration: 200, elapsed: 30, measuredAt: Date(), rate: 1, isPlaying: false, app: "")
        #expect(track.position(at: track.measuredAt + 60) == 30)
        (track.isPlaying, track.rate) = (true, 2)
        #expect(track.position(at: track.measuredAt + 10) == 50)
        (track.duration, track.rate) = (0, 0)   // no length known
        #expect(track.position(at: track.measuredAt + 1000) == 1030)
    }

    @Test func readsTheRest() {
        #expect(NowPlaying.parse(#"{"playing":false}"#) == .nothing)
        #expect(NowPlaying.parse(#"{"error":"No"}"#) == .problem("No"))
        #expect(NowPlaying.parse(#"{"cover":"aGk=","track":"1"}"#) == .cover(Data("hi".utf8), track: "1"))
        for junk in ["", "hello", "{}", "[1]", #"{"cover":"%%%","track":"1"}"#] { #expect(NowPlaying.parse(junk) == nil, "\(junk)") }
    }

    @Test func sendsPlainCommands() {
        #expect([NowPlaying.Command.toggle, .next, .previous, .seek(61.256)].map(\.line) == ["toggle", "next", "previous", "seek 61.26"])
    }
}
