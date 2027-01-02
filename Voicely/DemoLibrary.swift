//
//  DemoLibrary.swift
//  Voicely
//
//  Debug-only sample library for screenshots. scripts/demo-library builds
//  library.json and the audio it points to; launching the Debug app with
//  VOICELY_DEMO_DIR set inserts those invented notes into the in-memory store.
//

#if DEBUG
import Foundation
import SwiftData
import UIKit

enum DemoLibrary {
    /// Elapsed time of the demo note shown mid-recording, if the library has one.
    @MainActor static private(set) var recordingElapsedSeconds: TimeInterval?

    private struct Library: Decodable {
        var folders: [Folder]
        var notes: [Note]
    }

    private struct Folder: Decodable {
        var slot: Int
        var name: String
        var colorIndex: Int
    }

    private struct Note: Decodable {
        var title: String
        var hoursAgo: Double
        var folderSlot: Int
        var engine: String
        var audioFile: String?
        var durationSeconds: Double?
        /// Shows the note mid-recording, this many seconds in, with its text as the live transcript.
        var recordingSeconds: Double?
        /// Names for the speaker numbers below, keyed by the number as a string.
        var speakerNames: [String: String]?
        /// Shows the note as a transcription that failed, keeping any text it has.
        var failed: Bool?
        /// Shows the note claimed by another device that stopped reporting this many hours ago.
        var stalledElsewhereHours: Double?
        var sentences: [Sentence]
    }

    private struct Sentence: Decodable {
        var text: String
        var start: TimeInterval?
        var end: TimeInterval?
        /// Speaker number (1, 2, ...) when the note shows speaker labels.
        var speaker: Int?
    }

    @MainActor
    static func seed(into context: ModelContext) {
        guard let path = ProcessInfo.processInfo.environment["VOICELY_DEMO_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let library: Library
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent("library.json"))
            library = try JSONDecoder().decode(Library.self, from: data)
        } catch {
            debugLog("❌ [Demo] Could not read library.json in \(path): \(error)")
            return
        }

        for folder in library.folders {
            context.insert(NoteFolder(slot: folder.slot, name: folder.name, colorIndex: folder.colorIndex))
        }

        // The note shown mid-recording only joins the library for recording screenshots.
        let showsRecording = ProcessInfo.processInfo.environment["VOICELY_DEMO_RECORDING"] == "1"
        for item in library.notes where item.recordingSeconds == nil || showsRecording {
            let audioPath = item.audioFile.map { directory.appendingPathComponent($0).path } ?? ""
            let note = VoiceNote(title: item.title, audioFilePath: audioPath)
            note.titleWasManuallyEdited = true
            note.timestamp = Date().addingTimeInterval(-item.hoursAgo * 3600)
            note.folderSlot = item.folderSlot

            var builder = TranscriptSpanBuilder()
            var text = ""
            for sentence in item.sentences {
                if !text.isEmpty { text += " " }
                text += sentence.text
                if let start = sentence.start, let end = sentence.end {
                    builder.append(sentence.text, start: start, end: end)
                }
            }
            let spans = item.sentences.allSatisfy { $0.start != nil } ? builder.spans : nil
            note.transcriptionModelIdentifier = modelIdentifier(for: item.engine)
            if let elapsed = item.recordingSeconds {
                // Still recording: no duration yet, and the transcript is the live one.
                note.duration = 0
                note.setTranscript(text, spans: spans)
                if spans != nil, let speakers = speakerTranscript(for: item, audioPath: audioPath) {
                    note.setSpeakerTranscript(speakers)
                }
                note.isTranscribing = true
                recordingElapsedSeconds = elapsed
            } else if item.failed == true {
                note.duration = item.durationSeconds ?? 0
                if !text.isEmpty { note.setTranscript(text, spans: spans) }
                note.completeTranscription()
                note.transcriptionOutcome = .failed
            } else {
                note.duration = item.durationSeconds ?? item.sentences.last?.end ?? 0
                note.setTranscript(text, spans: spans)
                note.completeTranscription()
                if spans != nil, let speakers = speakerTranscript(for: item, audioPath: audioPath) {
                    note.setSpeakerTranscript(speakers)
                }
            }
            if let hours = item.stalledElsewhereHours {
                let lastSign = Date().addingTimeInterval(-hours * 3600)
                note.claimTranscription(ownerDeviceID: "demo-other-device", attemptID: "demo-stalled",
                                        queuedAt: lastSign, leaseExpiresAt: lastSign)
            }
            context.insert(note)
        }

        do {
            try context.save()
            debugLog("✅ [Demo] Seeded \(library.notes.count) sample notes")
        } catch {
            debugLog("❌ [Demo] Could not save sample notes: \(error)")
        }
        scheduleSnapshot()
    }

    /// With VOICELY_DEMO_SNAPSHOT set, draws the key window into that PNG once the UI has
    /// settled and quits. Lets the Mac build take its own store screenshot without
    /// screen-recording access.
    @MainActor
    private static func scheduleSnapshot() {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["VOICELY_DEMO_SNAPSHOT"] else { return }
        let delay = environment["VOICELY_DEMO_SNAPSHOT_DELAY"].flatMap(Double.init) ?? 8
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
            guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else {
                debugLog("❌ [Demo] No window to snapshot")
                exit(1)
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            do {
                try image.pngData()?.write(to: URL(fileURLWithPath: path))
                debugLog("✅ [Demo] Snapshot written to \(path)")
                exit(0)
            } catch {
                debugLog("❌ [Demo] Could not write snapshot: \(error)")
                exit(1)
            }
        }
    }

    /// One label unit per sentence; the joining space belongs to the sentence before it.
    private static func speakerTranscript(for item: Note, audioPath: String) -> SpeakerTranscript? {
        guard item.sentences.allSatisfy({ $0.speaker != nil && $0.start != nil }) else { return nil }
        let units = item.sentences.enumerated().map { index, sentence in
            let separator = index < item.sentences.count - 1 ? 1 : 0
            return SpeakerTranscript.Unit(length: sentence.text.utf16.count + separator,
                                          start: sentence.start, speaker: sentence.speaker)
        }
        let names = item.speakerNames?.reduce(into: [Int: String]()) { result, entry in
            if let id = Int(entry.key) { result[id] = entry.value }
        }
        return SpeakerTranscript(audioPath: audioPath, units: units, customNames: names)
    }

    private static func modelIdentifier(for engine: String) -> String {
        switch engine {
        case "parakeet": EnglishStretchRouting.parakeetOnlyModelIdentifier
        case "mixed": EnglishStretchRouting.modelIdentifier(afterParakeet: nil)
        default: Qwen3Backend.current.modelIdentifier
        }
    }
}
#endif
