import AppKit

// Disposable windows for manual, cross-process Accessibility verification.
@MainActor
final class FixtureDelegate: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Window Fixture", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu
        for index in 0..<2 {
            let window = NSWindow(contentRect: NSRect(x: 140 + index * 400, y: 300, width: 380, height: 230),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = index == 0 ? "Fixture A" : "Fixture B"
            window.isReleasedWhenClosed = false
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.spacing = 16
            stack.translatesAutoresizingMaskIntoConstraints = false
            let label = NSTextField(labelWithString: window.title)
            label.font = .systemFont(ofSize: 26, weight: .bold)
            stack.addArrangedSubview(label)
            stack.addArrangedSubview(NSTextField(labelWithString: "Disposable window for KeyChord testing"))
            let text = NSTextField(string: "Type here to verify keyboard focus")
            stack.addArrangedSubview(text)
            let rename = NSButton(title: "Rename Window", target: self, action: #selector(renameWindow(_:)))
            stack.addArrangedSubview(rename)
            window.contentView!.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: window.contentView!.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: window.contentView!.centerYAnchor)
            ])
            window.makeKeyAndOrderFront(nil)
            windows.append(window)
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(testCommand(_:)), name: NSNotification.Name("KeyChordFixtureCommand"), object: nil
        )
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func testCommand(_ notification: Notification) {
        switch notification.object as? String {
        case "renameA": windows[0].title = "Renamed Fixture A"
        case "duplicates": windows.forEach { $0.title = "Duplicate Fixture" }
        case "closeA": windows[0].close()
        case "hide": NSApp.hide(nil)
        case "reset":
            for (index, window) in windows.enumerated() {
                window.title = index == 0 ? "Fixture A" : "Fixture B"
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
            }
        default: break
        }
    }
    @objc func renameWindow(_ sender: NSButton) {
        sender.window?.title = "Renamed " + (sender.window?.title ?? "Window")
    }
}
let application = NSApplication.shared
application.setActivationPolicy(.regular)
let delegate = FixtureDelegate()
application.delegate = delegate
application.run()
