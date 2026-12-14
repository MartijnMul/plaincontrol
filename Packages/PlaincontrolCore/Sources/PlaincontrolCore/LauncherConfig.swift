import Foundation
import PlaincontrolHooks
import Yams

/// A modifier key that opens the launcher when held on its own.
public enum HoldKey: String, CaseIterable, Sendable {
    case rightOption, rightCommand, rightControl, rightShift

    /// The virtual key code of the key.
    public var keyCode: UInt16 {
        switch self {
        case .rightOption: 61
        case .rightCommand: 54
        case .rightControl: 62
        case .rightShift: 60
        }
    }

    /// The key's bit in the device-dependent part of a key event's modifier flags, which tells
    /// the right key from the left one.
    public var deviceFlag: UInt {
        switch self {
        case .rightOption: 0x40
        case .rightCommand: 0x10
        case .rightControl: 0x2000
        case .rightShift: 0x04
        }
    }

    /// The device-dependent bits of every modifier key, left and right.
    public static let allDeviceFlags: UInt = 0x01 | 0x02 | 0x04 | 0x08 | 0x10 | 0x20 | 0x40 | 0x2000
}

/// What the user configures about the launcher, in `settings.yaml`:
///
/// ```yaml
/// holdKey: rightOption  # rightOption, rightCommand, rightControl or rightShift
/// terminal: iTerm2      # the app for Claude Code, Terminal, the dev server and commands, by name or bundle id
/// editor: Cursor        # the app for Editor, by name or bundle identifier
/// browser: Firefox      # the app for a dev server's page and an empty browser window
/// claudeCommand: claude # what Claude Code runs in the new terminal window
/// actionOrder: fixed    # fixed, selected (the most used selected) or usage (most used first)
/// zoxide: true          # also list and rank by zoxide's folders, when it is installed
/// roots:                # folders whose subfolders are projects
///   - ~/Developer
/// activeDays: 90        # a project is listed this long after its last change or use
/// projects:             # always listed, with an optional name, dev server command and commands
///   - name: My App
///     path: ~/Developer/my-app
///     devCommand: uv run fastapi dev
///     commands:           # each one more action of the project, in a new terminal window
///       - name: Deploy
///         run: make deploy
/// commands:             # commands without a project, on the launcher's apps screen
///   - name: Wake Up Desktop
///     run: wakeonlan 00:11:22:33:44:55
/// windows:              # new windows in free columns, nearest the user first; false: each app places them
///   builtIn: 2          # columns on the built-in screen
///   external: 3         # columns on every other screen
///   gap: 10             # points around and between windows
///   editor:             # columns the editor takes, side by side
///     builtIn: 2
///     external: 2
///   screens:            # the screens tried first, in this order; without it, the pointer's screen first
///     - screen: left      # builtIn, left or right: the other screen furthest left or right
///       fill: fromRight   # nearest (you), fromLeft, fromRight or fromMiddle
/// ```
public struct LauncherConfig: Sendable, Equatable {
    /// The key that opens the launcher when held on its own.
    public var holdKey = HoldKey.rightOption
    /// The terminal for the Claude Code, terminal, dev server and command actions, by app name or bundle
    /// identifier, or nil to pick one (``AppChoice``).
    public var terminal: String?
    /// The editor for the editor action, by app name or bundle identifier, or nil to pick one
    /// (``AppChoice``).
    public var editor: String?
    /// The browser for a dev server's page and an empty browser window, by app name or bundle
    /// identifier, or nil for the one macOS opens web pages with.
    public var browser: String?
    /// The command the Claude Code action runs in the project's folder.
    public var claudeCommand = "claude"
    /// How a project's actions are ordered.
    public var actionOrder = ActionOrder.fixed
    /// Whether to also list and rank by the folders the user visits with zoxide, when installed.
    public var zoxide = true
    /// Folders whose subfolders are projects, by their absolute paths.
    public var roots: [String] = []
    /// How long a project stays in the list after its last change or use.
    public var activeDays = 90
    /// Projects that are always listed, in the order of the file.
    public var projects: [Project] = []
    /// The commands that start the development servers of projects, by their resolved paths,
    /// where the user sets one instead of leaving it to ``DevServer``.
    public var devCommands: [String: String] = [:]
    /// The commands the user set for projects, by their resolved paths, each one more action
    /// of its project.
    public var commands: [String: [ProjectCommand]] = [:]
    /// The commands the user set without a project, in the order of the file, which the
    /// launcher lists after the apps it opens an empty window of and runs in the home folder.
    public var globalCommands: [ProjectCommand] = []
    /// How to arrange the windows the launcher opens, or nil to leave it to each app. Without
    /// the setting, they go in columns of the default layout.
    public var windows: WindowLayout? = WindowLayout()

    public init(
        holdKey: HoldKey = .rightOption, terminal: String? = nil, editor: String? = nil, browser: String? = nil,
        claudeCommand: String = "claude", actionOrder: ActionOrder = .fixed, zoxide: Bool = true, roots: [String] = [],
        activeDays: Int = 90,
        projects: [Project] = [], devCommands: [String: String] = [:], commands: [String: [ProjectCommand]] = [:],
        globalCommands: [ProjectCommand] = [], windows: WindowLayout? = WindowLayout()
    ) {
        self.holdKey = holdKey
        self.terminal = terminal
        self.editor = editor
        self.browser = browser
        self.claudeCommand = claudeCommand
        self.actionOrder = actionOrder
        self.zoxide = zoxide
        self.roots = roots.map { ($0 as NSString).standardizingPath }
        self.activeDays = activeDays
        self.projects = projects
        self.devCommands = devCommands
        self.commands = commands
        self.globalCommands = globalCommands
        self.windows = windows
    }

    /// The command set for `project`'s development server, if any.
    public func devCommand(for project: Project) -> String? {
        devCommands[project.resolvedPath]
    }

    /// The commands set for `project`, in the order of the file.
    public func commands(for project: Project) -> [ProjectCommand] {
        commands[project.resolvedPath] ?? []
    }
}

/// A command the user set for a project, which the launcher offers as one of its actions and
/// runs in a new terminal window in the project's folder, such as a script that only that
/// project needs; or one set without a project, which the launcher lists with the apps and
/// runs in the home folder.
public struct ProjectCommand: Sendable, Equatable, Hashable, Identifiable {
    /// What the launcher calls it, which tells it from the other commands in its list.
    public var name: String
    /// The shell command it runs.
    public var run: String

    public init(name: String, run: String) {
        self.name = name
        self.run = run
    }

    public var id: String { name }
}

/// The settings file, which the user edits by hand or through the settings window.
public enum LauncherConfigFile {
    /// `~/.config/plaincontrol/settings.yaml` for the release build. The development build keeps
    /// its own in `~/.config/plaincontrol-dev`, so trying it out never changes the user's settings.
    public static func defaultPath(appName: String = HookSocket.releaseAppName) -> String {
        let folder = appName == HookSocket.developmentAppName ? "plaincontrol-dev" : "plaincontrol"
        return URL.homeDirectory.appending(path: ".config/\(folder)/settings.yaml").path(percentEncoded: false)
    }

    /// The configuration in `text`; a project listed twice counts once.
    public static func parse(_ text: String) throws(LauncherConfigError) -> LauncherConfig {
        let file: File
        do {
            guard let node = try Yams.compose(yaml: text) else { return LauncherConfig() }
            file = try YAMLDecoder().decode(File.self, from: node)
        } catch {
            throw LauncherConfigError(message: String(describing: error))
        }
        if let days = file.activeDays, days < minimumActiveDays {
            throw LauncherConfigError(message: "activeDays must be at least \(minimumActiveDays).")
        }
        var holdKey = HoldKey.rightOption
        if let name = file.holdKey {
            guard let key = HoldKey(rawValue: name) else {
                let names = HoldKey.allCases.map(\.rawValue).joined(separator: ", ")
                throw LauncherConfigError(message: "holdKey must be one of \(names).")
            }
            holdKey = key
        }
        var actionOrder = ActionOrder.fixed
        if let name = file.actionOrder {
            guard let order = ActionOrder(rawValue: name) else {
                let names = ActionOrder.allCases.map(\.rawValue).joined(separator: ", ")
                throw LauncherConfigError(message: "actionOrder must be one of \(names).")
            }
            actionOrder = order
        }
        let claudeCommand = file.claudeCommand?.trimmingCharacters(in: .whitespaces) ?? "claude"
        if claudeCommand.isEmpty {
            throw LauncherConfigError(message: "claudeCommand cannot be empty.")
        }
        let terminal = file.terminal?.trimmingCharacters(in: .whitespaces)
        let editor = file.editor?.trimmingCharacters(in: .whitespaces)
        let browser = file.browser?.trimmingCharacters(in: .whitespaces)
        var windows: WindowLayout? = WindowLayout()
        if case .on(false) = file.windows {
            windows = nil
        } else if case .layout(let section) = file.windows {
            let layout = WindowLayout(
                builtInColumns: section.builtIn ?? 2, externalColumns: section.external ?? 3, gap: section.gap ?? 10,
                editorBuiltInColumns: section.editor?.builtIn ?? 2,
                editorExternalColumns: section.editor?.external ?? 2,
                screens: try parseScreens(section.screens))
            let columns = [
                layout.builtInColumns, layout.externalColumns, layout.editorBuiltInColumns,
                layout.editorExternalColumns,
            ]
            guard columns.allSatisfy(columnRange.contains) else {
                throw LauncherConfigError(
                    message:
                        "windows: every number of columns must be from \(columnRange.lowerBound) to \(columnRange.upperBound)."
                )
            }
            guard gapRange.contains(layout.gap) else {
                throw LauncherConfigError(
                    message: "windows: gap must be from \(Int(gapRange.lowerBound)) to \(Int(gapRange.upperBound)).")
            }
            windows = layout
        }
        var seen = Set<String>()
        var devCommands: [String: String] = [:]
        var commands: [String: [ProjectCommand]] = [:]
        var projects: [Project] = []
        for entry in file.projects ?? [] {
            let project = Project(path: entry.path, name: entry.name)
            if let command = entry.devCommand?.trimmingCharacters(in: .whitespaces), !command.isEmpty {
                devCommands[project.resolvedPath] = command
            }
            let own = try parseCommands(entry.commands, in: "projects", of: "the commands of a project")
            if !own.isEmpty { commands[project.resolvedPath] = own }
            if seen.insert(project.path).inserted { projects.append(project) }
        }
        return LauncherConfig(
            holdKey: holdKey, terminal: terminal?.isEmpty == false ? terminal : nil,
            editor: editor?.isEmpty == false ? editor : nil, browser: browser?.isEmpty == false ? browser : nil,
            claudeCommand: claudeCommand, actionOrder: actionOrder,
            zoxide: file.zoxide ?? true, roots: file.roots ?? [], activeDays: file.activeDays ?? 90,
            projects: projects, devCommands: devCommands, commands: commands,
            globalCommands: try parseCommands(file.commands, in: "commands", of: "the commands"), windows: windows)
    }

    /// The order of the screens in `windows`, each screen at most once.
    private static func parseScreens(_ entries: [ScreenEntry]?) throws(LauncherConfigError) -> [WindowLayout.ScreenRule]
    {
        let screens = try (entries ?? []).map { entry throws(LauncherConfigError) in
            guard let name = entry.screen, let screen = WindowLayout.ScreenName(rawValue: name) else {
                let names = WindowLayout.ScreenName.allCases.map(\.rawValue).joined(separator: ", ")
                throw LauncherConfigError(message: "windows: every screen in screens must be one of \(names).")
            }
            var fill = WindowLayout.ScreenFill.nearest
            if let side = entry.fill {
                guard let value = WindowLayout.ScreenFill(rawValue: side) else {
                    let sides = WindowLayout.ScreenFill.allCases.map(\.rawValue).joined(separator: ", ")
                    throw LauncherConfigError(message: "windows: fill must be one of \(sides).")
                }
                fill = value
            }
            return WindowLayout.ScreenRule(screen: screen, fill: fill)
        }
        if Set(screens.map(\.screen)).count < screens.count {
            throw LauncherConfigError(message: "windows: screens can name each screen once.")
        }
        return screens
    }

    /// The commands of a list in the file, each with a name and what to run, the names all
    /// different; `setting` and `list` say where they are in an error.
    private static func parseCommands(
        _ entries: [Command]?, in setting: String, of list: String
    ) throws(LauncherConfigError) -> [ProjectCommand] {
        let commands = try (entries ?? []).map { command throws(LauncherConfigError) in
            let name = command.name?.trimmingCharacters(in: .whitespaces) ?? ""
            let run = command.run?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty, !run.isEmpty else {
                throw LauncherConfigError(message: "\(setting): every command needs a name and what to run.")
            }
            return ProjectCommand(name: name, run: run)
        }
        if Set(commands.map(\.name)).count < commands.count {
            throw LauncherConfigError(message: "\(setting): \(list) need names of their own.")
        }
        return commands
    }

    /// Reads the configuration at `path`, or the defaults when there is no file yet.
    public static func load(from path: String = defaultPath()) throws(LauncherConfigError) -> LauncherConfig {
        guard FileManager.default.fileExists(atPath: path) else { return LauncherConfig() }
        let text: String
        do {
            text = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw LauncherConfigError(message: error.localizedDescription)
        }
        return try parse(text)
    }

    /// Creates the file at `path` from ``template``, unless it exists already.
    public static func createIfMissing(at path: String = defaultPath()) throws {
        guard !FileManager.default.fileExists(atPath: path) else { return }
        let url = URL(filePath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try template.write(to: url, atomically: true, encoding: .utf8)
    }

    /// The fewest days `activeDays` can be.
    public static let minimumActiveDays = 1
    /// The numbers of columns a screen and the editor can have.
    public static let columnRange = 1...6
    /// The gaps around and between windows there can be, in points.
    public static let gapRange: ClosedRange<Double> = 0...100

    /// What the file holds, as YAML reads it: every setting there is.
    struct File: Decodable {
        var holdKey: String?
        var terminal: String?
        var editor: String?
        var browser: String?
        var claudeCommand: String?
        var actionOrder: String?
        var zoxide: Bool?
        var roots: [String]?
        var activeDays: Int?
        var projects: [Entry]?
        var commands: [Command]?
        var windows: WindowsSetting?
    }

    /// The `windows` setting: `false` to leave the windows to each app, or the section; `true`
    /// and an empty section mean the default layout.
    enum WindowsSetting: Decodable {
        case on(Bool)
        case layout(Windows)

        init(from decoder: any Decoder) throws {
            if let isOn = try? decoder.singleValueContainer().decode(Bool.self) {
                self = .on(isOn)
            } else {
                self = .layout(try Windows(from: decoder))
            }
        }
    }

    struct Windows: Decodable {
        var builtIn: Int?
        var external: Int?
        var gap: Double?
        var editor: Columns?
        var screens: [ScreenEntry]?
    }

    struct ScreenEntry: Decodable {
        var screen: String?
        var fill: String?
    }

    struct Columns: Decodable {
        var builtIn: Int?
        var external: Int?
    }

    struct Entry: Decodable {
        var name: String?
        var path: String
        var devCommand: String?
        var commands: [Command]?
    }

    struct Command: Decodable {
        var name: String?
        var run: String?
    }
}

/// The settings file could not be read, with a description for the user.
public struct LauncherConfigError: Error, Equatable, Sendable {
    public var message: String
}
