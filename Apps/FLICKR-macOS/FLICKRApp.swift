import SwiftUI
import AppKit
import FlickrKit

@main
struct FLICKRApp: App {
    @StateObject private var sessionHolder: SessionHolder

    init() {
        _sessionHolder = StateObject(wrappedValue: SessionHolder())
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let session = sessionHolder.session {
                    ContentView()
                        .environmentObject(session)
                        .environmentObject(session.settingsStore)
                } else {
                    VStack(spacing: 12) {
                        Text("FLICKR failed to start")
                            .font(.title2.bold())
                        Text(sessionHolder.errorMessage ?? "Unknown error")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(28)
                    .frame(minWidth: 560, minHeight: 640)
                }
            }
            .background(WindowChrome(hideTitleBar: true))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 640, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // SwiftUI `Settings` scenes are fixed-size on macOS; use a real Window instead.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    openSettingsWindow()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }

        Window("Settings", id: "settings") {
            Group {
                if let session = sessionHolder.session {
                    SettingsView()
                        .environmentObject(session)
                        .environmentObject(session.settingsStore)
                } else {
                    Text(sessionHolder.errorMessage ?? "Unavailable")
                        .padding()
                }
            }
            .frame(minWidth: 780, idealWidth: 860, maxWidth: .infinity,
                   minHeight: 860, idealHeight: 960, maxHeight: .infinity)
            .background(ResizableWindowChrome())
        }
        .defaultSize(width: 860, height: 960)
        .windowResizability(.contentMinSize)
        .commandsRemoved()
    }
}

@MainActor
func openSettingsWindow() {
    NSApp.activate(ignoringOtherApps: true)
    // Prefer the dedicated Settings window; fall back to opening via SwiftUI if needed.
    if let existing = NSApp.windows.first(where: { $0.title == "Settings" }) {
        existing.makeKeyAndOrderFront(nil)
        return
    }
    NotificationCenter.default.post(name: .flickrOpenSettingsWindow, object: nil)
}

extension Notification.Name {
    static let flickrOpenSettingsWindow = Notification.Name("flickrOpenSettingsWindow")
}

/// Ensures the hosting NSWindow is resizable (SwiftUI Settings / some Window configs omit this).
struct ResizableWindowChrome: NSViewRepresentable {
    final class Helper: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            apply()
        }

        private func apply() {
            guard let window else { return }
            // Defer style changes so we never mutate hierarchy during an active layout pass.
            DispatchQueue.main.async {
                window.styleMask.insert([.resizable, .titled, .closable, .miniaturizable])
                window.minSize = NSSize(width: 780, height: 860)
                if window.frame.width < 780 || window.frame.height < 860 {
                    var frame = window.frame
                    frame.size.width = max(frame.size.width, 860)
                    frame.size.height = max(frame.size.height, 960)
                    window.setFrame(frame, display: true)
                }
            }
        }
    }

    func makeNSView(context: Context) -> NSView { Helper() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor
final class SessionHolder: ObservableObject {
    @Published var session: FlickrSession?
    @Published var errorMessage: String?

    init() {
        let dir = FlickrSession.defaultSupportDirectory()
        do {
            session = try FlickrSession(supportDirectory: dir)
        } catch {
            errorMessage = error.localizedDescription
            // Best-effort log even if session init failed mid-way.
            FlickrLog.configure(supportDirectory: dir)
            FlickrLog.error("Session init failed: \(error.localizedDescription)")
        }
    }
}
