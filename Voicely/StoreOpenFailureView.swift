//
//  StoreOpenFailureView.swift
//  Voicely
//

import SwiftUI

/// Shown in place of the note list when the notes database cannot be opened,
/// with a way to try again once the cause (usually a full disk) is dealt with.
struct StoreOpenFailureView: View {
    let error: Error
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Voicely Couldn't Open Your Notes", systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: 12) {
                Text("Make sure this device has free storage, then try again.")
                Text(error.localizedDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } actions: {
            Button("Try again", action: retry)
                .buttonStyle(.borderedProminent)
        }
        .background(VoicelyTheme.groupedBackground.ignoresSafeArea())
    }
}
