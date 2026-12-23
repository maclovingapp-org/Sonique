import Foundation

/// The documents in the Help window's sidebar.
public enum HelpDocument: String, CaseIterable, Identifiable, Sendable {
    case welcome, howTo, quickStart, shortcuts, permissions, formats, scripting, releaseNotes, acknowledgements

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .welcome: "Sonique Basics"
        case .howTo: "How To"
        case .quickStart: "Quick Start"
        case .shortcuts: "Keyboard Shortcuts"
        case .permissions: "Permissions and Security"
        case .formats: "Formats Sonique Opens"
        case .scripting: "Scripting Reference"
        case .releaseNotes: "Release Notes"
        case .acknowledgements: "Acknowledgements"
        }
    }

    /// The sidebar's shorter label.
    var sidebarTitle: String {
        switch self {
        case .permissions: "Permissions"
        case .formats: "Formats"
        default: title
        }
    }

    public var systemImage: String {
        switch self {
        case .welcome: "hand.wave"
        case .howTo: "checklist"
        case .quickStart: "graduationcap"
        case .shortcuts: "keyboard"
        case .permissions: "lock.shield"
        case .formats: "doc.badge.gearshape"
        case .scripting: "chevron.left.forwardslash.chevron.right"
        case .releaseNotes: "sparkles"
        case .acknowledgements: "books.vertical"
        }
    }

    /// Words the sidebar search matches besides the title.
    var keywords: String {
        switch self {
        case .welcome: "projects tracks recording record effects markers chapters exporting export search console status"
        case .howTo: "how to task record trim delete mistake gap move join louder noise music chapters loudness save export undo history"
        case .quickStart: "demo tutorial select split effect fade play export steps coach"
        case .shortcuts: "keys keyboard commands shortcut"
        case .permissions: "microphone files sandbox audio units network privacy scripts"
        case .formats: "import wav aiff flac mp3 aac alac ogg opus amr audacity raw markers sample data"
        case .scripting: "javascript script macro api sonique object reference"
        case .releaseNotes: "version changes what's new changelog"
        case .acknowledgements: "license open source libraries lame"
        }
    }

    /// Documents whose title, keywords or text match `query` (How To searches its topics' text, A-12).
    @MainActor
    public static func matching(_ query: String) -> [HelpDocument] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return allCases }
        return allCases.filter { d in
            d.title.localizedCaseInsensitiveContains(q) || d.keywords.localizedCaseInsensitiveContains(q)
                || (d == .howTo && !HowTo.matching(q).isEmpty)
                || (d == .welcome && WelcomeHelp.topics.contains { $0.title.localizedCaseInsensitiveContains(q) || $0.text.localizedCaseInsensitiveContains(q) })
        }
    }
}
