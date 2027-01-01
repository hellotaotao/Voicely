import CoreGraphics
import Testing
@testable import Voicely

struct LiveTranscriptFollowingTests {
    private func geometry(
        height: CGFloat, bottom: CGFloat, viewport: CGSize = CGSize(width: 390, height: 600)
    ) -> LiveTranscriptFollowing.Geometry {
        .init(contentHeight: height, viewportSize: viewport, visibleBottom: bottom)
    }

    @Test func newTextScrollsToTheEndWhileTheReaderIsThere() {
        var following = LiveTranscriptFollowing()
        let firstScrolls = following.update(from: geometry(height: 1000, bottom: 1000), to: geometry(height: 1060, bottom: 1000))
        #expect(firstScrolls)
    }

    @Test func newTextLeavesAReaderWhoScrolledUpInPlace() {
        var following = LiveTranscriptFollowing()
        let firstScrolls = following.update(from: geometry(height: 1000, bottom: 1000), to: geometry(height: 1000, bottom: 700))
        #expect(!firstScrolls)
        let secondScrolls = following.update(from: geometry(height: 1000, bottom: 700), to: geometry(height: 1060, bottom: 700))
        #expect(!secondScrolls)
        // Scrolling down without reaching the end keeps the place too.
        let thirdScrolls = following.update(from: geometry(height: 1060, bottom: 700), to: geometry(height: 1060, bottom: 800))
        #expect(!thirdScrolls)
        let fourthScrolls = following.update(from: geometry(height: 1060, bottom: 800), to: geometry(height: 1120, bottom: 800))
        #expect(!fourthScrolls)
    }

    @Test func returningToTheEndFollowsAgain() {
        var following = LiveTranscriptFollowing()
        _ = following.update(from: geometry(height: 1000, bottom: 1000), to: geometry(height: 1000, bottom: 700))
        _ = following.update(from: geometry(height: 1000, bottom: 700), to: geometry(height: 1000, bottom: 990))
        let firstScrolls = following.update(from: geometry(height: 1000, bottom: 990), to: geometry(height: 1060, bottom: 990))
        #expect(firstScrolls)
    }

    /// More text can land while the last scroll to the end is still animating.
    @Test func textArrivingMidAnimationKeepsFollowing() {
        var following = LiveTranscriptFollowing()
        let firstScrolls = following.update(from: geometry(height: 1000, bottom: 1000), to: geometry(height: 1200, bottom: 1000))
        #expect(firstScrolls)
        let secondScrolls = following.update(from: geometry(height: 1200, bottom: 1000), to: geometry(height: 1200, bottom: 1080))
        #expect(!secondScrolls)
        let thirdScrolls = following.update(from: geometry(height: 1200, bottom: 1080), to: geometry(height: 1260, bottom: 1080))
        #expect(thirdScrolls)
    }

    @Test func resizingTheWindowKeepsFollowing() {
        var following = LiveTranscriptFollowing()
        let resized = geometry(height: 1000, bottom: 700, viewport: CGSize(width: 390, height: 300))
        let firstScrolls = following.update(from: geometry(height: 1000, bottom: 1000), to: resized)
        #expect(firstScrolls)
    }
}
