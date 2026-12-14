import Foundation
import Testing
@testable import Voicely

@Suite @MainActor
struct ContentViewDropTests {
    @Test func acceptsCommonAudioExtensions() {
        for name in ["a.m4a", "b.m4b", "c.mp3", "d.wav", "e.wave", "f.aac", "g.aif", "h.aiff", "i.caf"] {
            #expect(
                CloudStorageManager.isSupportedImportedAudioURL(URL(fileURLWithPath: "/tmp/\(name)")),
                "expected \(name) to be accepted"
            )
        }
    }

    @Test func droppedAudioKeepsItsOwnName() {
        let temp = URL(fileURLWithPath: "/tmp/Project Review.m4a")
        #expect(ContentView.droppedAudioTitle(suggestedName: "Project Review.m4a", fileURL: temp) == "Project Review")
        #expect(ContentView.droppedAudioTitle(suggestedName: "Project Review", fileURL: temp) == "Project Review")
        #expect(ContentView.droppedAudioTitle(suggestedName: nil, fileURL: temp) == "Project Review")
        #expect(ContentView.droppedAudioTitle(suggestedName: "  ", fileURL: temp) == "Project Review")
        #expect(ContentView.droppedAudioTitle(suggestedName: "Q3 1.5 review", fileURL: temp) == "Q3 1.5 review")
    }

    @Test func rejectsNonAudio() {
        for name in ["x.txt", "y.pdf", "z.png", "w.mov"] {
            #expect(
                !CloudStorageManager.isSupportedImportedAudioURL(URL(fileURLWithPath: "/tmp/\(name)")),
                "expected \(name) to be rejected"
            )
        }
    }
}
