import Foundation

/// The Claude desktop app, whose Code tab runs Claude Code sessions in a window of its own
/// instead of a terminal.
///
/// The app has no way for other apps to open a session in a folder in a window of its own: a
/// link with a folder shows the session in its main window, and only a link without a folder
/// opens a window of its own. That window starts in the folder the app had last, and its folder
/// picker sets another, for any folder Claude Code has worked in.
public enum ClaudeDesktop {
    public static let bundleIdentifier = "com.anthropic.claudefordesktop"

    /// The link that shows a new Claude Code session in the app's main window, in the folder
    /// it had last. It takes the main window to the Code tab, whose File menu has the item for a
    /// new window.
    public static let codeURL = URL(string: "claude://code/new")!

    /// The link that opens a new Claude Code session in a window of its own, in the folder the
    /// app had last, since December 2026. The app takes it as ``codeURL`` when it has any other
    /// parameter, such as a folder, while it starts, and in earlier versions.
    public static let newWindowURL = URL(string: "claude://code/new?window=new")!

    /// The link that shows a new Claude Code session in `folder` in the app's main window,
    /// once the user has answered whether to trust the folder. Since December 2026 the app asks
    /// no more for a folder it trusts already, unless the main window holds an unsent prompt.
    ///
    /// The app reads the query as a web form does, where `+` stands for a space, so everything
    /// but unreserved characters and slashes is percent-encoded.
    public static func newSessionURL(in folder: String) -> URL {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
        let encoded = folder.addingPercentEncoding(withAllowedCharacters: allowed) ?? folder
        return URL(string: "claude://code/new?folder=\(encoded)")!
    }

    /// The English titles of the menu item that opens a new session in a window of its own:
    /// New Window now, New Session in New Window in versions before December 2026.
    public static let newWindowMenuTitles = ["New Window", "New Session in New Window"]

    /// The ids of those titles in the app's translations.
    static let newWindowMessageIDs = ["2vdAD6X8CX", "U//bQDu9Yk"]

    /// The English labels of the folder button in a session's window, `{value}` standing for
    /// the folder, or for the text that asks for one while it has none. The button goes by what
    /// the window starts with: a folder, a repository or an environment.
    public static let folderButtonLabels: Set = ["Folder: {value}", "Repository: {value}", "Environment: {value}"]

    /// The ids of those labels in the app's translations.
    static let folderButtonMessageIDs = ["hSyWJr4x1N", "/17vFTdic2", "LAJFKqmd8k"]

    /// The titles the menu item for a new window has in the languages of the desktop app at
    /// `app`, so it is found whichever language the app shows its menus in.
    public static func newWindowMenuTitles(inAppAt app: URL) -> Set<String> {
        translations(of: newWindowMessageIDs, inAppAt: app, archive: "app.asar", directory: "resources/i18n")
            .union(newWindowMenuTitles)
    }

    /// The labels the folder button has in the languages of the desktop app at `app`.
    public static func folderButtonLabels(inAppAt app: URL) -> Set<String> {
        translations(of: folderButtonMessageIDs, inAppAt: app, archive: "ion-dist.asar", directory: "i18n")
            .union(folderButtonLabels)
    }

    /// The labels the button that hides a window's sidebar has in the languages of the desktop app
    /// at `app`. While the sidebar is hidden, the button has another label.
    public static func hideSidebarLabels(inAppAt app: URL) -> Set<String> {
        translations(of: ["WB0Ad2QFAl"], inAppAt: app, archive: "ion-dist.asar", directory: "i18n")
            .union(["Hide sidebar"])
    }

    /// Whether `description`, what a button in the window says it is, is the folder button's
    /// label in one of `labels`, for any folder or none.
    public static func isFolderButton(described description: String, labels: Set<String>) -> Bool {
        labels.contains { label in
            guard let value = label.range(of: "{value}") else { return false }
            let prefix = label[..<value.lowerBound]
            let suffix = label[value.upperBound...]
            return description.count > prefix.count + suffix.count && description.hasPrefix(prefix)
                && description.hasSuffix(suffix)
        }
    }

    /// The text of the messages `ids` in each language of the desktop app at `app`. The English
    /// text is not always among them, so callers add it, also in case an update gives the
    /// message another id.
    ///
    /// The app keeps its translations as JSON files, one per language, from message ids to
    /// text: in `directory` inside `archive` in `Contents/Resources`, or, before version 4.29,
    /// in `Contents/Resources` itself.
    static func translations(of ids: [String], inAppAt app: URL, archive: String, directory: String) -> Set<String> {
        let resources = app.appending(path: "Contents/Resources", directoryHint: .isDirectory)
        var files: [Data] = []
        if let asar = Asar(contentsOf: resources.appending(path: archive)) {
            for name in asar.files(in: directory) where name.hasSuffix(".json") {
                asar.contents(of: "\(directory)/\(name)").map { files.append($0) }
            }
        }
        let loose = (try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? []
        for file in loose where file.pathExtension == "json" {
            (try? Data(contentsOf: file)).map { files.append($0) }
        }
        return Set(
            files.flatMap { data in
                let messages = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                return ids.compactMap { messages[$0] as? String }
            })
    }

    /// The folder a path in the app's window stands for: the folder button shows the path from
    /// the home folder (`~/Code/app`), the folder picker shows it in full.
    public static func folder(shownAs path: String, home: String) -> String? {
        let home = home.hasSuffix("/") ? String(home.dropLast()) : home
        let full = path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst() : path
        guard full.hasPrefix("/") else { return nil }
        return full.count > 1 && full.hasSuffix("/") ? String(full.dropLast()) : full
    }
}
