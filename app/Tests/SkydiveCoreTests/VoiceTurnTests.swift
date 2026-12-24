import Foundation
import Testing
@testable import SkydiveCore

struct VoiceTurnTests {
    func chunk(_ level: Int16) -> Data {
        Array(repeating: level.littleEndian, count: 960).withUnsafeBytes { Data($0) }
    }

    @Test func silenceAndShortClicksDoNotSubmit() {
        var d = VoiceTurnDetector()
        for i in 0..<100 {
            #expect(d.consume(chunk(i % 20 == 0 ? 5000 : 45)) == .quiet)
        }
        #expect(d.consume(Data([1])) == .quiet)
    }

    @Test func pausesKeepWordsTogetherAndNewUtterancesSeparate() {
        var d = VoiceTurnDetector()
        for _ in 0..<3 {
            for _ in 0..<21 { _ = d.consume(chunk(45)) }
            for _ in 0..<7 { _ = d.consume(chunk(5000)) }
            for _ in 0..<12 { #expect(d.consume(chunk(0)) == .speech) }
            for _ in 0..<11 { #expect(d.consume(chunk(5000)) == .speech) }
            for _ in 0..<16 { #expect(d.consume(chunk(0)) == .speech) }
            guard case .utterance(let clip) = d.consume(chunk(0)) else {
                Issue.record("Missing completed turn"); return
            }
            #expect(clip.count >= 47 * 1920)
            #expect(clip.count < 60 * 1920)
        }
    }

    @Test func longMonologueIsNeverSplitIntoActions() {
        var d = VoiceTurnDetector()
        var tooLong = 0, submitted = 0
        for i in 0..<980 {
            switch d.consume(chunk(i < 930 ? 4500 : 0)) {
            case .tooLong: tooLong += 1
            case .utterance: submitted += 1
            default: break
            }
        }
        #expect(tooLong == 1 && submitted == 0)
    }

    @Test func floatingBarUsesTheSameTopEdgeAndClampsOnSecondaryDisplay() {
        let v = CGRect(x: -1775, y: -312, width: 1680, height: 1000)
        for height in [106.0, 370, 810] {
            let s = CGSize(width: 456, height: height)
            let r = CGRect(origin: CommandBox.searchOrigin(size: s, visibleFrame: v), size: s)
            #expect(v.contains(r))
            #expect(r.midX == v.midX)
            if height < 700 { #expect(r.maxY == v.maxY - 280) }
        }
    }
}
