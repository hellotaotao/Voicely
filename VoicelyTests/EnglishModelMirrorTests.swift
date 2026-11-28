import Foundation
import Testing
@testable import Voicely

struct EnglishModelMirrorTests {
    private static func makeModel(in parent: URL, weight: UInt8 = 1) throws -> URL {
        let model = parent.appendingPathComponent("staged/EnglishSpeechModel", isDirectory: true)
        let weights = model.appendingPathComponent("Encoder.mlmodelc/weights", isDirectory: true)
        try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
        try Data("{\"0\":\"a\"}".utf8).write(to: model.appendingPathComponent("parakeet_vocab.json"))
        // Larger than both hashed edges, so a change in the middle goes unseen
        // and one at the end does not.
        var bytes = Data(repeating: 7, count: 300_000)
        bytes[bytes.count - 1] = weight
        try bytes.write(to: weights.appendingPathComponent("weight.bin"))
        return model
    }

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func isComplete(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("parakeet_vocab.json").path)
            && FileManager.default.fileExists(atPath: directory.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin").path)
    }

    @Test func theFirstCallCopiesAndLaterCallsReuseTheSameFolder() throws {
        let temp = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let staged = try Self.makeModel(in: temp)
        let root = temp.appendingPathComponent("mirror", isDirectory: true)

        let first = try EnglishModelMirror.mirror(staged, into: root, isComplete: Self.isComplete)
        #expect(first.copied)
        #expect(Self.isComplete(first.directory))
        #expect(try Data(contentsOf: first.directory.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin"))
                == Data(contentsOf: staged.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin")))

        // The same path every launch, so the Neural Engine's compile is kept.
        let second = try EnglishModelMirror.mirror(staged, into: root, isComplete: Self.isComplete)
        #expect(!second.copied)
        #expect(second.directory == first.directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [first.directory.lastPathComponent])
    }

    @Test func aNewModelVersionReplacesTheOldCopyEvenAtTheSameSize() throws {
        let temp = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = temp.appendingPathComponent("mirror", isDirectory: true)
        let staged = try Self.makeModel(in: temp, weight: 1)
        let old = try EnglishModelMirror.mirror(staged, into: root, isComplete: Self.isComplete)

        _ = try Self.makeModel(in: temp, weight: 2)
        let new = try EnglishModelMirror.mirror(staged, into: root, isComplete: Self.isComplete)

        #expect(new.copied)
        #expect(new.directory != old.directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [new.directory.lastPathComponent])
    }

    @Test func aCopyLeftIncompleteOrHalfDoneIsMadeAgain() throws {
        let temp = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = temp.appendingPathComponent("mirror", isDirectory: true)
        let staged = try Self.makeModel(in: temp)
        let first = try EnglishModelMirror.mirror(staged, into: root, isComplete: Self.isComplete)
        try FileManager.default.removeItem(at: first.directory.appendingPathComponent("parakeet_vocab.json"))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".incoming-crashed", isDirectory: true), withIntermediateDirectories: true)

        let again = try EnglishModelMirror.mirror(staged, into: root, isComplete: Self.isComplete)

        #expect(again.copied)
        #expect(Self.isComplete(again.directory))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [again.directory.lastPathComponent])
    }

    @Test func aSourceThatIsNotAModelLeavesNothingBehind() throws {
        let temp = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = temp.appendingPathComponent("mirror", isDirectory: true)
        let staged = try Self.makeModel(in: temp)

        #expect(throws: (any Error).self) {
            try EnglishModelMirror.mirror(staged, into: root, isComplete: { _ in false })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
