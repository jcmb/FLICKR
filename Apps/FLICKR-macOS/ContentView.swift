import SwiftUI
import AppKit
import FlickrKit

struct ContentView: View {
    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.openWindow) private var openWindow
    @State private var showSlideshow = false

    var body: some View {
        Group {
            if showSlideshow {
                SlideshowView(isPresented: $showSlideshow)
                    .environmentObject(session)
                    .environmentObject(settingsStore)
            } else {
                home
            }
        }
        .background(WindowFrontmost(enabled: settingsStore.settings.keepFrontmost))
        .onChange(of: settingsStore.settings.keepFrontmost) { _, enabled in
            WindowFrontmostController.applyToMainWindows(enabled: enabled)
        }
        .onAppear {
            WindowFrontmostController.applyToMainWindows(enabled: settingsStore.settings.keepFrontmost)
            if session.isSignedIn {
                showSlideshow = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flickrOpenSettingsWindow)) { _ in
            openSettings()
        }
    }

    private var home: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text("FLICKR")
                    .font(.system(size: 42, weight: .bold, design: .serif))
                Text("Screensaver-style slideshow from your Flickr photostream or album.")
                    .foregroundStyle(.secondary)

                GroupBox("Account") {
                    VStack(alignment: .leading, spacing: 8) {
                        if session.isSignedIn {
                            Text("Signed in as \(session.username ?? "Flickr user")")
                            if let permission = session.oauthPermission {
                                Text(permission == .read
                                      ? "Access: read-only (cannot edit albums/privacy/tags)"
                                      : "Access: \(permission.rawValue)")
                                    .font(.caption)
                                    .foregroundStyle(permission == .read ? .orange : .secondary)
                            }
                            Button("Sign Out") {
                                Task { await session.signOut() }
                            }
                            if session.oauthPermission == .read {
                                Button("Re-authorize with write access") {
                                    Task {
                                        await session.signOut()
                                        await signIn()
                                    }
                                }
                            }
                        } else {
                            Text(session.credentials.isConfigured
                                  ? "Sign in with write access to load private photos and edit privacy/albums."
                                  : "Add Flickr API key & secret in Config/Secrets.xcconfig.")
                            Button("Sign In with Flickr") {
                                Task { await signIn() }
                            }
                            .disabled(!session.credentials.isConfigured)
                        }
                        if let status = session.authStatus {
                            Text(status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("Quick settings") {
                    ScrollView {
                        SettingsForm(compact: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack {
                    Button("Start Slideshow") {
                        showSlideshow = true
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!session.isSignedIn && !settingsStore.settings.testMode)

                    Button("Open Settings…") {
                        openSettings()
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }

                Text("Log: \(session.logFilePath)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                Text("Version \(FlickrKitVersion.current)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(28)
            .frame(minWidth: 640, minHeight: 780)
        }
    }

    private func openSettings() {
        WindowFrontmostController.applyToMainWindows(enabled: false)
        openWindow(id: "settings")
        DispatchQueue.main.async {
            if let window = NSApp.windows.first(where: { $0.title == "Settings" }) {
                window.styleMask.insert([.resizable, .titled, .closable, .miniaturizable])
                window.minSize = NSSize(width: 780, height: 860)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func signIn() async {
        do {
            let url = try await session.beginOAuth(
                callback: "flickr-slideshow://oauth/callback",
                permissions: .write
            )
            let callback = try await MacOAuthPresenter.shared.authenticate(url: url)
            try await session.completeOAuth(callbackURL: callback)
            await session.refreshAlbums()
        } catch {
            session.authStatus = error.localizedDescription
        }
    }
}
