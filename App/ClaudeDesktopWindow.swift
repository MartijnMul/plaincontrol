import Accessibility
import AppKit
import ApplicationServices
import OSLog
import PlaincontrolCore

/// Opens a new Claude Code session in the Claude desktop app in a window of its own, in a
/// project's folder: the window through the app's own link, then the folder through the folder
/// picker in that window, with the Accessibility API, as the user would by hand. The link takes
/// no folder (``ClaudeDesktop``). When it opens no window, as while the app starts, File › New
/// Window does.
///
/// Every step is found by what it is, not by English text: the menu item by its title in each
/// language the app comes in, the folder button by its label in each language or, once it has
/// a folder, by the path that describes it, and the folder in the picker by that path.
///
/// When the picker cannot set the folder, as after an update that changes it, a link shows the
/// folder in the main window first: a new window starts in the folder the app had last. The
/// picker goes first as it leaves the main window alone. The same link opens a folder the picker
/// doesn't know, one Claude Code has never worked in, once the user has answered whether to trust it.
/// Needs the Accessibility permission, which the launcher has.
@MainActor
enum ClaudeDesktopWindow {
    /// Why the window could not be opened in the folder; the session then stays as far as it
    /// got, so the user can go on by hand.
    enum Failure: Error {
        case noMenuItem
        case noWindow
        case folderNotChosen
    }

    /// How far the folder picker got.
    private enum Choice: String {
        case chosen
        case unknownFolder
        case noFolderButton
        case noFolderPicker
        case notShown
    }

    private static let log = Logger(subsystem: AppInfo.subsystem, category: "desktop")

    /// Opens the window in `folder`, in the desktop app at `app`.
    ///
    /// - Parameter makeRoom: Where the new window goes and which windows move first, asked for
    ///   just before the window opens, so the windows on screen then count. Without a
    ///   placement, the app places the window.
    static func open(
        in folder: String, app: URL, makeRoom: () -> PlaincontrolCore.WindowPlacement.Placement?
    ) async throws(Failure) {
        // The labels take a moment to read, so they are read while the window opens.
        let labels = Task.detached { ClaudeDesktop.folderButtonLabels(inAppAt: app) }
        let sidebarLabels = Task.detached { ClaudeDesktop.hideSidebarLabels(inAppAt: app) }
        let wanted = Set([folder, URL(filePath: folder).resolvingSymlinksInPath().path(percentEncoded: false)])

        var (window, placement) = try await newWindow(app: app, makeRoom: makeRoom)
        if let placement { WindowMover.place(window, at: placement.frame) }
        // The app opens a window with the sidebar when it was shown last, which leaves a window in
        // a column too little room, or makes it wider than the column.
        let sidebar = placement == nil ? [] : await sidebarLabels.value
        let choice = await choose(wanted, in: window, labels: await labels.value, hidingSidebar: sidebar)
        if choice != .chosen {
            log.notice(
                "The desktop app's folder picker did not set the folder (\(choice.rawValue, privacy: .public)); using a link"
            )
            close(window)
            _ = await poll(seconds: 1) { windows().contains { CFEqual($0, window) } ? nil : true }

            let before = windows().filter { shows(wanted, in: $0) }
            openLink(ClaudeDesktop.newSessionURL(in: folder), app: app)
            let shown = await poll(seconds: choice == .unknownFolder ? 60 : 3) {
                windows().first { w in !before.contains { CFEqual($0, w) } && shows(wanted, in: w) }
            }
            // Without an answer, or with a no, the question is where the user left it.
            if shown == nil, choice == .unknownFolder { return }

            (window, placement) = try await newWindow(app: app, makeRoom: makeRoom)
            if let placement { WindowMover.place(window, at: placement.frame) }
            let opened = window
            guard await poll(seconds: 3, { shows(wanted, in: opened) ? true : nil }) != nil else {
                throw .folderNotChosen
            }
            await hideSidebar(in: window, labels: sidebar)
        }
        // The app may restore its own size for the window once it shows it, and lets it get
        // narrower only a moment after the sidebar is gone.
        if let placement {
            let opened = window
            _ = await poll(seconds: 1) {
                WindowMover.place(opened, at: placement.frame)
                return WindowMover.window(opened, isAt: placement.frame) ? true : nil
            }
        }
    }

    /// Hides the sidebar of `window`, when a button with one of `labels` says it is shown.
    private static func hideSidebar(in window: AXUIElement, labels: Set<String>) async {
        func button() -> AXUIElement? {
            first(in: window) {
                string($0, kAXRoleAttribute) == kAXButtonRole
                    && string($0, kAXDescriptionAttribute).map(labels.contains) == true
            }
        }
        guard !labels.isEmpty else { return }
        for _ in 0..<5 {
            guard let shown = button() else { return }
            AXUIElementPerformAction(shown, kAXPressAction as CFString)
            _ = await poll(seconds: 0.6) { button() == nil ? true : nil }
        }
    }

    /// Chooses the folder at one of the paths `wanted` in the folder picker of `window`, after
    /// hiding its sidebar by the labels `sidebar` of the button for that, if any.
    private static func choose(
        _ wanted: Set<String>, in window: AXUIElement, labels: Set<String>, hidingSidebar sidebar: Set<String>
    ) async -> Choice {
        // A window can start without a folder, and then only the label tells the button apart.
        func folderButton() -> AXUIElement? {
            first(in: window) {
                string($0, kAXRoleAttribute) == kAXPopUpButtonRole
                    && (shownFolder($0) != nil
                        || string($0, kAXDescriptionAttribute).map {
                            ClaudeDesktop.isFolderButton(described: $0, labels: labels)
                        } == true)
            }
        }
        guard let button = await poll(seconds: 5, folderButton) else { return .noFolderButton }
        await hideSidebar(in: window, labels: sidebar)
        if shownFolder(button).map(wanted.contains) == true { return .chosen }

        // A press right after the window appears can come before the page listens to it.
        var field: AXUIElement?
        for _ in 0..<5 where field == nil {
            AXUIElementPerformAction(folderButton() ?? button, kAXPressAction as CFString)
            field = await poll(seconds: 0.6) { first(in: window) { string($0, kAXRoleAttribute) == kAXTextFieldRole } }
        }
        guard let field else { return .noFolderPicker }
        // A symbolic link can have another name than the folder it leads to.
        for name in Set(wanted.map { URL(filePath: $0).lastPathComponent }) {
            AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, name as CFString)
            let entry = await poll(seconds: 3) {
                first(in: window) {
                    string($0, kAXRoleAttribute) == kAXMenuItemRole
                        && string($0, kAXHelpAttribute).map(wanted.contains) == true
                }
            }
            guard let entry else { continue }
            AXUIElementPerformAction(entry, kAXPressAction as CFString)
            return await poll(seconds: 3) { shows(wanted, in: window) ? .chosen : nil } ?? .notShown
        }
        return .unknownFolder
    }

    /// Whether a button in `window` shows one of the paths `folders`. Only a window with a new
    /// session shows a path; one with a running session shows a name.
    private static func shows(_ folders: Set<String>, in window: AXUIElement) -> Bool {
        first(in: window) {
            string($0, kAXRoleAttribute) == kAXPopUpButtonRole && shownFolder($0).map(folders.contains) == true
        } != nil
    }

    /// The folder a button shows: its description, and its help text before December 2026.
    private static func shownFolder(_ button: AXUIElement) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        return (descriptions(of: button) + [string(button, kAXHelpAttribute)].compactMap(\.self))
            .lazy.compactMap { ClaudeDesktop.folder(shownAs: $0, home: home) }.first
    }

    /// Opens a window with a new session, after making room for it, and gives it with the place
    /// it goes to.
    private static func newWindow(
        app: URL, makeRoom: () -> PlaincontrolCore.WindowPlacement.Placement?
    ) async throws(Failure) -> (AXUIElement, PlaincontrolCore.WindowPlacement.Placement?) {
        var placement: PlaincontrolCore.WindowPlacement.Placement?
        // Accessibility gives only the windows in the current space, so when the app comes to the
        // front, a window that was in another one looks new, but it is where it was.
        var existing: [AXUIElement] = []
        var elsewhere: [CGRect] = []
        func prepare() {
            placement = makeRoom()
            placement?.moves.forEach(WindowMover.move)
            existing = windows()
            elsewhere = framesOffScreen()
        }
        func opened() -> AXUIElement? {
            windows().first { window in
                !existing.contains { CFEqual($0, window) }
                    && !elsewhere.contains { WindowMover.window(window, isAt: $0) }
            }
        }

        let isRunning = application() != nil
        if isRunning {
            prepare()
            openLink(ClaudeDesktop.newWindowURL, app: app)
            if let window = await poll(seconds: 2, opened) { return (window, placement) }
            log.info("The desktop app's link opened no window; using its menu")
        }

        // The item is in the File menu only while the main window shows the Code tab, which a
        // link without a folder goes to without asking anything. It also starts the app.
        let titles = ClaudeDesktop.newWindowMenuTitles(inAppAt: app)
        var item = menuItem(titledAnyOf: titles)
        if item == nil {
            openLink(ClaudeDesktop.codeURL, app: app)
            item = await poll(seconds: 20) { menuItem(titledAnyOf: titles) }
        }
        guard let item else { throw .noMenuItem }
        if !isRunning {
            prepare()
        } else if let window = opened() {
            // The link was only slow.
            return (window, placement)
        }
        guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success,
            let window = await poll(seconds: 5, opened)
        else { throw .noWindow }
        return (window, placement)
    }

    /// The frames of the desktop app's windows that are not on screen, such as those in another
    /// space. Their numbers would not tell a new window apart: the app keeps a hidden
    /// window ready and shows that one.
    private static func framesOffScreen() -> [CGRect] {
        let processes = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: ClaudeDesktop.bundleIdentifier)
                .map(\.processIdentifier))
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return list.compactMap { info in
            guard let owner = info[kCGWindowOwnerPID] as? pid_t, processes.contains(owner),
                info[kCGWindowLayer] as? Int == 0, info[kCGWindowIsOnscreen] as? Bool != true,
                let bounds = info[kCGWindowBounds] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
    }

    private static func openLink(_ link: URL, app: URL) {
        NSWorkspace.shared.open(
            [link], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    private static func menuItem(titledAnyOf titles: Set<String>) -> AXUIElement? {
        guard let menuBar = application().flatMap({ element(kAXMenuBarAttribute, of: $0) }) else { return nil }
        for menuBarItem in children(of: menuBar) {
            // A menu bar item holds its menu as its only child.
            guard let menu = children(of: menuBarItem).first else { continue }
            if let item = children(of: menu).first(where: {
                string($0, kAXTitleAttribute).map(titles.contains) ?? false
            }) {
                return item
            }
        }
        return nil
    }

    private static func close(_ window: AXUIElement) {
        if let button = element(kAXCloseButtonAttribute, of: window) {
            AXUIElementPerformAction(button, kAXPressAction as CFString)
        }
    }

    /// The desktop app, set up to describe its pages: an app built on web pages, such as an
    /// Electron app, describes them only once asked.
    private static func application() -> AXUIElement? {
        guard
            let process = NSRunningApplication.runningApplications(
                withBundleIdentifier: ClaudeDesktop.bundleIdentifier
            ).first
        else { return nil }
        let app = AXUIElementCreateApplication(process.processIdentifier)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        return app
    }

    private static func windows() -> [AXUIElement] {
        guard let app = application() else { return [] }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    /// The first element in `root`, or below it, that `matches`, looking at no more than a few
    /// thousand elements, as a page can hold many.
    private static func first(in root: AXUIElement, where matches: (AXUIElement) -> Bool) -> AXUIElement? {
        var budget = 5000
        func search(_ element: AXUIElement) -> AXUIElement? {
            budget -= 1
            guard budget > 0 else { return nil }
            if matches(element) { return element }
            for child in children(of: element) {
                if let found = search(child) { return found }
            }
            return nil
        }
        return search(root)
    }

    /// Asks `get` every tenth of a second until it gives something, for at most `seconds`.
    private static func poll<T>(seconds: Double, _ get: () -> T?) async -> T? {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while true {
            if let value = get() { return value }
            guard ContinuousClock.now < deadline else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func element(_ attribute: String, of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else {
            return []
        }
        return value as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// What the page says about an element besides its label (`aria-description`), which macOS
    /// passes on as custom content.
    private static func descriptions(of element: AXUIElement) -> [String] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXCustomContent" as CFString, &value) == .success,
            let data = value as? Data,
            let content = try? NSKeyedUnarchiver.unarchivedObject(
                ofClasses: [NSArray.self, AXCustomContent.self], from: data) as? [AXCustomContent]
        else { return [] }
        return content.map(\.value)
    }
}
