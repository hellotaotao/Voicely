//
//  AppRuntime.swift
//  Voicely
//
//  Created by Codex on 3/12/2026.
//

import Foundation

enum AppRuntime {
    static var isRunningTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        let injectedLibraries = environment["DYLD_INSERT_LIBRARIES"] ?? ""

        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCInjectBundleInto"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCODE_TEST_PLAN_NAME"] != nil
            || injectedLibraries.contains("XCTest")
            || injectedLibraries.contains("libXCTestBundleInject")
            || NSClassFromString("XCTestCase") != nil
    }

    /// Debug-only launch for screenshots: an in-memory library of invented
    /// notes read from `VOICELY_DEMO_DIR` (built by scripts/demo-library).
    static var isDemoMode: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["VOICELY_DEMO_DIR"] != nil
        #else
        false
        #endif
    }

    /// Tests and demo mode keep the library in memory and never touch the
    /// user's notes, audio files or iCloud.
    static var isIsolatedFromUserData: Bool {
        isRunningTests || isDemoMode
    }

    /// Application Support, or for tests and demo runs a scratch folder of this
    /// process's own: recovery code deletes files it finds there that no note
    /// claims, and the notes of an isolated run are never the user's.
    static var applicationSupportDirectory: URL {
        isIsolatedFromUserData
            ? isolatedSupportDirectory
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private static let isolatedSupportDirectory: URL = {
        let fileManager = FileManager.default
        let parent = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("IsolatedRuns", isDirectory: true)
        // Folders of earlier runs; a run in progress elsewhere is younger than a day.
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for url in (try? fileManager.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            if let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate, created < cutoff {
                try? fileManager.removeItem(at: url)
            }
        }
        let directory = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()
}
