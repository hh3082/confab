import SwiftUI

/// State shared by the window's columns and the menu commands.
final class WindowState: ObservableObject {
    /// The message being written (composer column).
    @Published var draft = ""
    /// Whether the message field has keyboard focus (so ⌘↓ can move the cursor there).
    @Published var fieldFocused = false
    /// Incremented to ask the composer to focus its field (⌘L).
    @Published var focusRequest = 0
    /// Incremented to ask the transcript to scroll to the latest message (⌘↓).
    @Published var jumpRequest = 0
}

extension Notification.Name {
    /// Posted by "Reset Column Widths"; the split view resets its dividers.
    static let roundtableResetColumns = Notification.Name("roundtable.resetColumns")
}
