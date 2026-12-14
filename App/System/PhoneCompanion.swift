import Foundation

/// The iPhone as a capture and reading companion. All four are the phone's default; each launch argument set to NO brings back the earlier layout for that part. Only on the phone layout
/// (`PhoneLayout`): the iPad and the Mac never read these.
enum PhoneCompanion {
    /// Off with `-NibPhoneLibraryCompanion NO`: search is the tab bar's trailing
    /// button, a round New button at the bottom (a tap makes a Markdown Note, touch and hold opens the New sheet)
    /// with Scan beside it, and the library lists items when no view was chosen yet.
    static let library: Bool = PhoneLayout.isOn && isOn("NibPhoneLibraryCompanion")

    /// Off with `-NibPhoneTitleMenu NO`: a document's top row is a back chevron and the
    /// title; the title opens a menu with the open documents, the tab menu's actions and Close. No tab strip on the
    /// phone.
    static let titleMenu: Bool = PhoneLayout.isOn && isOn("NibPhoneTitleMenu")

    /// Off with `-NibPhoneNotebookReader NO`: a notebook or a whiteboard opens as a reader
    /// (pages, search, Share, More) with one Edit button that brings the object tools and undo; Done goes back to
    /// reading. Not remembered, and not offered while the notebook is Read Only.
    static let notebookReader: Bool = PhoneLayout.isOn && isOn("NibPhoneNotebookReader")

    /// Off with `-NibPhoneTypingRow NO`: while text is typed in a text document, one top
    /// row (back, title, Share, More); the insert tools (table, image, record) and undo join the row over the
    /// keyboard, which scrolls sideways, and the floating undo pill goes. Aa there opens the format sheet. In a
    /// Markdown note, while the keyboard is up, the tool row's buttons (Outline and Backlinks, Source Mode, Share)
    /// join the top row.
    static let typingRow: Bool = PhoneLayout.isOn && isOn("NibPhoneTypingRow")

    /// On unless the launch argument (or a stored default) says NO.
    private static func isOn(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key)
    }
}
