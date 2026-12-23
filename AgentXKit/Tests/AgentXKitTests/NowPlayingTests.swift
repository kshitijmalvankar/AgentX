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

    @Test("Next and previous do what the player accepts", arguments: [
        ([], 0, 200, .track, .track, .next, .previous),                                       // it doesn't say
        ([0, 1, 2, 4, 5, 24], 0, 200, .track, .track, .next, .previous),                      // a song
        ([0, 1, 2, 17, 18, 24], 15, 200, .seconds(15), .seconds(15), .skip(15), .skip(-15)),  // a video in Safari
        ([0, 1, 4], 0, 200, .track, .seconds(10), .next, .seek(20)),                          // the first in a website's list
        ([0, 1, 2, 24], 0, 33, .seconds(10), .seconds(10), .seek(33), .seek(20)),             // it can only go to a position
        ([0, 1, 2], 0, 0, .none, .none, nil, nil),                                            // live
    ] as [(Set<Int>, Double, Double, NowPlaying.Step, NowPlaying.Step, NowPlaying.Command?, NowPlaying.Command?)])
    func stepsAsThePlayerCan(accepts: Set<Int>, skip: Double, duration: Double, on: NowPlaying.Step, back: NowPlaying.Step, next: NowPlaying.Command?, previous: NowPlaying.Command?) {
        let now = Date()
        let track = NowPlaying.Track(id: "1", title: "Song", artist: "", album: "", duration: duration, elapsed: 30, measuredAt: now, rate: 1, isPlaying: true, app: "", accepts: accepts, skip: skip)
        #expect(track.step(forward: true) == on && track.step(forward: false) == back)
        #expect(track.command(forward: true, at: now) == next && track.command(forward: false, at: now) == previous)
    }

    @Test func readsWhatThePlayerAccepts() throws {
        guard case .track(let track) = NowPlaying.parse(line.replacingOccurrences(of: #""rate":1"#, with: #""rate":1,"accepts":[0,17,18],"skip":15"#)) else { Issue.record("no track"); return }
        #expect(track.accepts == [0, 17, 18] && track.skip == 15)
        guard case .track(let quiet) = NowPlaying.parse(line) else { Issue.record("no track"); return }
        #expect(quiet.accepts.isEmpty && quiet.skip == 0)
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
        #expect([NowPlaying.Command.toggle, .next, .previous, .skip(-15), .seek(61.256)].map(\.line) == ["toggle", "next", "previous", "skip -15", "seek 61.26"])
    }
}
