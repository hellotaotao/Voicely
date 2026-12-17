//
//  LibraryHeaderView.swift
//  Voicely
//

import SwiftUI

struct LibraryTitleHeader: View {
    let style: MainScreenStyle
    @ObservedObject private var serifLoader = SerifFontLoader.shared

    var body: some View {
        let _ = serifLoader.revision
        VStack(alignment: .leading, spacing: 2) {
            if style == .cards {
                (Text(Date().formatted(.dateTime.month(.abbreviated).day()))
                 + Text(verbatim: " · ")
                 + Text(Date().formatted(.dateTime.weekday(.wide))))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(VoicelyTheme.textSecondary)
            }
            Text("Voicely")
                .font(VoicelyTypography.libraryTitle(style: style))
                .foregroundStyle(VoicelyTheme.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LibrarySearchBar: View {
    @Binding var text: String
    var prompt: String = String(localized: "Search recordings and transcripts")
    var height: CGFloat = 44
    var cornerRadius: CGFloat = 14

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(VoicelyTheme.textSecondary)

            TextField("", text: $text, prompt: Text(prompt).foregroundColor(VoicelyTheme.textSecondary))
                .font(.system(size: 15))
                .foregroundStyle(VoicelyTheme.textPrimary)
                .textFieldStyle(.plain)
                .accessibilityLabel(prompt)
                .autocorrectionDisabled()
                .submitLabel(.search)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(VoicelyTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(VoicelyTheme.border, lineWidth: 1)
        )
    }
}

struct LibrarySectionHeader: View {
    let title: String
    let style: MainScreenStyle

    var body: some View {
        Text(title)
            .font(.system(size: style == .cards ? 12 : 13, weight: .semibold))
            .tracking(style == .cards ? 1.2 : 0)
            .foregroundStyle(VoicelyTheme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .padding(.bottom, 6)
    }
}
