import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows {
                window.makeKeyAndOrderFront(self)
                return true
            }
        }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard event.clickCount == 2, let window = event.window, let contentView = window.contentView else {
                return event
            }

            // Only the real title-bar area (outside the content view) should zoom.
            // This avoids swallowing double-clicks on buttons or rows near the top.
            let pointInContent = contentView.convert(event.locationInWindow, from: nil)
            if !contentView.bounds.contains(pointInContent) {
                window.performZoom(nil)
                return nil
            }

            return event
        }
    }
}

@main
struct DroidSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    public static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.0"
    }

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        // In bundled apps, macOS loads CFBundleIconFile from Info.plist natively.
        // For unbundled development runs, set applicationIconImage as fallback.
        if Bundle.main.infoDictionary?["CFBundleIconFile"] == nil {
            if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") ??
                         Bundle.module.url(forResource: "AppIcon", withExtension: "icns"),
               let icon = NSImage(contentsOf: url) {
                NSApplication.shared.applicationIconImage = icon
            }
        }
    }

    var body: some Scene {
        Window("DroidSync", id: "main") {
            MainView()
        }
        .windowStyle(TitleBarWindowStyle())
        .windowToolbarStyle(UnifiedWindowToolbarStyle())
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .appInfo) {
                Button("About DroidSync") {
                    Self.showAboutPanel()
                }
            }
        }
    }

    public static func showAboutPanel() {
        let appDockIcon: NSImage? = {
            if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") ??
                         Bundle.module.url(forResource: "AppIcon", withExtension: "icns"),
               let img = NSImage(contentsOf: url) {
                return img
            }
            return NSImage(named: NSImage.applicationIconName) ?? NSApp.applicationIconImage
        }()

        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: "DroidSync",
            .version: Self.appVersion,
            .credits: NSAttributedString(
                string: "Developed by Kyaw Moe Oo\n\nHigh-performance native Android sync tool for macOS",
                attributes: [.foregroundColor: NSColor.secondaryLabelColor]
            )
        ]
        if let icon = appDockIcon {
            options[.applicationIcon] = icon
        }

        NSApplication.shared.orderFrontStandardAboutPanel(options: options)
    }
}
