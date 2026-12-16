//
//  NoteFolderBar.swift
//  Voicely
//
//  The row above the note list: All, No Folder, the folders and one "+".
//  Tapping one filters the list, tapping the selected folder edits it, and
//  dropping a dragged note on one files it.
//

import SwiftUI

struct NoteFolderBar: View {
    let folders: NoteFolderSet
    @Binding var filter: NoteFolderFilter
    var style: MainScreenStyle = .cards
    var horizontalInset: CGFloat = 20
    /// Returns whether the dropped note was moved.
    let onDropNote: (UUID, Int) -> Bool
    let onEditSlot: (Int) -> Void
    let onRemoveSlot: (Int) -> Void

    @State private var targetedItem: NoteFolderFilter?
    @State private var dropCount = 0

    private var items: [NoteFolderFilter] { folders.barItems }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .center, spacing: style == .cards ? 18 : 8) {
                ForEach(items, id: \.self) { item in
                    itemView(item)
                        .zIndex(targetedItem == item ? 1 : 0)
                }
            }
            .padding(.horizontal, horizontalInset)
            .padding(.top, 6)
            .padding(.bottom, style == .cards ? 0 : 8)
            .animation(.easeInOut(duration: 0.2), value: items)
        }
        .overlay(alignment: .bottom) {
            if style == .cards {
                Rectangle()
                    .fill(VoicelyTheme.border)
                    .frame(height: 1)
                    .padding(.horizontal, horizontalInset)
            }
        }
        .sensoryFeedback(.selection, trigger: targetedItem) { _, newValue in newValue != nil }
        .background(VoicelyTheme.background)
        .sensoryFeedback(.success, trigger: dropCount)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.Library.folderBar)
    }

    @ViewBuilder
    private func itemView(_ item: NoteFolderFilter) -> some View {
        let isSelected = filter == item
        let isTargeted = targetedItem == item
        let button = Button {
            // An empty slot opens the editor to create a folder; a folder that is
            // already selected opens it to rename, recolor or remove.
            if case .folder(let slot) = item, folders.folder(forSlot: slot) == nil || isSelected {
                onEditSlot(slot)
            } else {
                filter = item
            }
        } label: {
            if style == .cards {
                underlineTabLabel(for: item, isSelected: isSelected, isTargeted: isTargeted)
            } else {
                capsuleTabLabel(for: item, isSelected: isSelected, isTargeted: isTargeted)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel(for: item))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityIdentifiers.Library.folderBarItem)

        switch item {
        case .all:
            button
        case .unfiled:
            button.dropDestination(for: String.self) { payloads, _ in
                drop(payloads, intoSlot: NoteFolderSlots.unfiled)
            } isTargeted: { setTargeted($0, item) }
        case .folder(let slot):
            if folders.folder(forSlot: slot) != nil {
                button
                    .dropDestination(for: String.self) { payloads, _ in
                        drop(payloads, intoSlot: slot)
                    } isTargeted: { setTargeted($0, item) }
                    .contextMenu {
                        Button {
                            onEditSlot(slot)
                        } label: {
                            Label("Edit Folder…", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            onRemoveSlot(slot)
                        } label: {
                            Label("Remove Folder", systemImage: "folder.badge.minus")
                        }
                    }
            } else {
                button
            }
        }
    }

    @ViewBuilder
    private func underlineTabLabel(for item: NoteFolderFilter, isSelected: Bool, isTargeted: Bool) -> some View {
        let isNewButton = isEmptyFolderSlot(item)
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                if case .folder(let slot) = item, let color = folders.color(forSlot: slot) {
                    Circle()
                        .fill(color)
                        .frame(width: 7, height: 7)
                } else if isNewButton {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(label(for: item))
                    .font(.system(size: 14, weight: (isSelected || isTargeted) ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(isTargeted ? VoicelyTheme.accent : (isSelected ? VoicelyTheme.textPrimary : VoicelyTheme.textSecondary))
            .padding(.horizontal, 2)
            .padding(.top, 4)

            Rectangle()
                .fill((isSelected || isTargeted) ? (isTargeted ? tint(for: item) : VoicelyTheme.accent) : Color.clear)
                .frame(height: 2)
        }
        .padding(.horizontal, isTargeted ? 6 : 0)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isTargeted ? tint(for: item).opacity(0.14) : Color.clear)
        )
        .scaleEffect(isTargeted ? 1.08 : 1)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.22, dampingFraction: 0.75), value: isTargeted)
    }

    @ViewBuilder
    private func capsuleTabLabel(for item: NoteFolderFilter, isSelected: Bool, isTargeted: Bool) -> some View {
        let isNewButton = isEmptyFolderSlot(item)
        let active = isSelected || isTargeted
        let fillTint = isTargeted ? tint(for: item) : VoicelyTheme.accent

        HStack(spacing: 5) {
            if case .folder(let slot) = item, let color = folders.color(forSlot: slot) {
                Circle()
                    .fill(active ? VoicelyTheme.onColor : color)
                    .frame(width: 7, height: 7)
            } else if isNewButton {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(label(for: item))
                .font(.system(size: 13, weight: active ? .semibold : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(active ? VoicelyTheme.onColor : VoicelyTheme.textSecondary)
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .background(
            Capsule()
                .fill(active ? fillTint : VoicelyTheme.surface)
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    active ? Color.clear : VoicelyTheme.border,
                    style: StrokeStyle(lineWidth: 1, dash: isNewButton ? [3, 3] : [])
                )
        )
        .scaleEffect(isTargeted ? 1.08 : 1)
        .contentShape(Capsule())
        .animation(.spring(response: 0.22, dampingFraction: 0.75), value: isTargeted)
    }

    private func isEmptyFolderSlot(_ item: NoteFolderFilter) -> Bool {
        if case .folder(let slot) = item {
            return folders.folder(forSlot: slot) == nil
        }
        return false
    }

    private func drop(_ payloads: [String], intoSlot slot: Int) -> Bool {
        let moved = payloads.compactMap(NoteDragPayload.noteID(from:)).filter { onDropNote($0, slot) }
        guard !moved.isEmpty else { return false }
        dropCount += 1
        return true
    }

    private func setTargeted(_ targeted: Bool, _ item: NoteFolderFilter) {
        if targeted {
            targetedItem = item
        } else if targetedItem == item {
            targetedItem = nil
        }
    }

    private func label(for item: NoteFolderFilter) -> String {
        switch item {
        case .all: return String(localized: "All")
        case .unfiled: return NoteFolderCopy.noFolder
        case .folder(let slot): return folders.folder(forSlot: slot)?.name ?? String(localized: "New")
        }
    }

    private func tint(for item: NoteFolderFilter) -> Color {
        if case .folder(let slot) = item, let color = folders.color(forSlot: slot) { return color }
        return VoicelyTheme.accent
    }

    private func accessibilityLabel(for item: NoteFolderFilter) -> String {
        switch item {
        case .all: return String(localized: "All recordings")
        case .unfiled: return String(localized: "Recordings not in a folder")
        case .folder(let slot):
            if let folder = folders.folder(forSlot: slot) { return String(localized: "Folder \(folder.name)") }
            return String(localized: "New folder")
        }
    }
}

/// A shrunken copy of the note's row that follows the pointer while a note is
/// dragged. The default preview is the whole translucent row, which covers the
/// folder bar and hides the highlight on the folder under it; a bare chip is
/// too small to read as the note that was picked up.
struct NoteDragPreview: View {
    let title: String
    let timestamp: Date
    let duration: TimeInterval?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            HStack(spacing: 6) {
                if let duration {
                    Label(
                        Duration.seconds(duration.rounded()).formatted(.time(pattern: .minuteSecond)),
                        systemImage: "waveform"
                    )
                    .labelStyle(.titleAndIcon)
                    .monospacedDigit()
                }
                Text(timestamp, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: 200, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(VoicelyTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(VoicelyTheme.accent.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
    }
}

/// Records which note a drag lifted, from the moment the drag starts until it
/// ends or is cancelled. Drag-session updates need iOS 27 / macOS 26; earlier
/// systems drag the same way, just without the in-list mark.
struct NoteDragSourceTracking: ViewModifier {
    let noteID: UUID
    @Binding var draggingNoteID: UUID?

    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content.onDragSessionUpdated { session in
                switch session.phase {
                case .initial, .active:
                    if draggingNoteID != noteID { draggingNoteID = noteID }
                default:
                    if draggingNoteID == noteID { draggingNoteID = nil }
                }
            }
        } else {
            content
        }
    }
}
