//
//  CloudStorageManager.swift
//  Voicely
//
//  Created by Tao Wang on 1/6/2025.
//

import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct ImportedAudioFile {
    let filePath: String
    let title: String
    let fileURL: URL
}

enum AudioImportError: LocalizedError {
    case unsupportedFileType(URL)
    case copyFailed(Error)

    var errorDescription: String? {
        switch self {
        case .unsupportedFileType(let url):
            return String(localized: "Unsupported audio file type: \(url.lastPathComponent)")
        case .copyFailed(let error):
            return String(localized: "Failed to import audio file: \(error.localizedDescription)")
        }
    }
}

@MainActor
class CloudStorageManager: ObservableObject {
    static let shared = CloudStorageManager()
    private static let localToCloudMigrationDefaultsKey = "VoicelyLocalToCloudMigrationV1"
    
    @Published var isCloudEnabled = false
    @Published var isSyncing = false
    @Published var syncStatus: SyncStatus = .idle
    @Published var pendingUploads = 0
    @Published var pendingDownloads = 0
    
    private let fileManager = FileManager.default
    private let cloudContainerIdentifier = "iCloud.com.hellotaotao.Voicely"
    private let audioDirectoryName = "AudioRecordings"
    // Sync audio files via iCloud Documents to keep data consistent across devices.
    private let syncAudioFiles = true

    /// The iCloud audio folder once known. Code that needs it before the
    /// lookup started at launch is done waits for the lookup.
    private var resolvedCloudURL: URL?
    private var cloudContainerURL: URL? {
        resolveCloudContainerIfPending()
        return resolvedCloudURL
    }
    /// `isCloudEnabled` with the iCloud lookup finished: the published value
    /// reads false until then.
    private var cloudSyncEnabled: Bool {
        resolveCloudContainerIfPending()
        return isCloudEnabled
    }
    private var pendingCloudLookup: UbiquityContainerLookup?
    private var localContainerURL: URL?
    private var metadataQuery: NSMetadataQuery?
    private var syncStatusUpdateTask: Task<Void, Never>?
    /// Holds the migration flag; tests pass their own.
    private let defaults: UserDefaults
    
    enum SyncStatus: Equatable {
        case idle
        case checking
        case uploading(Int)
        case downloading(Int) 
        case error(String)
    }
    
    private init() {
        defaults = .standard
        setupLocalContainer()
        guard !AppRuntime.isIsolatedFromUserData else { return }
        startCloudContainerLookup()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(iCloudIdentityDidChange),
            name: .NSUbiquityIdentityDidChange,
            object: nil
        )
    }

    @objc private func iCloudIdentityDidChange() {
        Task { @MainActor in
            let wasEnabled = cloudSyncEnabled
            ensuredDirectoryPaths.removeAll()
            startCloudContainerLookup()
            await cloudContainerReady()
            if isCloudEnabled && !wasEnabled {
                await migrateLocalFilesToCloudIfNeeded()
            }
        }
    }

#if DEBUG
    init(
        testLocalContainerURL: URL,
        testCloudContainerURL: URL? = nil,
        testCloudEnabled: Bool = false,
        testDefaults: UserDefaults = UserDefaults(suiteName: "CloudStorageManagerTests")!
    ) {
        defaults = testDefaults
        localContainerURL = testLocalContainerURL
        resolvedCloudURL = testCloudContainerURL
        isCloudEnabled = testCloudEnabled
    }
#endif

    private func setupLocalContainer() {
        // Tests run inside the app's own sandbox. Audio they record in its
        // Documents folder would be moved into the user's iCloud by the next
        // launch's migration, so each test process records into a scratch folder.
        if AppRuntime.isRunningTests {
            localContainerURL = Self.makeTestAudioDirectory(
                in: fileManager.temporaryDirectory.appendingPathComponent("VoicelyTestAudio", isDirectory: true)
            )
            return
        }
        let localURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        localContainerURL = localURL
        debugLog("Local audio directory: \(localURL.path)")
    }

    /// Makes a new folder for one test process under `root`. Folders not
    /// touched for a day are left over from earlier runs and are deleted;
    /// younger ones may belong to a run still going in another process.
    nonisolated static func makeTestAudioDirectory(in root: URL, now: Date = Date()) -> URL {
        let fileManager = FileManager.default
        let staleBefore = now.addingTimeInterval(-24 * 60 * 60)
        let leftovers = (try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for folder in leftovers {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < staleBefore {
                try? fileManager.removeItem(at: folder)
            }
        }
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
    
    /// Asks for the iCloud container off the main thread: Apple notes the
    /// first call can take a while, and on the main thread at launch it
    /// counts against the time the system gives the app to show its window.
    private func startCloudContainerLookup() {
        guard syncAudioFiles else {
            applyCloudContainer(nil)
            debugLog("iCloud audio sync disabled - using local storage only")
            return
        }
        debugLog("🔍 [DEBUG] Attempting to setup iCloud container with identifier: \(cloudContainerIdentifier)")
        let identifier = cloudContainerIdentifier
        let directoryName = audioDirectoryName
        let lookup = UbiquityContainerLookup {
            guard let url = FileManager.default.url(forUbiquityContainerIdentifier: identifier) else { return nil }
            let cloudURL = url.appendingPathComponent("Documents/\(directoryName)", isDirectory: true)
            try? FileManager.default.createDirectory(at: cloudURL, withIntermediateDirectories: true)
            return cloudURL
        }
        pendingCloudLookup = lookup
        Task { @MainActor [weak self] in
            let url = await lookup.value()
            guard let self, self.pendingCloudLookup === lookup else { return }
            self.applyCloudContainer(url)
        }
    }

    /// Waits on the main thread for a lookup still under way. Only code that
    /// needs the folder before the lookup is done gets here.
    private func resolveCloudContainerIfPending() {
        guard let lookup = pendingCloudLookup else { return }
        applyCloudContainer(lookup.wait())
    }

    /// Returns once the iCloud lookup started last is done, without blocking.
    func cloudContainerReady() async {
        while let lookup = pendingCloudLookup {
            let url = await lookup.value()
            if pendingCloudLookup === lookup { applyCloudContainer(url) }
        }
    }

    private func applyCloudContainer(_ cloudURL: URL?) {
        pendingCloudLookup = nil
        if let cloudURL {
            resolvedCloudURL = cloudURL
            isCloudEnabled = true
            debugLog("✅ [DEBUG] Cloud audio directory path: \(cloudURL.path)")
            createDirectoryIfNeeded(at: cloudURL, excludeFromBackup: false)
            checkiCloudAccountStatus()
            setupMetadataQuery()
        } else {
            if syncAudioFiles {
                debugLog("❌ [DEBUG] Failed to obtain iCloud container URL (iCloud Drive off, signed out, or entitlements)")
            }
            tearDownMetadataQuery()
            isCloudEnabled = false
            resolvedCloudURL = nil
            defaults.removeObject(forKey: Self.localToCloudMigrationDefaultsKey)
        }
    }
    
    private func checkiCloudAccountStatus() {
        debugLog("🔍 [DEBUG] Checking iCloud account status...")
        
        FileManager.default.ubiquityIdentityToken != nil ?
            debugLog("✅ [DEBUG] iCloud account is available and signed in") :
            debugLog("⚠️ [DEBUG] iCloud account token is nil - user may not be signed in")
    }

    private var ensuredDirectoryPaths: Set<String> = []

    private func createDirectoryIfNeeded(at url: URL, excludeFromBackup: Bool) {
        // Hot paths call this once per file access; skip the repeated
        // filesystem existence checks after the directory is known good.
        guard !ensuredDirectoryPaths.contains(url.path) else { return }

        var directoryReady = true
        if !fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
                debugLog("Created audio directory: \(url.path)")
            } catch {
                debugLog("Failed to create audio directory: \(error)")
                directoryReady = false
            }
        }

        if directoryReady {
            ensuredDirectoryPaths.insert(url.path)
        }

        if excludeFromBackup {
            var mutableURL = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            do {
                try mutableURL.setResourceValues(values)
            } catch {
                debugLog("Failed to exclude audio directory from backup: \(error)")
            }
        }
    }
    
    // Get the appropriate directory for storing audio files
    func getAudioStorageDirectory() -> URL {
        if syncAudioFiles, cloudSyncEnabled, let cloudURL = cloudContainerURL {
            createDirectoryIfNeeded(at: cloudURL, excludeFromBackup: false)
            return cloudURL
        }

        if let localURL = localContainerURL {
            createDirectoryIfNeeded(at: localURL, excludeFromBackup: false)
            return localURL
        }

        // Fallback to local documents directory
        return fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    
    // Generate a unique filename for audio recording
    func generateAudioFilename() -> URL {
        let directory = getAudioStorageDirectory()
        let filename = "recording_\(Date().timeIntervalSince1970).m4a"
        return directory.appendingPathComponent(filename)
    }

    static func isSupportedImportedAudioURL(_ url: URL) -> Bool {
        let fileExtension = url.pathExtension.lowercased()
        if supportedImportedAudioFileExtensions.contains(fileExtension) {
            return true
        }

        if let type = UTType(filenameExtension: fileExtension), type.conforms(to: .audio) {
            return true
        }

        if let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
           contentType.conforms(to: .audio) {
            return true
        }

        return false
    }

    func importAudioFile(from sourceURL: URL) throws -> ImportedAudioFile {
        let accessedSecurityScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessedSecurityScope {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        guard Self.isSupportedImportedAudioURL(sourceURL) else {
            throw AudioImportError.unsupportedFileType(sourceURL)
        }

        let destinationDirectory = getAudioStorageDirectory()
        createDirectoryIfNeeded(at: destinationDirectory, excludeFromBackup: false)

        let destinationURL = importedAudioDestinationURL(for: sourceURL, in: destinationDirectory)
        var coordinationError: NSError?
        var copyError: Error?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            readingItemAt: sourceURL,
            options: [.withoutChanges],
            error: &coordinationError
        ) { readableURL in
            do {
                try fileManager.copyItem(at: readableURL, to: destinationURL)
            } catch {
                copyError = error
            }
        }

        if let coordinationError {
            throw AudioImportError.copyFailed(coordinationError)
        }

        if let copyError {
            throw AudioImportError.copyFailed(copyError)
        }

        guard fileManager.fileExists(atPath: destinationURL.path) else {
            throw AudioImportError.copyFailed(CocoaError(.fileNoSuchFile))
        }

        return ImportedAudioFile(
            filePath: destinationURL.lastPathComponent,
            title: importedAudioTitle(for: sourceURL),
            fileURL: destinationURL
        )
    }

    private static let supportedImportedAudioFileExtensions: Set<String> = [
        "aac",
        "aif",
        "aiff",
        "caf",
        "m4a",
        "m4b",
        "mp3",
        "wav",
        "wave"
    ]

    private func importedAudioDestinationURL(for sourceURL: URL, in directory: URL) -> URL {
        let title = importedAudioTitle(for: sourceURL)
        let baseName = sanitizedImportedAudioBaseName(title)
        let fileExtension = normalizedAudioFileExtension(for: sourceURL)
        let filename = "\(baseName)_\(UUID().uuidString).\(fileExtension)"
        return directory.appendingPathComponent(filename)
    }

    private func importedAudioTitle(for sourceURL: URL) -> String {
        let title = sourceURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? String(localized: "Imported Audio") : title
    }

    private func normalizedAudioFileExtension(for sourceURL: URL) -> String {
        let fileExtension = sourceURL.pathExtension.lowercased()
        return fileExtension.isEmpty ? "m4a" : fileExtension
    }

    private func sanitizedImportedAudioBaseName(_ title: String) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/\\?%*|\"<>:")
            .union(.newlines)
            .union(.controlCharacters)
        let parts = title
            .components(separatedBy: invalidCharacters)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let sanitizedTitle = parts.joined(separator: " ")
        return sanitizedTitle.isEmpty ? String(localized: "Imported Audio") : sanitizedTitle
    }
    
    // Move local audio files to iCloud, once per iCloud enablement.
    func migrateLocalFilesToCloudIfNeeded() async {
        await cloudContainerReady()
        guard syncAudioFiles, isCloudEnabled, let cloudURL = resolvedCloudURL else { return }

        if defaults.bool(forKey: Self.localToCloudMigrationDefaultsKey) {
            return
        }

        let localURL = localContainerURL ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]

        do {
            let report = try await Task.detached(priority: .utility) {
                try Self.performLocalToCloudMigration(localURL: localURL, cloudURL: cloudURL)
            }.value

            defaults.set(true, forKey: Self.localToCloudMigrationDefaultsKey)

            if report.migratedCount > 0 {
                debugLog("Migrated \(report.migratedCount) legacy local file(s) to iCloud")
            } else {
                debugLog("🔍 [DEBUG] No legacy local audio files needed migration")
            }
        } catch {
            debugLog("Failed to migrate files: \(error)")
        }
    }
    
    // Get the full URL for a file
    func getFileURL(for path: String) -> URL? {
        guard !path.isEmpty else {
            debugLog("⚠️ [DEBUG] getFileURL called with empty path")
            return nil
        }
        
        debugLog("🔍 [DEBUG] Getting file URL for path: \(path)")
        
        // If it's already a full path, convert to URL
        if path.starts(with: "/") {
            let url = URL(fileURLWithPath: path)
            // Check if the file exists at this absolute path
            if fileManager.fileExists(atPath: url.path) {
                debugLog("✅ [DEBUG] File exists at absolute path: \(url.path)")
                return url
            } else {
                debugLog("⚠️ [DEBUG] File NOT found at absolute path: \(url.path)")
                debugLog("🔍 [DEBUG] Trying as filename in current storage directory...")
                // File doesn't exist at absolute path, try as filename in current storage directory
                let filename = url.lastPathComponent
                let alternativeURL = getAudioStorageDirectory().appendingPathComponent(filename)
                debugLog("🔍 [DEBUG] Alternative URL: \(alternativeURL.path)")
                return alternativeURL
            }
        }
        
        // Otherwise, construct the URL from filename
        let directory = getAudioStorageDirectory()
        let resultURL = directory.appendingPathComponent(path)
        debugLog("🔍 [DEBUG] Constructed URL from filename: \(resultURL.path)")

#if DEBUG
        // Diagnostic only — attribute reads on iCloud paths can block, so the
        // check must not ship in release builds.
        do {
            let attributes = try fileManager.attributesOfItem(atPath: resultURL.path)
            debugLog("✅ [DEBUG] File accessible, size: \(attributes[.size] ?? "unknown") bytes")
        } catch {
            debugLog("⚠️ [DEBUG] File access check failed: \(error.localizedDescription)")
            if (error as NSError).code == 257 {
                debugLog("❌ [DEBUG] Permission denied (Error 257) - iCloud sync issue detected")
            }
        }
#endif

        return resultURL
    }
    
    // Start downloading a file from iCloud if needed
    func startDownloadingFromCloud(url: URL) {
        guard syncAudioFiles, cloudSyncEnabled else {
            debugLog("🔍 [DEBUG] Skipping iCloud download check (syncAudioFiles: \(syncAudioFiles), isCloudEnabled: \(isCloudEnabled))")
            return
        }

        guard isCloudManagedURL(url) else {
            return
        }
        
        debugLog("🔍 [DEBUG] Checking iCloud download status for: \(url.lastPathComponent)")
        
        do {
            guard fileManager.fileExists(atPath: url.path) else {
                // Placeholder-only item: the resource-value check below would
                // throw because the materialised file does not exist yet.
                try fileManager.startDownloadingUbiquitousItem(at: url)
                debugLog("Started downloading file from iCloud: \(url.lastPathComponent)")
                return
            }

            var isDownloaded: AnyObject?
            try (url as NSURL).getResourceValue(&isDownloaded, forKey: .ubiquitousItemDownloadingStatusKey)
            
            if let status = isDownloaded as? String {
                debugLog("🔍 [DEBUG] iCloud download status: \(status)")
                
                if status != URLUbiquitousItemDownloadingStatus.current.rawValue {
                    debugLog("⬇️ [DEBUG] File not fully downloaded, starting download...")
                    try fileManager.startDownloadingUbiquitousItem(at: url)
                    debugLog("Started downloading file from iCloud: \(url.lastPathComponent)")
                } else {
                    debugLog("✅ [DEBUG] File already downloaded from iCloud")
                }
            } else {
                debugLog("⚠️ [DEBUG] Could not determine iCloud download status")
            }
        } catch {
            debugLog("❌ [DEBUG] Error checking download status: \(error)")
            if (error as NSError).code == 257 {
                debugLog("❌ [DEBUG] Permission denied (Error 257) accessing iCloud file")
            }
        }
    }

    func prepareFileForReading(at path: String, timeout: TimeInterval = 90) async -> URL? {
        guard let url = getFileURL(for: path) else { return nil }

        guard !isAudioFileMissing(at: url) else {
            debugLog("❌ [DEBUG] Audio file missing: \(url.lastPathComponent)")
            return nil
        }

        startDownloadingFromCloud(url: url)

        guard isCloudManagedURL(url) else {
            return isFileReadyForReading(url) ? url : nil
        }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled {
                return nil
            }
            if isFileReadyForReading(url) {
                debugLog("✅ [DEBUG] File ready for reading: \(url.lastPathComponent)")
                return url
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        if Task.isCancelled {
            return nil
        }

        if isFileReadyForReading(url) {
            debugLog("✅ [DEBUG] File ready for reading after wait: \(url.lastPathComponent)")
            return url
        }

        debugLog("❌ [DEBUG] Timed out waiting for file to become readable: \(url.lastPathComponent)")
        return nil
    }

    func isFileReadyForPlayback(at url: URL) -> Bool {
        isFileReadyForReading(url)
    }

    /// The audio is in iCloud but not readable on this device yet, so reading
    /// it needs the network. That includes a file iCloud has not announced
    /// here yet, not even as a placeholder: the note's text syncs through
    /// CloudKit and can arrive before its audio does.
    func audioNeedsDownload(at path: String) -> Bool {
        guard let url = getFileURL(for: path), isCloudManagedURL(url) else { return false }
        return !isFileReadyForReading(url)
    }

    /// The audio is on an iCloud path and this device has neither the file
    /// nor iCloud's placeholder for it, so there is nothing to download yet.
    func audioIsAbsentFromDevice(at path: String) -> Bool {
        guard let url = getFileURL(for: path), isCloudManagedURL(url) else { return false }
        return isAudioFileMissing(at: url)
    }

    func isAudioFileMissing(at url: URL) -> Bool {
        if fileManager.fileExists(atPath: url.path) {
            return false
        }
        // A not-yet-downloaded iCloud item exists locally only as a
        // ".<name>.icloud" placeholder; treat it as present so download can start.
        return !fileManager.fileExists(atPath: Self.cloudPlaceholderURL(for: url).path)
    }

    /// Only explicit local absence is terminal; cloud discovery may still be pending.
    func isAudioPermanentlyMissing(at path: String) -> Bool {
        guard !path.isEmpty else { return false }
        let isAbsolute = path.hasPrefix("/")
        guard isAbsolute || (!cloudSyncEnabled && cloudContainerURL == nil) else { return false }
        guard let resolvedURL = getFileURL(for: path) else { return false }
        let url = isAbsolute ? URL(fileURLWithPath: path) : resolvedURL
        let isCloudPath = url.path.contains("/Mobile Documents/") || cloudContainerURL.map {
            url.path.hasPrefix($0.path + "/") || url.path == $0.path
        } == true
        guard !isCloudPath else { return false }
        // A moved file (including a cloud placeholder) can still be recovered.
        if resolvedURL != url,
           fileManager.fileExists(atPath: resolvedURL.path)
            || fileManager.fileExists(atPath: Self.cloudPlaceholderURL(for: resolvedURL).path) {
            return false
        }
        for candidate in [url, Self.cloudPlaceholderURL(for: url)] {
            do {
                _ = try fileManager.attributesOfItem(atPath: candidate.path)
                return false
            } catch {
                let error = error as NSError
                // Permission errors and unavailable metadata are not proof of absence.
                guard error.domain == NSCocoaErrorDomain,
                      error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError else {
                    return false
                }
            }
        }
        return true
    }

    static func cloudPlaceholderURL(for url: URL) -> URL {
        url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).icloud")
    }
    
    // Delete a file from storage. Candidate resolution happens on the main
    // actor; the filesystem work runs detached so deletes never block the UI.
    @discardableResult
    func deleteFile(at path: String) -> Task<Void, Never>? {
        let candidateURLs = deletionCandidateURLs(for: path)
        guard !candidateURLs.isEmpty else { return nil }

        return Task.detached(priority: .utility) {
            let fileManager = FileManager.default
            var deletedPaths: [String] = []
            for url in candidateURLs where fileManager.fileExists(atPath: url.path) {
                do {
                    try fileManager.removeItem(at: url)
                    deletedPaths.append(url.path)
                } catch {
                    debugLog("Failed to delete file at \(url.path): \(error)")
                }
            }

            if deletedPaths.isEmpty {
                debugLog("No audio file found to delete for path: \(path)")
            } else {
                debugLog("Deleted file(s): \(deletedPaths.joined(separator: ", "))")
            }
        }
    }
    
    // MARK: - Sync Status Monitoring
    
    private func tearDownMetadataQuery() {
        if let oldQuery = metadataQuery {
            oldQuery.stop()
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidUpdate, object: oldQuery)
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidFinishGathering, object: oldQuery)
            metadataQuery = nil
        }

        syncStatusUpdateTask?.cancel()
        syncStatusUpdateTask = nil
    }

    private func setupMetadataQuery() {
        tearDownMetadataQuery()

        guard syncAudioFiles, isCloudEnabled, let cloudURL = resolvedCloudURL else { return }

        metadataQuery = NSMetadataQuery()
        metadataQuery?.searchScopes = [cloudURL]
        metadataQuery?.predicate = NSPredicate(
            format: "(%K LIKE[c] '*.m4a') OR (%K LIKE[c] '*.wav')",
            NSMetadataItemFSNameKey,
            NSMetadataItemFSNameKey
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(metadataQueryDidUpdate),
            name: .NSMetadataQueryDidUpdate,
            object: metadataQuery
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(metadataQueryDidFinishGathering),
            name: .NSMetadataQueryDidFinishGathering,
            object: metadataQuery
        )

        metadataQuery?.start()
    }
    
    @objc private func metadataQueryDidUpdate() {
        scheduleSyncStatusUpdate()
    }
    
    @objc private func metadataQueryDidFinishGathering() {
        scheduleSyncStatusUpdate()
    }

    private func scheduleSyncStatusUpdate() {
        syncStatusUpdateTask?.cancel()
        syncStatusUpdateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.updateSyncStatus()
        }
    }
    
    private func updateSyncStatus() {
        guard let query = metadataQuery else { return }

        query.disableUpdates()
        defer { query.enableUpdates() }

        var uploading = 0
        var downloading = 0
        var hasErrors = false

        for i in 0..<query.resultCount {
            guard let item = query.result(at: i) as? NSMetadataItem else { continue }

            let attrs = item.values(forAttributes: [
                NSMetadataUbiquitousItemDownloadingStatusKey,
                NSMetadataUbiquitousItemIsUploadedKey,
                NSMetadataUbiquitousItemHasUnresolvedConflictsKey
            ])

            if let downloadStatus = attrs?[NSMetadataUbiquitousItemDownloadingStatusKey] as? String,
               downloadStatus == URLUbiquitousItemDownloadingStatus.notDownloaded.rawValue {
                downloading += 1
            }
            if let isUploaded = attrs?[NSMetadataUbiquitousItemIsUploadedKey] as? Bool, !isUploaded {
                uploading += 1
            }
            if let hasConflict = attrs?[NSMetadataUbiquitousItemHasUnresolvedConflictsKey] as? Bool, hasConflict {
                hasErrors = true
            }
        }

        let newStatus: SyncStatus
        if hasErrors {
            newStatus = .error("Sync conflicts detected")
        } else if uploading > 0 {
            newStatus = .uploading(uploading)
        } else if downloading > 0 {
            newStatus = .downloading(downloading)
        } else {
            newStatus = .idle
        }

        let newIsSyncing = uploading > 0 || downloading > 0
        guard pendingUploads != uploading
            || pendingDownloads != downloading
            || syncStatus != newStatus
            || isSyncing != newIsSyncing else {
            return
        }

        pendingUploads = uploading
        pendingDownloads = downloading
        syncStatus = newStatus
        isSyncing = newIsSyncing
    }
    
    // MARK: - Manual Sync Triggers
    
    func refreshSync() async {
        await cloudContainerReady()
        guard isCloudEnabled else { return }
        
        await MainActor.run {
            syncStatus = .checking
        }

        guard let metadataQuery else {
            syncStatus = .idle
            return
        }

        if !metadataQuery.isStarted {
            metadataQuery.start()
        }

        scheduleSyncStatusUpdate()

        // Give iCloud a short window to report fresh metadata, then force one immediate read.
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        updateSyncStatus()
    }
    
    func forceDownloadAll() async {
        await cloudContainerReady()
        guard syncAudioFiles, isCloudEnabled, let containerURL = resolvedCloudURL else { return }
        
        do {
            let contents = try fileManager.contentsOfDirectory(at: containerURL, includingPropertiesForKeys: [
                .ubiquitousItemDownloadingStatusKey
            ])
            
            for url in contents {
                var downloadStatus: AnyObject?
                try (url as NSURL).getResourceValue(&downloadStatus, forKey: .ubiquitousItemDownloadingStatusKey)
                
                if let status = downloadStatus as? String,
                   status == URLUbiquitousItemDownloadingStatus.notDownloaded.rawValue {
                    try fileManager.startDownloadingUbiquitousItem(at: url)
                    debugLog("Triggered download for: \(url.lastPathComponent)")
                }
            }
        } catch {
            debugLog("Error forcing downloads: \(error)")
        }
    }
    
    func getSyncStatusText() -> String {
        switch syncStatus {
        case .idle:
            return String(localized: "Synced")
        case .checking:
            return String(localized: "Checking...")
        case .uploading(let count):
            return String(localized: "Uploading \(count) files")
        case .downloading(let count):
            return String(localized: "Downloading \(count) files")
        case .error(let message):
            return String(localized: "Error: \(message)")
        }
    }
    
    deinit {
        syncStatusUpdateTask?.cancel()
        metadataQuery?.stop()
        NotificationCenter.default.removeObserver(self)
    }
}

private extension CloudStorageManager {
    struct LocalToCloudMigrationReport: Sendable {
        let migratedCount: Int
    }

    nonisolated static func performLocalToCloudMigration(localURL: URL, cloudURL: URL) throws -> LocalToCloudMigrationReport {
        let fileManager = FileManager.default
        let localFiles = try fileManager.contentsOfDirectory(
            at: localURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        var migratedCount = 0
        for file in localFiles {
            let ext = file.pathExtension.lowercased()
            guard ext == "wav" || ext == "m4a" else {
                continue
            }

            let cloudDestination = cloudURL.appendingPathComponent(file.lastPathComponent)
            if fileManager.fileExists(atPath: cloudDestination.path) {
                continue
            }

            try fileManager.moveItem(at: file, to: cloudDestination)
            migratedCount += 1
        }

        return LocalToCloudMigrationReport(migratedCount: migratedCount)
    }

    func deletionCandidateURLs(for path: String) -> [URL] {
        guard !path.isEmpty else { return [] }

        let nsPath = path as NSString
        let filename = nsPath.lastPathComponent
        var candidateURLs: [URL] = []
        var seenPaths = Set<String>()

        func append(_ url: URL?) {
            guard let url else { return }
            let normalizedURL = url.standardizedFileURL
            guard seenPaths.insert(normalizedURL.path).inserted else { return }
            candidateURLs.append(normalizedURL)
        }

        if nsPath.isAbsolutePath {
            append(URL(fileURLWithPath: path))
        }

        guard !filename.isEmpty else {
            return candidateURLs
        }

        append(localContainerURL?.appendingPathComponent(filename))
        append(cloudContainerURL?.appendingPathComponent(filename))
        append(getAudioStorageDirectory().appendingPathComponent(filename))

        return candidateURLs
    }

    func isCloudManagedURL(_ url: URL) -> Bool {
        guard syncAudioFiles, cloudSyncEnabled, let cloudContainerURL else {
            return false
        }
        return url.path.hasPrefix(cloudContainerURL.path)
    }

    func isFileReadyForReading(_ url: URL) -> Bool {
        guard fileManager.fileExists(atPath: url.path) else {
            return false
        }

        guard fileManager.isReadableFile(atPath: url.path) else {
            return false
        }

        guard isCloudManagedURL(url) else {
            return true
        }

        do {
            var downloadStatus: AnyObject?
            try (url as NSURL).getResourceValue(&downloadStatus, forKey: .ubiquitousItemDownloadingStatusKey)

            guard let status = downloadStatus as? String else {
                return true
            }

            return status == URLUbiquitousItemDownloadingStatus.current.rawValue
        } catch {
            debugLog("❌ [DEBUG] Failed to inspect iCloud download status for \(url.lastPathComponent): \(error)")
            return false
        }
    }
}

/// One `url(forUbiquityContainerIdentifier:)` call made on a background
/// queue. The main thread can wait for the answer when it must have it, or
/// await it.
final class UbiquityContainerLookup: @unchecked Sendable {
    private let condition = NSCondition()
    private var answer: URL??

    init(lookup: @escaping @Sendable () -> URL?) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let url = lookup()
            condition.lock()
            answer = .some(url)
            condition.broadcast()
            condition.unlock()
        }
    }

    func wait() -> URL? {
        condition.lock()
        defer { condition.unlock() }
        while answer == nil { condition.wait() }
        return answer ?? nil
    }

    func value() async -> URL? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                continuation.resume(returning: wait())
            }
        }
    }
}
