import Cocoa
import UniformTypeIdentifiers

final class ViewerWindowController: NSWindowController, NSWindowDelegate {
    static var open: [ViewerWindowController] = []
    let viewer = ModelViewerView(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))

    init(url: URL) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = url.lastPathComponent
        w.representedURL = url
        w.titlebarAppearsTransparent = true
        w.contentView = viewer
        w.setFrameAutosaveName("ViewerWindow")
        super.init(window: w)
        w.delegate = self
        w.center()
        viewer.load(url: url)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        ViewerWindowController.open.removeAll { $0 === self }
    }

    @objc func resetView(_ sender: Any?) { viewer.resetCamera() }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var welcome: NSWindow?
    var openedFile = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if !self.openedFile { self.showWelcome() }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openedFile = true
        urls.forEach(openFile)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func openFile(_ url: URL) {
        welcome?.close()
        let wc = ViewerWindowController(url: url)
        ViewerWindowController.open.append(wc)
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "3mf") ?? .data]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { panel.urls.forEach(openFile) }
    }

    func showWelcome() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 260),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "3MF Viewer"
        w.isReleasedWhenClosed = false
        let title = NSTextField(labelWithString: "3MF Quick Look is installed")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        let body = NSTextField(wrappingLabelWithString:
            "Select any .3mf file in Finder and press Space to preview it in 3D. Drag to orbit, pinch or scroll to zoom. Finder icons also show the model.\n\nNo preview? Turn on 3MF Viewer in System Settings → General → Login Items & Extensions → Quick Look, then relaunch Finder.")
        body.textColor = .secondaryLabelColor
        let button = NSButton(title: "Open 3MF File…", target: self, action: #selector(openDocument(_:)))
        button.keyEquivalent = "\r"
        let stack = NSStackView(views: [title, body, button])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        body.preferredMaxLayoutWidth = 392
        w.contentView = stack
        w.center()
        w.makeKeyAndOrderFront(nil)
        welcome = w
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About 3MF Viewer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide 3MF Viewer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit 3MF Viewer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Open…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu

        let viewItem = NSMenuItem(); main.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Reset View", action: #selector(ViewerWindowController.resetView(_:)), keyEquivalent: "0")
        viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        viewMenu.items.last?.keyEquivalentModifierMask = [.command, .control]
        viewItem.submenu = viewMenu

        let winItem = NSMenuItem(); main.addItem(winItem)
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winItem.submenu = winMenu
        NSApp.windowsMenu = winMenu
        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
