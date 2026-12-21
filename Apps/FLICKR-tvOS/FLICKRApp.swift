import SwiftUI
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
                    TVRootView()
                        .environmentObject(session)
                        .environmentObject(session.settingsStore)
                } else {
                    VStack(spacing: 16) {
                        Text("FLICKR failed to start")
                            .font(.title2.bold())
                        Text(sessionHolder.errorMessage ?? "Unknown error")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(40)
                }
            }
        }
    }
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
            FlickrLog.configure(supportDirectory: dir)
            FlickrLog.error("Session init failed: \(error.localizedDescription)")
        }
    }
}
