import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Load app icon from bundled resource (xcassets not available in SPM builds)
        #if SWIFT_PACKAGE
        if let iconURL = Bundle.module.url(forResource: "AppIcon", withExtension: "png", subdirectory: "Resources"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApplication.shared.applicationIconImage = icon
        }
        #endif

        // Created here, before SwiftUI gets the chance to put its Open panel on
        // screen. AppKit says outright whether the launch came with a document,
        // so this needs no delay and no guessing from document counts.
        let isDefaultLaunch = notification
            .userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if isDefaultLaunch {
            openWelcomeDocument()
        }

        installTitleBarDoubleClickFix()

        // The saved theme has to land before the first window draws, or the app
        // flashes the system appearance and then corrects itself.
        AppSettings.shared.applyAppearance()

        // Prompt to set as default Markdown app on first launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            DefaultAppHelper.promptIfFirstLaunch()
        }
    }

    /// Reopening — the Dock icon, or opening the app while it is already
    /// running — with every window closed otherwise lands on the Open panel.
    /// A new empty document is the more useful answer; the welcome sample
    /// belongs to a cold launch only.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        NSDocumentController.shared.newDocument(nil)
        return false
    }

    /// Double-clicking the title bar does nothing over most of its width:
    /// with a unified toolbar, the window title sits in a container view that
    /// stretches from the traffic lights to the first toolbar item and keeps
    /// double-clicks to itself instead of handing them to the title bar. Only
    /// the thin strip above that container still zooms. The window gets the
    /// system double-click action here instead.
    private func installTitleBarDoubleClickFix() {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard event.clickCount == 2,
                  let window = event.window,
                  let frameView = window.contentView?.superview,
                  let hit = frameView.hitTest(frameView.convert(event.locationInWindow, from: nil)),
                  Self.isToolbarTitle(hit)
            else { return event }
            Self.performTitleBarDoubleClick(on: window)
            return nil
        }
    }

    /// Whether `view` is the toolbar's title (or a view inside it) rather than
    /// a toolbar item, which must keep its own double-click.
    private static func isToolbarTitle(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let view = current {
            let name = String(describing: type(of: view))
            if name == "NSToolbarTitleView" { return true }
            if name == "NSToolbarItemViewer" || view is NSButton { return false }
            current = view.superview
        }
        return false
    }

    /// Mirrors System Settings > Desktop & Dock > "Double-click a window's
    /// title bar to". Zoom covers both "Zoom" and "Fill": the standard zoom
    /// frame of a document window is the full visible screen.
    private static func performTitleBarDoubleClick(on window: NSWindow) {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize":
            window.miniaturize(nil)
        case "None":
            break
        default:
            window.zoom(nil)
        }
    }

    /// SwiftUI's DocumentGroup presents the Open panel when the app launches
    /// with nothing to open, and never consults the AppKit delegate methods for
    /// untitled files. Creating the document here is what brings the app up on
    /// the welcome document instead.
    private func openWelcomeDocument() {
        guard NSDocumentController.shared.documents.isEmpty else { return }
        WelcomeDocument.armForNextDocument()
        NSDocumentController.shared.newDocument(nil)
    }
}

@main
struct MarkdownPrismApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // New, Open, Open Recent, Save, Save As, Duplicate, Rename, Revert, the
        // unsaved-changes prompts, window tabs and per-document dirty state all
        // come from the document architecture; only the commands below are the
        // app's own.
        DocumentGroup(newDocument: WelcomeDocument.makeDocument()) { file in
            ContentView(document: file.$document, fileURL: file.fileURL)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Divider()
                Button("Set as Default Markdown App...") {
                    DefaultAppHelper.setAsDefault()
                }
            }
            EditorCommands()
        }

        Settings {
            SettingsView(settings: AppSettings.shared)
        }
    }
}

struct EditorCommands: Commands {
    @FocusedValue(\.diffCommand) var diffCommand
    @FocusedValue(\.nextChangeAction) var nextChangeAction
    @FocusedValue(\.previousChangeAction) var previousChangeAction
    @FocusedValue(\.zoomInAction) var zoomInAction
    @FocusedValue(\.zoomOutAction) var zoomOutAction
    @FocusedValue(\.resetZoomAction) var resetZoomAction
    @FocusedValue(\.findAction) var findAction
    @FocusedValue(\.findNextAction) var findNextAction
    @FocusedValue(\.findPreviousAction) var findPreviousAction
    @FocusedValue(\.dismissFindAction) var dismissFindAction
    @FocusedValue(\.showReplaceAction) var showReplaceAction

    @FocusedValue(\.outputAction) var outputAction

    var body: some Commands {
        CommandGroup(replacing: .printItem) {
            Button("Export as PDF…") { outputAction?(true) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(outputAction == nil)
            Button("Print…") { outputAction?(false) }
                .keyboardShortcut("p")
                .disabled(outputAction == nil)
        }

        CommandGroup(after: .toolbar) {
            Menu("Show Changes") {
                Picker("Compare With", selection: baselineBinding) {
                    ForEach(DiffBaseline.allCases) { baseline in
                        Text(baseline.label).tag(baseline)
                    }
                }
                .pickerStyle(.inline)
            }
            .disabled(diffCommand == nil)

            // The one comparison worth a shortcut: what changed since the last
            // commit, which is what someone reviewing an agent's edits wants.
            Button("Show Changes Since Last Commit") {
                guard let diffCommand else { return }
                diffCommand.select(diffCommand.current == .lastCommit ? .off : .lastCommit)
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(diffCommand == nil)

            // Stepping between changes is what makes a long document readable;
            // both are disabled unless there is something to step through.
            Button("Next Change") {
                nextChangeAction?()
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(nextChangeAction == nil)

            Button("Previous Change") {
                previousChangeAction?()
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(previousChangeAction == nil)

            Divider()
        }

        CommandGroup(after: .toolbar) {
            Button("Zoom In") {
                zoomInAction?()
            }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(zoomInAction == nil)

            Button("Zoom Out") {
                zoomOutAction?()
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(zoomOutAction == nil)

            Button("Actual Size") {
                resetZoomAction?()
            }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(resetZoomAction == nil)
        }

        CommandGroup(after: .textEditing) {
            Button("Find…") {
                findAction?()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(findAction == nil)

            Button("Find Next") {
                findNextAction?()
            }
            .keyboardShortcut("g", modifiers: .command)
            .disabled(findNextAction == nil)

            Button("Find Previous") {
                findPreviousAction?()
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(findPreviousAction == nil)

            Button("Find & Replace…") {
                showReplaceAction?()
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(showReplaceAction == nil)

            Button("Dismiss Find") {
                dismissFindAction?()
            }
            .keyboardShortcut(.escape, modifiers: [])
            .disabled(dismissFindAction == nil)
        }
    }

    /// Reads and writes the focused window's comparison. With no document
    /// focused the menu is disabled, so the setter has nothing to reach.
    private var baselineBinding: Binding<DiffBaseline> {
        Binding(
            get: { diffCommand?.current ?? .off },
            set: { diffCommand?.select($0) }
        )
    }
}
