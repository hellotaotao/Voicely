//
//  LiveTranscriptFollowing.swift
//  Voicely
//

import CoreGraphics

/// Decides whether the live transcript keeps scrolling to its newest line.
/// Scrolling up to read stops it; coming back to the end starts it again.
struct LiveTranscriptFollowing {
    struct Geometry: Equatable {
        var contentHeight: CGFloat
        var viewportSize: CGSize
        /// The lowest content position on screen.
        var visibleBottom: CGFloat

        var distanceFromEnd: CGFloat { contentHeight - visibleBottom }
    }

    /// Close enough to the end to count as reading the newest line.
    static let endTolerance: CGFloat = 40

    private(set) var followsEnd = true

    /// Returns true when the view should scroll to the end.
    mutating func update(from old: Geometry, to new: Geometry) -> Bool {
        // New text, or a rotation or resize, moves the content without the
        // reader scrolling, so it never changes what they chose.
        guard old.contentHeight == new.contentHeight, old.viewportSize == new.viewportSize else {
            return followsEnd
        }
        if new.distanceFromEnd <= Self.endTolerance {
            followsEnd = true
        } else if new.visibleBottom < old.visibleBottom {
            // The app itself only scrolls down, so moving up is the reader.
            followsEnd = false
        }
        return false
    }
}
