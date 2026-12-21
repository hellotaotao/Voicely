//
//  SyncStatusView.swift
//  Voicely
//
//  Created by Tao Wang on 1/17/2025.
//

import SwiftUI

struct SyncStatusView: View {
    @EnvironmentObject var cloudManager: CloudStorageManager
    var showsCompactLabel = false
    var iconOnly = false
    @State private var showingDetail = false
    
    var body: some View {
        Button(action: {
            showingDetail = true
        }) {
            HStack(spacing: 4) {
                if iconOnly {
                    compactIcon
                        .font(.system(size: 19))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("iCloud Sync")
                        .accessibilityValue(cloudManager.getSyncStatusText())
                } else if showsCompactLabel {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                    Text("iCloud \(cloudManager.getSyncStatusText())")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                        .lineLimit(1)
                } else {
                    syncIcon
                        .font(.caption)

                    if cloudManager.isSyncing {
                        Text(cloudManager.getSyncStatusText())
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .buttonStyle(PlainButtonStyle())
        .actionSheet(isPresented: $showingDetail) {
            ActionSheet(
                title: Text("iCloud Sync"),
                message: Text(cloudManager.getSyncStatusText()),
                buttons: [
                    .default(Text("Refresh Sync")) {
                        Task {
                            await cloudManager.refreshSync()
                        }
                    },
                    .default(Text("Download All")) {
                        Task {
                            await cloudManager.forceDownloadAll()
                        }
                    },
                    .cancel()
                ]
            )
        }
    }
    
    @ViewBuilder
    private var compactIcon: some View {
        switch cloudManager.syncStatus {
        case .idle:
            Image(systemName: "checkmark.icloud")
                .foregroundStyle(VoicelyTheme.textSecondary)
        default:
            syncIcon
        }
    }

    private var statusColor: Color {
        switch cloudManager.syncStatus {
        case .idle: VoicelyTheme.accent
        case .checking: VoicelyTheme.warningText
        case .uploading, .downloading: VoicelyTheme.speaker3
        case .error: VoicelyTheme.record
        }
    }

    @ViewBuilder
    private var syncIcon: some View {
        switch cloudManager.syncStatus {
        case .idle:
            Image(systemName: "icloud.fill")
                .foregroundColor(.green)
                
        case .checking:
            Image(systemName: "icloud")
                .foregroundColor(.orange)
                
        case .uploading(_):
            Image(systemName: "icloud.and.arrow.up")
                .foregroundColor(.blue)
                
        case .downloading(_):
            Image(systemName: "icloud.and.arrow.down")
                .foregroundColor(.blue)
                
        case .error(_):
            Image(systemName: "icloud.slash")
                .foregroundColor(.red)
        }
    }
}

#Preview {
    SyncStatusView()
        .environmentObject(CloudStorageManager.shared)
}
