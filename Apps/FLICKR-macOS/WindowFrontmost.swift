import SwiftUI
import AppKit

/// Applies floating window level so the app can stay above other apps.
struct WindowFrontmost: NSViewRepresentable {
    var enabled: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { apply(to: view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(to: nsView.window) }
    }

    private func apply(to window: NSWindow?) {
        guard let window else { return }
        window.level = enabled ? .floating : .normal
        if enabled {
            window.collectionBehavior.insert(.fullScreenAuxiliary)
            window.orderFrontRegardless()
        } else {
            window.collectionBehavior.remove(.fullScreenAuxiliary)
        }
    }
}

enum WindowFrontmostController {
    static func isSettingsWindow(_ window: NSWindow) -> Bool {
        if window.title.localizedCaseInsensitiveContains("settings") { return true }
        if window.styleMask.contains(.docModalWindow) { return true }
        // SwiftUI Settings scene often uses an NSPanel.
        if window is NSPanel, window.title.isEmpty == false {
            return window.title.localizedCaseInsensitiveContains("setting")
        }
        return false
    }

    static func applyToMainWindows(enabled: Bool) {
        for window in NSApp.windows where window.isVisible {
            if isSettingsWindow(window) {
                window.level = .normal
                continue
            }
            window.level = enabled ? .floating : .normal
            if enabled {
                window.orderFrontRegardless()
            }
        }
        if enabled {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
