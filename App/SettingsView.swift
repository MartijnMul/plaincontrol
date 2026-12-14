import AppKit
import PlaincontrolCore
import SwiftUI
import UniformTypeIdentifiers

/// The settings window: a tab per part of the settings file, each change written to the file
/// at once.
struct SettingsView: View {
    let model: SettingsModel
    let updater: Updater

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                SettingsPage(model: model, height: updater.isAvailable ? 850 : 710, restore: GeneralSettings.restore) {
                    GeneralSettings(model: model, updater: updater)
                }
            }
            Tab("Projects", systemImage: "folder") {
                SettingsPage(model: model, height: 660, restore: ProjectSettings.restore) {
                    ProjectSettings(model: model)
                }
            }
            Tab("Windows", systemImage: "rectangle.split.3x1") {
                SettingsPage(model: model, height: 500, restore: WindowSettings.restore) {
                    WindowSettings(model: model)
                }
            }
            Tab("Advanced", systemImage: "gearshape.2") {
                SettingsPage(model: model, height: 220) {
                    AdvancedSettings(model: model)
                }
            }
        }
        .frame(width: 600)
        .onAppear { model.startWatching() }
        .onDisappear { model.stopWatching() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
        .alert(
            "The settings file was written anew",
            isPresented: Binding(get: { model.backup != nil }, set: { if !$0 { model.backup = nil } })
        ) {
            Button("OK") {}
        } message: {
            let backup = model.backup.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? ""
            Text("Its text could not be changed in place, so the file as it was is kept as \(backup).")
        }
    }
}

/// What Restore Defaults puts back on a tab.
private struct Restore {
    /// What stays as it is, to say before restoring, if anything.
    var keeps: String?
    /// Whether the tab's settings are all at their defaults in a configuration.
    let isDone: (LauncherConfig) -> Bool
    let apply: (inout LauncherConfig) -> Void
}

/// A tab's settings, greyed out while the file cannot be read, with the way to restore the
/// tab's defaults below them, if it has any.
private struct SettingsPage<Content: View>: View {
    let model: SettingsModel
    /// The tab's height, so every setting shows without scrolling.
    let height: CGFloat
    var restore: Restore?
    @ViewBuilder let content: Content
    @State private var isConfirmingRestore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = model.problem {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text("\(LauncherController.settingsFileForDisplay) cannot be read: \(problem)")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open File") { model.openFile() }
                }
                .padding([.horizontal, .top], 20)
            }
            content.disabled(model.problem != nil)
            if let restore {
                HStack {
                    Spacer()
                    Button("Restore Defaults…") { isConfirmingRestore = true }
                        .disabled(model.problem != nil || restore.isDone(model.config))
                }
                .padding([.horizontal, .bottom], 20)
            }
        }
        .frame(height: height)
        .background(NoInitialFocus())
        .confirmationDialog("Restore the defaults on this tab?", isPresented: $isConfirmingRestore) {
            Button("Restore Defaults") { restore.map { model.change($0.apply) } }
        } message: {
            if let keeps = restore?.keeps { Text(keeps) }
        }
    }
}

/// Keeps the window from putting the keyboard focus in its first text field when it opens or
/// shows another tab, as macOS does by itself; a click or Tab still puts it there.
private struct NoInitialFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FocusClearingView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class FocusClearingView: NSView {
        private var observer: (any NSObjectProtocol)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
            guard let window else { return }
            DispatchQueue.main.async { [weak window] in window?.makeFirstResponder(nil) }
            // A window that opens now takes its first responder once it becomes key.
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let observer = self.observer else { return }
                    NotificationCenter.default.removeObserver(observer)
                    self.observer = nil
                    self.window?.makeFirstResponder(nil)
                }
            }
        }
    }
}

/// A setting: its title and note, its control, and whether it is at its default, with a
/// button that puts it back when it is not.
private struct SettingRow<Control: View>: View {
    let title: String
    var note: String?
    let isDefault: Bool
    /// The default, as the control shows it.
    let defaultValue: String
    let reset: () -> Void
    @ViewBuilder let control: Control

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                control.labelsHidden()
                DefaultMark(isDefault: isDefault, defaultValue: defaultValue, reset: reset)
            }
        } label: {
            Text(title)
            if let note { Text(note) }
        }
    }
}

/// "Default" for a setting at its default, or else a button that puts it back.
private struct DefaultMark: View {
    let isDefault: Bool
    let defaultValue: String
    let reset: () -> Void

    var body: some View {
        Group {
            if isDefault {
                Text("Default").foregroundStyle(.tertiary)
            } else {
                Button("Reset", systemImage: "arrow.uturn.backward", action: reset)
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(.borderless)
                    .help("Back to the default: \(defaultValue)")
            }
        }
        .font(.caption)
        .frame(width: 56, alignment: .leading)
    }
}

extension SettingsModel {
    /// Every setting at its default.
    static let defaults = LauncherConfig()

    /// Whether `setting` is at its default.
    func isDefault<Value: Equatable>(_ setting: KeyPath<LauncherConfig, Value>) -> Bool {
        config[keyPath: setting] == Self.defaults[keyPath: setting]
    }

    /// Puts `setting` back to its default.
    func reset<Value>(_ setting: WritableKeyPath<LauncherConfig, Value>) {
        change { $0[keyPath: setting] = Self.defaults[keyPath: setting] }
    }

    /// A binding to one setting, which writes each change to the file.
    func binding<Value>(_ setting: WritableKeyPath<LauncherConfig, Value>) -> Binding<Value> {
        Binding {
            self.config[keyPath: setting]
        } set: { value in
            self.change { $0[keyPath: setting] = value }
        }
    }
}

// MARK: General

private struct GeneralSettings: View {
    let model: SettingsModel
    @Bindable var updater: Updater
    @State private var isTrusted = LauncherHotkey.isAllowed
    @State private var isEditingCommands = false

    static let restore = Restore(
        keeps: "Your commands without a project stay.",
        isDone: { config in
            let defaults = SettingsModel.defaults
            return config.holdKey == defaults.holdKey && config.terminal == defaults.terminal
                && config.editor == defaults.editor && config.browser == defaults.browser
                && config.claudeCommand == defaults.claudeCommand
                && config.actionOrder == defaults.actionOrder
        },
        apply: { config in
            let defaults = SettingsModel.defaults
            config.holdKey = defaults.holdKey
            config.terminal = defaults.terminal
            config.editor = defaults.editor
            config.browser = defaults.browser
            config.claudeCommand = defaults.claudeCommand
            config.actionOrder = defaults.actionOrder
        })

    var body: some View {
        let defaults = SettingsModel.defaults
        Form {
            SettingRow(
                title: "Hold to open the launcher", isDefault: model.isDefault(\.holdKey),
                defaultValue: defaults.holdKey.title, reset: { model.reset(\.holdKey) }
            ) {
                Picker("Hold to open the launcher", selection: model.binding(\.holdKey)) {
                    ForEach(HoldKey.allCases, id: \.self) { key in
                        Text(key.title).tag(key)
                    }
                }
                .fixedSize()
            }
            AppPicker(title: "Terminal", role: .terminal, setting: \.terminal, model: model)
            AppPicker(title: "Editor", role: .editor, setting: \.editor, model: model)
            AppPicker(title: "Browser", role: .browser, setting: \.browser, model: model)
            SettingRow(
                title: "Claude Code command", note: "What Claude Code in a terminal runs in the project's folder.",
                isDefault: model.isDefault(\.claudeCommand), defaultValue: defaults.claudeCommand,
                reset: { model.reset(\.claudeCommand) }
            ) {
                CommittingField("Claude Code command", value: model.config.claudeCommand, prompt: "claude") { command in
                    model.change { $0.claudeCommand = command.isEmpty ? "claude" : command }
                }
                .textFieldStyle(.roundedBorder)
                .monospaced()
                .multilineTextAlignment(.leading)
                .frame(width: 200)
            }
            LabeledContent {
                let names = model.config.globalCommands.map(\.name)
                Button(names.isEmpty ? "Add…" : names.joined(separator: ", ")) { isEditingCommands = true }
                    .buttonStyle(.link)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(names.isEmpty ? "Add commands to run from the launcher" : "Edit the commands")
            } label: {
                Text("Commands without a project")
                Text("Listed with the apps, Left on the launcher's list.")
            }
            Section {
                Picker("Order of a project's actions", selection: model.binding(\.actionOrder)) {
                    ForEach(ActionOrder.allCases, id: \.self) { order in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(order.title)
                            Text(order.note).font(.callout).foregroundStyle(.secondary)
                        }
                        .tag(order)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            } header: {
                HStack {
                    Text("Order of a project's actions")
                    Spacer()
                    DefaultMark(
                        isDefault: model.isDefault(\.actionOrder), defaultValue: defaults.actionOrder.title,
                        reset: { model.reset(\.actionOrder) })
                }
            }
            Section {
                LabeledContent("Accessibility") {
                    if isTrusted {
                        Text("Allowed")
                    } else {
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(LauncherHotkey.accessibilitySettings)
                        }
                    }
                    Text("The launcher needs it to notice its key and to take your typing while it is open.")
                }
            }
            if updater.isAvailable {
                // Kept by Sparkle, not in the settings file, so Restore Defaults leaves it alone.
                Section {
                    Toggle(isOn: $updater.checksAutomatically) {
                        Text("Check for updates automatically")
                        Text("Once a day, Plaincontrol asks GitHub for a newer version. It sends nothing about you.")
                    }
                    Toggle(isOn: $updater.installsAutomatically) {
                        Text("Install updates automatically")
                        Text(
                            "A new version installs while you're away from your Mac, or when you choose Restart to Update in its menu."
                        )
                    }
                    .disabled(!updater.checksAutomatically)
                    LabeledContent("Updates") {
                        Button("Check Now") { updater.checkForUpdates() }
                            .disabled(!updater.canCheck)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $isEditingCommands) {
            CommandsSheet(model: model, project: nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isTrusted = LauncherHotkey.isAllowed
        }
    }
}

/// A choice of app for the terminal, the editor or the browser: automatic, one of those found
/// on this Mac, or any other.
private struct AppPicker: View {
    let title: String
    let role: AppRole
    let setting: WritableKeyPath<LauncherConfig, String?>
    let model: SettingsModel

    private static let automatic = ""
    private static let other = "\u{0}other"

    var body: some View {
        let launcher = model.launcher
        let value = model.config[keyPath: setting]
        // The setting's app, by bundle identifier where it can be found.
        let current = value.map { Apps.app(for: $0).flatMap(Apps.bundleIdentifier(of:)) ?? $0 } ?? Self.automatic
        var apps = launcher.installedApps(role).sorted {
            Apps.name(ofApp: $0).localizedStandardCompare(Apps.name(ofApp: $1)) == .orderedAscending
        }
        if current != Self.automatic, !apps.contains(current) { apps.insert(current, at: 0) }
        let automatic = launcher.automaticApp(role).map { "Automatic (\(Apps.name(ofApp: $0)))" } ?? "Automatic"

        let reset = { model.change { $0[keyPath: setting] = nil } }
        return SettingRow(
            title: title, note: note(for: current == Self.automatic ? nil : current),
            isDefault: value == nil, defaultValue: automatic, reset: reset
        ) {
            Picker(title, selection: Binding(get: { current }, set: choose)) {
                Text(automatic).tag(Self.automatic)
                Divider()
                ForEach(apps, id: \.self) { app in
                    Text(label(of: app)).tag(app)
                }
                Divider()
                Text("Other…").tag(Self.other)
            }
            .fixedSize()
        }
    }

    private func label(of app: String) -> String {
        guard Apps.isInstalled(app) else {
            return Apps.app(for: app) == nil ? "“\(app)” (not found)" : app
        }
        let name = Apps.name(ofApp: app)
        return role == .terminal && !model.launcher.canOpenWindows(in: app) ? "\(name) (can't open windows yet)" : name
    }

    /// What to know about the chosen app, or about the one chosen without a setting.
    private func note(for app: String?) -> String? {
        switch role {
        case .terminal: terminalNote(for: app)
        case .editor: nil
        case .browser: browserNote(for: app ?? model.launcher.automaticApp(.browser))
        }
    }

    /// What to know about the browser `app`: whether it opens a window of its own.
    private func browserNote(for app: String?) -> String? {
        guard let app, Apps.isInstalled(app), !model.launcher.canOpenWindows(inBrowser: app) else { return nil }
        return "\(Apps.name(ofApp: app)) can't be asked for a new window, so a dev server's page opens as a link would."
    }

    /// What to know about the terminal `app`, or about the one chosen without a setting.
    private func terminalNote(for app: String?) -> String? {
        let launcher = model.launcher
        guard let app, Apps.isInstalled(app), !launcher.canOpenWindows(in: app) else { return nil }
        let fallback = launcher.automaticApp(.terminal).map(Apps.name(ofApp:)) ?? "iTerm2"
        return
            "\(AppInfo.name) cannot open \(Apps.name(ofApp: app)) windows yet, so new terminal windows open in \(fallback)."
    }

    private func choose(_ choice: String) {
        switch choice {
        case Self.automatic: model.change { $0[keyPath: setting] = nil }
        case Self.other:
            // After the menu has closed.
            Task { @MainActor in
                let panel = NSOpenPanel()
                panel.directoryURL = URL(filePath: "/Applications")
                panel.allowedContentTypes = [.application]
                panel.prompt = "Choose"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                set(Apps.bundleIdentifier(of: url).map(Self.value(for:)) ?? url.path(percentEncoded: false))
            }
        default: set(Self.value(for: choice))
        }
    }

    private func set(_ value: String) {
        guard value != model.config[keyPath: setting] else { return }
        model.change { $0[keyPath: setting] = value }
    }

    /// What the settings file says for the app with `bundleIdentifier`: its name, where the
    /// name finds it, and else its bundle identifier.
    private static func value(for bundleIdentifier: String) -> String {
        guard let url = Apps.app(bundleIdentifier: bundleIdentifier) else { return bundleIdentifier }
        let name = Apps.name(of: url)
        return Apps.app(for: name).flatMap(Apps.bundleIdentifier(of:)) == bundleIdentifier ? name : bundleIdentifier
    }
}

extension HoldKey {
    var title: String {
        switch self {
        case .rightOption: "Right Option"
        case .rightCommand: "Right Command"
        case .rightControl: "Right Control"
        case .rightShift: "Right Shift"
        }
    }
}

extension ActionOrder {
    fileprivate var title: String {
        switch self {
        case .fixed: "Always the same"
        case .selected: "Same order, most used selected"
        case .usage: "Most used first"
        }
    }

    fileprivate var note: String {
        switch self {
        case .fixed: "The first action is selected."
        case .selected: "The action you use most in a project is selected, so Return runs it."
        case .usage: "The actions you use most in a project come first; their digits move with them."
        }
    }
}

/// A text field that writes its text when the user presses Return or leaves the field, not
/// at every key.
private struct CommittingField: View {
    let title: String
    let value: String
    let prompt: String
    var note: String?
    let commit: (String) -> Void
    @State private var text: String
    @FocusState private var isFocused: Bool

    init(_ title: String, value: String, prompt: String, note: String? = nil, commit: @escaping (String) -> Void) {
        self.title = title
        self.value = value
        self.prompt = prompt
        self.note = note
        self.commit = commit
        _text = State(initialValue: value)
    }

    var body: some View {
        TextField(text: $text, prompt: Text(prompt)) {
            Text(title)
            if let note { Text(note) }
        }
        .focused($isFocused)
        .onSubmit(save)
        .onChange(of: isFocused) { if !isFocused { save() } }
        .onChange(of: value) { if !isFocused { text = value } }
    }

    private func save() {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text != value { commit(text) }
    }
}

// MARK: Projects

private struct ProjectSettings: View {
    let model: SettingsModel
    @State private var selectedProjects = Set<Project.ID>()
    @State private var selectedRoots = Set<String>()
    /// The project whose commands the sheet shows, while it shows.
    @State private var commandsProject: Project?

    static let restore = Restore(
        keeps: "Your projects and folders with projects stay.",
        isDone: { config in
            config.activeDays == SettingsModel.defaults.activeDays && config.zoxide == SettingsModel.defaults.zoxide
        },
        apply: { config in
            config.activeDays = SettingsModel.defaults.activeDays
            config.zoxide = SettingsModel.defaults.zoxide
        })

    var body: some View {
        let config = model.config
        Form {
            Section {
                Table(config.projects, selection: $selectedProjects) {
                    TableColumn("Name") { project in
                        let folderName = (project.path as NSString).lastPathComponent
                        CommittingField(
                            "Name", value: project.name == folderName ? "" : project.name, prompt: folderName
                        ) { name in
                            change(project) { $0 = Project(path: project.path, name: name) }
                        }
                        .labelsHidden()
                    }
                    TableColumn("Folder") { project in
                        Text((project.path as NSString).abbreviatingWithTildeInPath)
                            .help(project.path)
                            .truncationMode(.head)
                    }
                    TableColumn("Dev server command") { project in
                        CommittingField(
                            "Dev server command", value: config.devCommand(for: project) ?? "",
                            prompt: DevServer.command(in: project.path) ?? "None"
                        ) { command in
                            model.change { $0.devCommands[project.resolvedPath] = command.isEmpty ? nil : command }
                        }
                        .labelsHidden()
                    }
                    TableColumn("Commands") { project in
                        let names = config.commands(for: project).map(\.name)
                        Button(names.isEmpty ? "Add…" : names.joined(separator: ", ")) { commandsProject = project }
                            .buttonStyle(.link)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(names.isEmpty ? "Add commands to run from the launcher" : "Edit the commands")
                    }
                }
                .frame(height: 150)
                AddRemoveButtons(canRemove: !selectedProjects.isEmpty) {
                    let folders = Self.chooseFolders().filter { path in !config.projects.contains { $0.path == path } }
                    guard !folders.isEmpty else { return }
                    model.change { $0.projects += folders.map { Project(path: $0) } }
                } remove: {
                    let removed = selectedProjects
                    selectedProjects = []
                    model.change { config in
                        for project in config.projects where removed.contains(project.id) {
                            config.devCommands[project.resolvedPath] = nil
                            config.commands[project.resolvedPath] = nil
                        }
                        config.projects.removeAll { removed.contains($0.id) }
                    }
                }
            } header: {
                Text("Projects")
                Text(
                    "Always listed. An empty name is the folder's; an empty dev server command is the one the launcher finds, shown in grey. Commands are a project's own actions in the launcher."
                )
            }
            Section {
                let found = model.launcher.foundProjects()
                List(found) { project in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(project.name)
                            Text((project.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .truncationMode(.head)
                        }
                        .help(project.path)
                        Spacer()
                        Button("Always List") {
                            model.change { $0.projects.append(Project(path: project.path)) }
                        }
                    }
                }
                .frame(height: 150)
                .overlay {
                    if found.isEmpty {
                        Text("None yet").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Found by the launcher")
                Text(
                    "Listed while you work in them: from your sessions, the launcher, zoxide and the folders below. Always List keeps one listed."
                )
            }
            Section {
                List(config.roots, id: \.self, selection: $selectedRoots) { root in
                    Text((root as NSString).abbreviatingWithTildeInPath).help(root)
                }
                .frame(height: 90)
                AddRemoveButtons(canRemove: !selectedRoots.isEmpty) {
                    let folders = Self.chooseFolders().filter { !config.roots.contains($0) }
                    guard !folders.isEmpty else { return }
                    model.change { $0.roots += folders }
                } remove: {
                    let removed = selectedRoots
                    selectedRoots = []
                    model.change { $0.roots.removeAll(where: removed.contains) }
                }
                SettingRow(
                    title: "Keep a project listed for", note: "After its last commit, changed file or use.",
                    isDefault: model.isDefault(\.activeDays), defaultValue: "\(SettingsModel.defaults.activeDays) days",
                    reset: { model.reset(\.activeDays) }
                ) {
                    Text("\(config.activeDays) days").monospacedDigit()
                    Stepper(
                        "Days", value: model.binding(\.activeDays), in: LauncherConfigFile.minimumActiveDays...3650)
                }
            } header: {
                Text("Folders with projects")
                Text("Their subfolders are listed while you work in them, and found by a search after that.")
            }
            Section {
                let hasZoxide = Zoxide.executable() != nil
                SettingRow(
                    title: "Use zoxide's folders",
                    note: hasZoxide
                        ? "Also list the folders you visit most with zoxide. Its data is only read."
                        : "zoxide is not installed, so this has no effect.",
                    isDefault: model.isDefault(\.zoxide), defaultValue: SettingsModel.defaults.zoxide ? "On" : "Off",
                    reset: { model.reset(\.zoxide) }
                ) {
                    Toggle("Use zoxide's folders", isOn: model.binding(\.zoxide)).toggleStyle(.switch)
                        .disabled(!hasZoxide)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $commandsProject) { project in
            CommandsSheet(model: model, project: project)
        }
    }

    private func change(_ project: Project, _ change: @escaping (inout Project) -> Void) {
        model.change { config in
            guard let index = config.projects.firstIndex(where: { $0.id == project.id }) else { return }
            change(&config.projects[index])
        }
    }

    /// Folders the user picks, by their paths.
    private static func chooseFolders() -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL.homeDirectory
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.map { ($0.path(percentEncoded: false) as NSString).standardizingPath }
    }
}

// MARK: Advanced

/// Where the settings are kept, and the way to edit them as text.
private struct AdvancedSettings: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Button("Edit as Text…") { model.openFile() }
                } label: {
                    Text("Settings file")
                    Text(LauncherController.settingsFileForDisplay)
                }
            } footer: {
                Text(
                    "The settings in this window are kept in this file, which you can also edit by hand or keep in your dotfiles. The window keeps your comments and follows the changes you save."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

/// The + and − buttons below a list.
/// The commands of a project, or those without a project: a list to put in order, with a form
/// to add a command or change one.
private struct CommandsSheet: View {
    let model: SettingsModel
    /// The project, or nil for the commands without a project.
    let project: Project?
    /// The command being added or changed, while the form shows.
    @State private var draft: CommandDraft?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let draft {
                CommandForm(
                    original: draft.original, folder: project?.path ?? NSHomeDirectory(), isProject: project != nil,
                    takenNames: commands.map(\.name).filter { $0 != draft.original?.name },
                    save: save, delete: draft.original.map { original in { remove(original) } },
                    cancel: { self.draft = nil })
            } else {
                list
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private var commands: [ProjectCommand] { commands(in: model.config) }

    private func commands(in config: LauncherConfig) -> [ProjectCommand] {
        project.map(config.commands(for:)) ?? config.globalCommands
    }

    /// Sets the commands in `config`.
    private func set(_ commands: [ProjectCommand], in config: inout LauncherConfig) {
        if let project {
            config.commands[project.resolvedPath] = commands.isEmpty ? nil : commands
        } else {
            config.globalCommands = commands
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(project.map { "Commands of \($0.name)" } ?? "Commands Without a Project")
                    .font(.title3.weight(.semibold))
                Text(
                    project == nil
                        ? "The launcher lists these after the apps, Left on its list. Each runs in a new terminal window in your home folder."
                        : "Each command is an action of the project in the launcher, after its dev server. It runs in a new terminal window in the project's folder."
                )
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if commands.isEmpty {
                ContentUnavailableView {
                    Label("No Commands", systemImage: "terminal")
                } description: {
                    Text(
                        project == nil
                            ? "Add one for something you run now and then and would rather not remember, such as one that wakes up another computer."
                            : "Add one for something only this project needs, such as a deploy, or a script that wakes up a server and connects to it."
                    )
                } actions: {
                    Button("Add Command…") { draft = CommandDraft() }
                }
                .frame(maxWidth: .infinity, minHeight: 200)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            } else {
                List {
                    ForEach(commands) { command in
                        CommandRow(command: command) {
                            draft = CommandDraft(command)
                        } remove: {
                            remove(command)
                        }
                    }
                    .onMove(perform: move)
                }
                .listStyle(.bordered)
                .frame(height: min(CGFloat(commands.count) * 52 + 12, 280))
                if commands.count > 1 {
                    Text(
                        "Drag a command to move it. The launcher shows them in this order, unless it orders actions by use."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            HStack {
                if !commands.isEmpty {
                    Button("Add Command…", systemImage: "plus") { draft = CommandDraft() }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func save(_ command: ProjectCommand) {
        let original = draft?.original
        model.change { config in
            var commands = commands(in: config)
            if let original, let index = commands.firstIndex(of: original) {
                commands[index] = command
            } else {
                commands.append(command)
            }
            set(commands, in: &config)
        }
        draft = nil
    }

    private func remove(_ command: ProjectCommand) {
        model.change { config in
            set(commands(in: config).filter { $0 != command }, in: &config)
        }
        draft = nil
    }

    private func move(from source: IndexSet, to destination: Int) {
        model.change { config in
            var commands = commands(in: config)
            commands.move(fromOffsets: source, toOffset: destination)
            set(commands, in: &config)
        }
    }
}

/// A command in the list: its name, with what it runs below it.
private struct CommandRow: View {
    let command: ProjectCommand
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(command.name).fontWeight(.medium)
                Text(command.run)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(command.run)
            }
            Spacer(minLength: 12)
            Button("Edit…", action: edit)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: edit)
        .contextMenu {
            Button("Edit…", action: edit)
            Button("Delete", role: .destructive, action: remove)
        }
    }
}

/// That the form shows, to add a command or to change `original`.
private struct CommandDraft {
    var original: ProjectCommand?

    init(_ original: ProjectCommand? = nil) {
        self.original = original
    }
}

/// The form to add a command or change one.
private struct CommandForm: View {
    /// The command it changes, or nil to add one.
    let original: ProjectCommand?
    /// The folder it runs in.
    let folder: String
    /// Whether it is a project's command.
    let isProject: Bool
    /// The names of the other commands in its list, which this one can't take.
    let takenNames: [String]
    let save: (ProjectCommand) -> Void
    let delete: (() -> Void)?
    let cancel: () -> Void
    // The form keeps its own text, so closing it never reads a draft that is gone.
    @State private var nameText: String
    @State private var runText: String
    @FocusState private var focus: Field?

    private enum Field { case name, run }

    init(
        original: ProjectCommand?, folder: String, isProject: Bool, takenNames: [String],
        save: @escaping (ProjectCommand) -> Void, delete: (() -> Void)?, cancel: @escaping () -> Void
    ) {
        self.original = original
        self.folder = folder
        self.isProject = isProject
        self.takenNames = takenNames
        self.save = save
        self.delete = delete
        self.cancel = cancel
        _nameText = State(initialValue: original?.name ?? "")
        _runText = State(initialValue: original?.run ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(original == nil ? "New Command" : "Edit Command").font(.title3.weight(.semibold))
            Form {
                TextField("Name:", text: $nameText, prompt: Text("Connect to server"))
                    .focused($focus, equals: .name)
                    .onSubmit { focus = .run }
                TextField("Command:", text: $runText, prompt: Text("ssh my-server"), axis: .vertical)
                    .font(.body.monospaced())
                    .lineLimit(4...10)
                    .focused($focus, equals: .run)
                    .onSubmit(submit)
            }
            .formStyle(.columns)
            Group {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Text(
                        "Runs in a new terminal window in \((folder as NSString).abbreviatingWithTildeInPath), which stays open when it ends."
                    )
                    .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                if let delete {
                    Button("Delete", role: .destructive, action: delete)
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(original == nil ? "Add" : "Save", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(command == nil)
            }
        }
        .onAppear { focus = original == nil ? .name : .run }
    }

    private var name: String { nameText.trimmingCharacters(in: .whitespaces) }
    private var run: String { runText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why the command can't be saved yet, where that needs saying.
    private var problem: String? {
        guard takenNames.contains(name) else { return nil }
        return isProject
            ? "Another command of this project is called “\(name)”." : "Another command is called “\(name)”."
    }

    /// The command to save, once it has a name of its own and something to run.
    private var command: ProjectCommand? {
        guard !name.isEmpty, !run.isEmpty, problem == nil else { return nil }
        return ProjectCommand(name: name, run: run)
    }

    private func submit() {
        if let command { save(command) }
    }
}

private struct AddRemoveButtons: View {
    let canRemove: Bool
    let add: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: add) { Image(systemName: "plus") }
                .help("Add a folder")
            Button(action: remove) { Image(systemName: "minus") }
                .disabled(!canRemove)
                .help("Remove the selected")
        }
        .buttonStyle(.borderless)
    }
}

// MARK: Windows

private struct WindowSettings: View {
    let model: SettingsModel

    static let restore = Restore(
        isDone: { $0.windows == SettingsModel.defaults.windows },
        apply: { $0.windows = SettingsModel.defaults.windows })

    var body: some View {
        let layout = model.config.windows
        Form {
            Section {
                SettingRow(
                    title: "Place new windows in columns",
                    note:
                        "Every screen is split into columns, and a window the launcher opens takes a free one, nearest you first. Off, each app places its windows.",
                    isDefault: (layout != nil) == (SettingsModel.defaults.windows != nil), defaultValue: "On",
                    reset: { model.change { $0.windows = $0.windows ?? WindowLayout() } }
                ) {
                    Toggle(
                        "Place new windows in columns",
                        isOn: Binding(
                            get: { layout != nil },
                            set: { isOn in model.change { $0.windows = isOn ? $0.windows ?? WindowLayout() : nil } })
                    )
                    .toggleStyle(.switch)
                }
            }
            if let layout {
                Section("Columns") {
                    columns("On the built-in screen", \.builtInColumns, layout)
                    columns("On other screens", \.externalColumns, layout)
                }
                Section("The editor takes") {
                    columns("On the built-in screen", \.editorBuiltInColumns, layout)
                    columns("On other screens", \.editorExternalColumns, layout)
                }
                ScreenOrderSection(model: model, screens: layout.screens)
                Section {
                    SettingRow(
                        title: "Gap around and between windows", isDefault: layout.gap == WindowLayout().gap,
                        defaultValue: "\(WindowLayout().gap.formatted()) points", reset: { reset(\.gap) }
                    ) {
                        Text("\(layout.gap.formatted()) points").monospacedDigit()
                        Stepper("Gap", value: binding(\.gap), in: LauncherConfigFile.gapRange, step: 1)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func columns(_ title: String, _ setting: WritableKeyPath<WindowLayout, Int>, _ layout: WindowLayout)
        -> some View
    {
        let reset = { self.reset(setting) }
        return SettingRow(
            title: title, isDefault: layout[keyPath: setting] == WindowLayout()[keyPath: setting],
            defaultValue: Self.columns(WindowLayout()[keyPath: setting]), reset: reset
        ) {
            Text(Self.columns(layout[keyPath: setting])).monospacedDigit()
            Stepper(title, value: binding(setting), in: LauncherConfigFile.columnRange)
        }
    }

    private static func columns(_ count: Int) -> String {
        "\(count) \(count == 1 ? "column" : "columns")"
    }

    private func reset<Value>(_ setting: WritableKeyPath<WindowLayout, Value>) {
        binding(setting).wrappedValue = WindowLayout()[keyPath: setting]
    }

    private func binding<Value>(_ setting: WritableKeyPath<WindowLayout, Value>) -> Binding<Value> {
        Binding {
            (model.config.windows ?? WindowLayout())[keyPath: setting]
        } set: { value in
            model.change { config in
                var layout = config.windows ?? WindowLayout()
                layout[keyPath: setting] = value
                config.windows = layout
            }
        }
    }
}

/// The order of the screens a new window tries, each with the side it fills from.
private struct ScreenOrderSection: View {
    let model: SettingsModel
    let screens: [WindowLayout.ScreenRule]

    var body: some View {
        Section {
            if screens.isEmpty {
                Text(
                    "The screen with the pointer first, then the other screens, then the built-in one, each from the columns nearest you. Add screens to try them first, in an order of your own."
                )
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(screens.enumerated()), id: \.element.screen) { index, rule in
                LabeledContent {
                    HStack(spacing: 6) {
                        Picker("Fill", selection: fill(at: index)) {
                            ForEach(WindowLayout.ScreenFill.allCases, id: \.self) { fill in
                                Text(Self.title(of: fill)).tag(fill)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button("Move Up", systemImage: "chevron.up") { move(index, by: -1) }
                            .disabled(index == 0)
                        Button("Move Down", systemImage: "chevron.down") { move(index, by: 1) }
                            .disabled(index == screens.count - 1)
                        Button("Remove", systemImage: "minus.circle") { remove(index) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                } label: {
                    Text("\(index + 1). \(Self.title(of: rule.screen))")
                    Text(connected(rule.screen).map { "Now \($0)" } ?? "Not connected")
                }
            }
            HStack {
                Menu("Add Screen") {
                    ForEach(
                        WindowLayout.ScreenName.allCases.filter { name in !screens.contains { $0.screen == name } },
                        id: \.self
                    ) {
                        name in
                        Button(Self.title(of: name)) { add(name) }
                    }
                }
                .fixedSize()
                .disabled(screens.count == WindowLayout.ScreenName.allCases.count)
                Spacer()
                DefaultMark(isDefault: screens.isEmpty, defaultValue: "the screen with the pointer first") {
                    change { $0 = [] }
                }
            }
        } header: {
            Text("Screen order")
        } footer: {
            if !screens.isEmpty, screens.count < WindowLayout.ScreenName.allCases.count {
                Text("Screens not in the list come after, in the usual order.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private static func title(of name: WindowLayout.ScreenName) -> String {
        switch name {
        case .builtIn: "Built-in screen"
        case .left: "Screen furthest left"
        case .right: "Screen furthest right"
        }
    }

    private static func title(of fill: WindowLayout.ScreenFill) -> String {
        switch fill {
        case .nearest: "Nearest you first"
        case .fromLeft: "From the left"
        case .fromRight: "From the right"
        case .fromMiddle: "From the middle"
        }
    }

    /// The name of the screen `name` stands for now, if it is connected.
    private func connected(_ name: WindowLayout.ScreenName) -> String? {
        WindowPlacement.index(of: name, in: NSScreen.placementScreens).map { NSScreen.screens[$0].localizedName }
    }

    private func fill(at index: Int) -> Binding<WindowLayout.ScreenFill> {
        Binding {
            screens.indices.contains(index) ? screens[index].fill : .nearest
        } set: { fill in
            change { if $0.indices.contains(index) { $0[index].fill = fill } }
        }
    }

    private func add(_ name: WindowLayout.ScreenName) {
        change { $0.append(WindowLayout.ScreenRule(screen: name)) }
    }

    private func remove(_ index: Int) {
        change { if $0.indices.contains(index) { $0.remove(at: index) } }
    }

    private func move(_ index: Int, by offset: Int) {
        change { screens in
            guard screens.indices.contains(index), screens.indices.contains(index + offset) else { return }
            screens.swapAt(index, index + offset)
        }
    }

    private func change(_ update: (inout [WindowLayout.ScreenRule]) -> Void) {
        model.change { config in
            var layout = config.windows ?? WindowLayout()
            update(&layout.screens)
            config.windows = layout
        }
    }
}
