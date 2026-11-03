import SwiftUI
import AppKit

// Separate NATIVE macOS target. This shell intentionally does NOT import HomeKit.
// Replace ShellPanel with a native RealityView and a signed IPC bridge later.
@main
struct MenuBarApp: App {
    @NSApplicationDelegateAdaptor(MenuDelegate.self) private var delegate
    var body: some Scene { Settings { EmptyView() } }
}
@MainActor
final class MenuDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "house.fill", accessibilityDescription: "HomeScene")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 420, height: 360)
        popover.contentViewController = NSHostingController(rootView: ShellPanel())
    }
    @objc private func toggle() {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }
}
struct ShellPanel: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("HomeScene 菜单栏框架").font(.title2)
            Text("真实 HomeKit 控制请先运行 Mac Catalyst 版。此面板尚未连接控制服务。")
            Button("退出") { NSApp.terminate(nil) }
        }.padding(24).frame(width: 420, height: 360)
    }
}
