import SwiftUI

/// What the plus makes: a slide to the left is a recording, a slide up is a note.
enum Creation: Equatable {
    case voice, note

    /// `nil` while the finger has not gone far enough, or goes elsewhere.
    static func at(_ way: CGSize) -> Creation? {
        guard hypot(way.width, way.height) > 32 else { return nil }
        if way.width < 0, -way.width >= abs(way.height) { return .voice }
        return way.height < 0 && -way.height > abs(way.width) ? .note : nil
    }
}
