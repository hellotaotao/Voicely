import AVFoundation
import Foundation
import SwiftData

/// The exact audio time and the corresponding text boundary. The final
/// kept span may be partial when the user adjusts a cut on the waveform.
struct TranscriptTrimCut: Equatable, Sendable {
    var keptSpans: Int
    var time: TimeInterval
    var partialLength: Int? = nil
}

/// The transcript, timeline and speaker labels that remain after a cut.
struct TranscriptTrimResult: Equatable, Sendable {
    var text: String
    var spans: [TranscriptSpan]
    var speakers: SpeakerTranscript?
}

enum TranscriptTrim {
    /// Ignore very short tails when generating automatic suggestions.
    static let minimumRemoved: TimeInterval = 1
    /// Audio kept after the last timed word, whose end time can be early.
    static let lastWordPadding: TimeInterval = 0.5

    /// Candidate cuts at complete span boundaries, earliest first. The audio ends where
    /// the kept text ends, so silence between the last kept slice and the next
    /// one goes too; the last cut removes only audio after the last words.
    ///
    /// Spans may carry Parakeet's word times. Its words are shared out to
    /// slices by their midpoints, so a kept word can run past its slice's end;
    /// the audio then runs on to the end of that word. And a Parakeet slice
    /// that ends the recording runs to the end of the file, silence included,
    /// so after the last words the cut goes by the last word instead.
    static func cuts(spans: [TranscriptSpan], duration: TimeInterval) -> [TranscriptTrimCut] {
        guard !spans.isEmpty, duration.isFinite, duration > 0 else { return [] }
        var cuts: [TranscriptTrimCut] = []
        var keptEnd: TimeInterval = 0
        var wordsEnd: TimeInterval = 0
        for kept in 1...spans.count {
            let previousEnd = keptEnd
            let span = spans[kept - 1]
            keptEnd = max(keptEnd, span.end)
            let lastWord = span.wordTimings?.map(\.end).max()
            wordsEnd = max(wordsEnd, lastWord ?? 0)
            let time: TimeInterval
            if kept < spans.count {
                time = max(min(keptEnd, spans[kept].start), wordsEnd)
            } else if let lastWord {
                time = max(previousEnd, wordsEnd, min(keptEnd, lastWord + lastWordPadding))
            } else {
                time = keptEnd
            }
            guard time > 0, duration - time >= minimumRemoved else { continue }
            cuts.append(TranscriptTrimCut(keptSpans: kept, time: time))
        }
        return cuts
    }

    /// The cut that removes only audio after the last words, if any.
    static func afterLastWords(in cuts: [TranscriptTrimCut], spans: [TranscriptSpan]) -> TranscriptTrimCut? {
        cuts.last.flatMap { $0.keptSpans == spans.count ? $0 : nil }
    }

    /// UTF-16 length of the text the cut keeps, before the line break that
    /// joined it to the removed text is dropped.
    static func keptLength(of cut: TranscriptTrimCut, spans: [TranscriptSpan]) -> Int {
        let prefix = spans.prefix(cut.keptSpans)
        guard let last = prefix.last else { return 0 }
        return prefix.dropLast().reduce(cut.partialLength ?? last.length) { $0 + $1.length }
    }

    private static func validBoundary(_ cut: TranscriptTrimCut, spans: [TranscriptSpan], text: String) -> Bool {
        guard cut.time.isFinite, cut.time > 0, (0...spans.count).contains(cut.keptSpans) else { return false }
        guard let partial = cut.partialLength else { return true }
        guard cut.keptSpans > 0, (1..<spans[cut.keptSpans - 1].length).contains(partial) else { return false }
        let offset = keptLength(of: cut, spans: spans)
        return Range(NSRange(location: 0, length: offset), in: text) != nil
    }

    static func apply(_ cut: TranscriptTrimCut, text: String, spans: [TranscriptSpan],
                      speakers: SpeakerTranscript?, audioPath: String) -> TranscriptTrimResult? {
        guard TranscriptTimeline.fits(spans, text), (1...spans.count).contains(cut.keptSpans) else { return nil }
        let source = text as NSString
        guard validBoundary(cut, spans: spans, text: text) else { return nil }
        var length = keptLength(of: cut, spans: spans)
        if length < source.length {
            // Do not retain the separator before a removed word or sentence.
            while length > 0, let scalar = UnicodeScalar(source.character(at: length - 1)),
                  CharacterSet.whitespacesAndNewlines.contains(scalar) {
                length -= 1
            }
        }
        guard length > 0 else { return nil }
        let kept = source.substring(to: length)
        // Nothing kept may point past the end of the new audio.
        let keptSpans = truncated(spans, to: length).map { span -> TranscriptSpan in
            var span = span
            span.start = min(span.start, cut.time)
            span.end = min(span.end, cut.time)
            if let words = span.wordTimings {
                let clamped = words.filter { $0.start < cut.time }.map { word -> TranscriptWordTiming in
                    var word = word
                    word.end = min(word.end, cut.time)
                    return word
                }
                span.wordTimings = clamped.isEmpty ? nil : clamped
            }
            return span
        }
        guard TranscriptTimeline.fits(keptSpans, kept) else { return nil }
        var keptSpeakers = speakers.map { speakers -> SpeakerTranscript in
            var copy = speakers
            copy.audioPath = audioPath
            copy.units = truncated(speakers.units, to: length).map { unit in
                var unit = unit
                unit.start = unit.start.map { min($0, cut.time) }
                return unit
            }
            return copy
        }
        if keptSpeakers?.fits(text: kept, audioPath: audioPath) != true { keptSpeakers = nil }
        return TranscriptTrimResult(text: kept, spans: keptSpans, speakers: keptSpeakers)
    }

    /// What a split moves to the new recording: the text from the cut on,
    /// with its times counted from the cut.
    static func tail(_ cut: TranscriptTrimCut, text: String, spans: [TranscriptSpan],
                     speakers: SpeakerTranscript?, audioPath: String) -> TranscriptTrimResult? {
        guard TranscriptTimeline.fits(spans, text), validBoundary(cut, spans: spans, text: text) else { return nil }
        let source = text as NSString
        let start = keptLength(of: cut, spans: spans)
        guard start < source.length else { return nil }
        let moved = source.substring(from: start)
        let shift = { (time: TimeInterval) in max(0, time - cut.time) }
        let first = cut.keptSpans - (cut.partialLength == nil ? 0 : 1)
        let movedSpans = spans[first...].indices.map { index -> TranscriptSpan in
            var span = spans[index]
            if index == first, let removed = cut.partialLength {
                span.length -= removed
                span.start = min(span.end, max(span.start, cut.time))
                let words = span.wordTimings?.compactMap { word -> TranscriptWordTiming? in
                    let skipped = max(0, removed - word.offset)
                    guard skipped < word.length else { return nil }
                    var rebased = word
                    rebased.offset = max(0, word.offset - removed)
                    rebased.length -= skipped
                    return rebased
                }
                span.wordTimings = words?.isEmpty == true ? nil : words
            }
            span.start = shift(span.start)
            span.end = shift(span.end)
            span.wordTimings = span.wordTimings?.map { word in
                var word = word
                word.start = shift(word.start)
                word.end = shift(word.end)
                return word
            }
            return span
        }
        guard TranscriptTimeline.fits(movedSpans, moved) else { return nil }
        var movedSpeakers = speakers.map { speakers -> SpeakerTranscript in
            var copy = speakers
            copy.audioPath = audioPath
            var units: [SpeakerTranscript.Unit] = []
            var offset = 0
            for var unit in speakers.units {
                let end = offset + unit.length
                defer { offset = end }
                guard end > start else { continue }
                if offset < start {
                    // A label that runs across the cut starts again with the new text.
                    unit.length = end - start
                }
                unit.start = unit.start.map(shift)
                units.append(unit)
            }
            copy.units = units
            return copy
        }
        if movedSpeakers?.fits(text: moved, audioPath: audioPath) != true
            || movedSpeakers?.units.contains(where: { $0.speaker != nil }) != true {
            movedSpeakers = nil
        }
        return TranscriptTrimResult(text: moved, spans: movedSpans, speakers: movedSpeakers)
    }

    private static func truncated(_ spans: [TranscriptSpan], to length: Int) -> [TranscriptSpan] {
        var result: [TranscriptSpan] = []
        var offset = 0
        for var span in spans where offset < length {
            let remaining = length - offset
            offset += span.length
            if span.length > remaining {
                span.length = remaining
                if let words = span.wordTimings?.filter({ $0.offset + $0.length <= remaining }) {
                    span.wordTimings = words.isEmpty ? nil : words
                }
            }
            result.append(span)
        }
        return result
    }

    private static func truncated(_ units: [SpeakerTranscript.Unit], to length: Int) -> [SpeakerTranscript.Unit] {
        var result: [SpeakerTranscript.Unit] = []
        var offset = 0
        for var unit in units where offset < length {
            unit.length = min(unit.length, length - offset)
            offset += unit.length
            result.append(unit)
        }
        return result
    }
}

// MARK: - Audio

enum AudioTrimExport {
    enum ExportError: LocalizedError {
        case failed

        var errorDescription: String? {
            String(localized: "The trimmed audio could not be saved.")
        }
    }

    /// Writes the first `duration` seconds of `source` to `destination` and
    /// returns the length written. AAC packets are copied as they are when
    /// possible, which takes a moment even for hours of audio.
    nonisolated static func writePrefix(of source: URL, to destination: URL,
                                        duration: TimeInterval) async throws -> TimeInterval {
        try await write(of: source, to: destination, from: 0, duration: duration)
    }

    /// Writes everything from `start` on, for a split.
    nonisolated static func writeSuffix(of source: URL, to destination: URL,
                                        from start: TimeInterval) async throws -> TimeInterval {
        let total = try await AVURLAsset(url: source).load(.duration).seconds
        guard total.isFinite, total - start > 0 else { throw ExportError.failed }
        return try await write(of: source, to: destination, from: start, duration: total - start)
    }

    private nonisolated static func write(of source: URL, to destination: URL, from start: TimeInterval,
                                          duration: TimeInterval) async throws -> TimeInterval {
        let asset = AVURLAsset(url: source)
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 16_000),
                                duration: CMTime(seconds: duration, preferredTimescale: 16_000))
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] {
            try? FileManager.default.removeItem(at: destination)
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            session.timeRange = range
            do {
                try await session.export(to: destination, as: .m4a)
                let written = try await AVURLAsset(url: destination).load(.duration).seconds
                // Accept a packet or so of slack either way.
                if written.isFinite, written > 0, abs(written - duration) < 0.5 { return written }
                debugLog("⚠️ [AudioTrim] \(preset) wrote \(written) s of \(duration) s")
            } catch {
                debugLog("⚠️ [AudioTrim] \(preset) export failed: \(error)")
            }
        }
        try? FileManager.default.removeItem(at: destination)
        throw ExportError.failed
    }
}

// MARK: - Undo

/// What a note was before it was trimmed. The removed audio stays in its
/// original file for `retention`, so the trim can be undone on this device.
struct AudioTrimRecord: Codable, Equatable, Sendable {
    var noteID: UUID
    var originalAudioPath: String
    var originalDuration: TimeInterval
    var originalTranscription: String
    var originalTimeline: Data?
    var originalTimestamp: Date?
    /// The note's audio after the trim; undo is offered only while the note
    /// still plays this file.
    var trimmedAudioPath: String
    var trimmedAt: Date
    /// Recordings split off this one; undo takes them back.
    var splitNotes: [SplitNote]?

    struct SplitNote: Codable, Equatable, Sendable {
        var noteID: UUID
        var audioPath: String
    }

    static let retention: TimeInterval = 7 * 24 * 60 * 60

    var expiresAt: Date { trimmedAt.addingTimeInterval(Self.retention) }
}

/// One record per note, in Application Support: the undo is local to the
/// device that trimmed, and nothing new goes into the synced store.
struct AudioTrimArchive {
    let directory: URL

    init(directory: URL = AudioTrimArchive.defaultDirectory) {
        self.directory = directory
    }

    static var defaultDirectory: URL {
        // Demo runs and tests never write next to the user's data.
        AppRuntime.applicationSupportDirectory.appendingPathComponent("AudioTrims", isDirectory: true)
    }

    private func url(for noteID: UUID) -> URL {
        directory.appendingPathComponent("\(noteID.uuidString).json")
    }

    func record(for noteID: UUID) -> AudioTrimRecord? {
        guard let data = try? Data(contentsOf: url(for: noteID)) else { return nil }
        return try? JSONDecoder().decode(AudioTrimRecord.self, from: data)
    }

    func save(_ record: AudioTrimRecord) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: url(for: record.noteID), options: .atomic)
    }

    func remove(for noteID: UUID) {
        try? FileManager.default.removeItem(at: url(for: noteID))
    }

    func allRecords() -> [AudioTrimRecord] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url in
            guard url.pathExtension == "json", let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(AudioTrimRecord.self, from: data)
        }
    }

    /// Records past their retention, and the original audio each one may now
    /// delete: none that a note still plays.
    func expired(at now: Date, audioInUse: Set<String>) -> [(record: AudioTrimRecord, deletesAudio: Bool)] {
        allRecords().filter { $0.expiresAt <= now }.map { ($0, !audioInUse.contains($0.originalAudioPath)) }
    }
}

// MARK: - Applying to a note

extension VoiceNote {
    /// Points the note at its trimmed audio, with the text, timeline and
    /// speaker labels that remain bound to that file.
    func applyTrim(_ result: TranscriptTrimResult, audioPath: String, duration: TimeInterval) {
        audioFilePath = audioPath
        self.duration = duration
        setTranscript(result.text, spans: result.spans)
        if let speakers = result.speakers { setSpeakerTranscript(speakers) }
    }

    /// Puts back exactly what the note held before it was trimmed.
    func restore(from record: AudioTrimRecord) {
        audioFilePath = record.originalAudioPath
        duration = record.originalDuration
        transcription = record.originalTranscription
        transcriptSpansData = record.originalTimeline
        if let timestamp = record.originalTimestamp { self.timestamp = timestamp }
    }
}

enum AudioTrimError: LocalizedError, Equatable {
    case audioUnavailable
    case changed
    case couldNotSave
    case originalMissing

    var errorDescription: String? {
        switch self {
        case .audioUnavailable:
            String(localized: "The audio is not on this device yet. Try again once it has downloaded.")
        case .changed:
            String(localized: "The note changed while it was being trimmed. Nothing was trimmed.")
        case .couldNotSave:
            String(localized: "The trimmed note could not be saved. Nothing was trimmed.")
        case .originalMissing:
            String(localized: "The removed audio is no longer on this device, so the trim cannot be undone.")
        }
    }
}

@MainActor
enum AudioTrimmer {
    enum Action: Sendable {
        case start, end, split
    }

    /// Trims the note's recording and transcript at `cut`. With `.split`
    /// the part after the cut becomes a new recording instead of going away.
    /// The original audio file is kept for undo; a second trim keeps the first
    /// original, so undo always returns the whole recording. `canCommit` is
    /// asked again once the audio is written, so a transcription that started
    /// meanwhile wins. Returns the split-off recording.
    @discardableResult
    static func trim(_ note: VoiceNote, at cut: TranscriptTrimCut, action: Action = .end,
                     storage: CloudStorageManager = .shared,
                     archive: AudioTrimArchive = AudioTrimArchive(),
                     now: Date = Date(),
                     canCommit: () -> Bool = { true }) async throws -> VoiceNote? {
        let audioPath = note.audioFilePath
        let text = note.transcription
        let timeline = note.transcriptSpansData
        let duration = note.duration
        let timestamp = note.timestamp
        let speakers = note.speakerTranscript
        guard let context = note.modelContext, !audioPath.isEmpty, let spans = note.transcriptSpans,
              action == .start || TranscriptTrim.apply(cut, text: text, spans: spans, speakers: nil,
                                                       audioPath: audioPath) != nil,
              action == .end || TranscriptTrim.tail(cut, text: text, spans: spans, speakers: nil,
                                               audioPath: audioPath) != nil else {
            throw AudioTrimError.changed
        }
        guard let source = await storage.prepareFileForReading(at: audioPath) else {
            throw AudioTrimError.audioUnavailable
        }
        // Demo notes play files outside the audio folder; keep their trims out of it too.
        let isolated = AppRuntime.isIsolatedFromUserData
        func newFile() -> URL {
            isolated
                ? FileManager.default.temporaryDirectory.appendingPathComponent("trimmed_\(UUID().uuidString).m4a")
                : storage.generateAudioFilename()
        }
        func path(of url: URL) -> String { isolated ? url.path : url.lastPathComponent }
        let destination = newFile()
        let written = action == .start
            ? try await AudioTrimExport.writeSuffix(of: source, to: destination, from: cut.time)
            : try await AudioTrimExport.writePrefix(of: source, to: destination, duration: cut.time)
        let newPath = path(of: destination)
        var tailFile: (url: URL, duration: TimeInterval)?
        if action == .split {
            let url = newFile()
            do {
                tailFile = (url, try await AudioTrimExport.writeSuffix(of: source, to: url, from: cut.time))
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }
        func removeWrittenFiles() {
            try? FileManager.default.removeItem(at: destination)
            if let tailFile { try? FileManager.default.removeItem(at: tailFile.url) }
        }

        let tailResult = tailFile.flatMap {
            TranscriptTrim.tail(cut, text: text, spans: spans, speakers: speakers, audioPath: path(of: $0.url))
        }
        let result = action == .start
            ? TranscriptTrim.tail(cut, text: text, spans: spans, speakers: speakers, audioPath: newPath)
            : TranscriptTrim.apply(cut, text: text, spans: spans, speakers: speakers, audioPath: newPath)
        guard !note.isDeleted, canCommit(), note.audioFilePath == audioPath, note.transcription == text,
              note.transcriptSpansData == timeline, note.timestamp == timestamp,
              (action == .split) == (tailResult != nil), let result else {
            removeWrittenFiles()
            throw AudioTrimError.changed
        }

        var tailNote: VoiceNote?
        if let tailFile, let tailResult {
            let split = VoiceNote(audioFilePath: path(of: tailFile.url))
            split.timestamp = note.timestamp.addingTimeInterval(cut.time)
            split.folderSlot = note.folderSlot
            split.transcriptionModelIdentifier = note.transcriptionModelIdentifier
            split.applyTrim(tailResult, audioPath: split.audioFilePath, duration: tailFile.duration)
            split.completeTranscription()
            tailNote = split
        }

        // The undo record goes first: a trim that lands without one could not
        // be undone. A record whose trim never lands is harmless, since expiry
        // never deletes audio a note still plays. An earlier trim of the same
        // note keeps its original; the audio in between then goes.
        let previous = archive.record(for: note.id)
        let earlier = previous.flatMap { $0.trimmedAudioPath == audioPath ? $0 : nil }
        var record = earlier ?? AudioTrimRecord(
            noteID: note.id, originalAudioPath: audioPath, originalDuration: duration,
            originalTranscription: text, originalTimeline: timeline, trimmedAudioPath: newPath, trimmedAt: now)
        // Older records were made by end trims, which never moved the timestamp.
        if record.originalTimestamp == nil { record.originalTimestamp = timestamp }
        record.trimmedAudioPath = newPath
        record.trimmedAt = now
        if let tailNote {
            record.splitNotes = (record.splitNotes ?? []) + [.init(noteID: tailNote.id, audioPath: tailNote.audioFilePath)]
        }
        do {
            try archive.save(record)
        } catch {
            removeWrittenFiles()
            throw AudioTrimError.couldNotSave
        }

        note.applyTrim(result, audioPath: newPath, duration: written)
        if action == .start { note.timestamp = timestamp.addingTimeInterval(cut.time) }
        if let tailNote { context.insert(tailNote) }
        do {
            try context.save()
        } catch {
            note.audioFilePath = audioPath
            note.duration = duration
            note.transcription = text
            note.transcriptSpansData = timeline
            note.timestamp = timestamp
            if let tailNote { context.delete(tailNote) }
            if let previous { try? archive.save(previous) } else { archive.remove(for: note.id) }
            removeWrittenFiles()
            throw AudioTrimError.couldNotSave
        }
        if earlier != nil { _ = storage.deleteFile(at: audioPath) }
        return tailNote
    }

    /// The undo record for the audio the note plays now.
    static func undoRecord(for note: VoiceNote, archive: AudioTrimArchive = AudioTrimArchive(),
                           now: Date = Date()) -> AudioTrimRecord? {
        guard let record = archive.record(for: note.id), record.trimmedAudioPath == note.audioFilePath,
              record.expiresAt > now else { return nil }
        return record
    }

    /// `willDelete` runs for each split-off recording before it is deleted,
    /// so whatever is transcribing it can stop first.
    static func undo(_ note: VoiceNote, storage: CloudStorageManager = .shared,
                     archive: AudioTrimArchive = AudioTrimArchive(),
                     willDelete: (VoiceNote) -> Void = { _ in }) throws {
        guard let record = undoRecord(for: note, archive: archive), let context = note.modelContext else {
            throw AudioTrimError.changed
        }
        guard !storage.isAudioPermanentlyMissing(at: record.originalAudioPath),
              !storage.audioIsAbsentFromDevice(at: record.originalAudioPath) else {
            throw AudioTrimError.originalMissing
        }
        let trimmed = (note.audioFilePath, note.duration, note.transcription, note.transcriptSpansData, note.timestamp)
        note.restore(from: record)
        do {
            try context.save()
        } catch {
            (note.audioFilePath, note.duration, note.transcription, note.transcriptSpansData, note.timestamp) = trimmed
            throw AudioTrimError.couldNotSave
        }
        archive.remove(for: note.id)
        _ = storage.deleteFile(at: record.trimmedAudioPath)
        // The split-off recordings go back into this one.
        for other in splitNotes(of: record, in: context) {
            let path = other.audioFilePath
            willDelete(other)
            context.delete(other)
            _ = storage.deleteFile(at: path)
        }
        try? context.save()
    }

    /// The recordings split off a trimmed note that undo would delete. One
    /// trimmed since, or deleted, is left alone.
    static func splitNotes(of record: AudioTrimRecord, in context: ModelContext) -> [VoiceNote] {
        (record.splitNotes ?? []).flatMap { split -> [VoiceNote] in
            let id = split.noteID
            let matches = (try? context.fetch(FetchDescriptor<VoiceNote>(predicate: #Predicate { $0.id == id }))) ?? []
            return matches.filter { $0.audioFilePath == split.audioPath }
        }
    }

    /// Deletes removed audio past its retention. Run when the library loads.
    static func purgeExpired(audioInUse: Set<String>, storage: CloudStorageManager = .shared,
                             archive: AudioTrimArchive = AudioTrimArchive(), now: Date = Date()) {
        for (record, deletesAudio) in archive.expired(at: now, audioInUse: audioInUse) {
            if deletesAudio { _ = storage.deleteFile(at: record.originalAudioPath) }
            archive.remove(for: record.noteID)
        }
    }

    /// A deleted note takes the audio its trim removed with it.
    static func discard(noteID: UUID, storage: CloudStorageManager = .shared,
                        archive: AudioTrimArchive = AudioTrimArchive()) {
        guard let record = archive.record(for: noteID) else { return }
        _ = storage.deleteFile(at: record.originalAudioPath)
        archive.remove(for: noteID)
    }
}

// MARK: - Preview

extension SpeakerTranscriptPresentation {
    /// What a trim that keeps the first `location` characters of the source
    /// text removes on screen: through to the end, including the speaker
    /// heading or uncertain tag that only introduces the removed text.
    func trimmedDisplayRange(fromSource location: Int, sourceLength: Int) -> NSRange? {
        guard location < sourceLength else { return nil }
        let removed = displayRange(for: NSRange(location: location, length: sourceLength - location))
        guard removed.length > 0 else { return nil }
        var start = removed.location
        // A heading sits on its own line right before its turn's text.
        if let heading = headings.last(where: { NSMaxRange($0) < start }), start - NSMaxRange(heading) <= 1 {
            start = heading.location
        }
        // A tag is followed by one space before the words it marks.
        if let tag = inlineUncertainTags.last(where: { NSMaxRange($0) <= start }), start - NSMaxRange(tag) <= 1 {
            start = tag.location
        }
        return NSRange(location: start, length: (text as NSString).length - start)
    }
}
