import SwiftUI
import FlickrKit

struct ContentView: View {
    @StateObject private var engine = UploadTidyEngine()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("FLICKR Upload Tidy")
                .font(.system(size: 28, weight: .bold, design: .serif))
            Text("For every photo in “\(UploadTidyEngine.targetAlbumTitle)”, if it also belongs to another album, remove it from “\(UploadTidyEngine.targetAlbumTitle)”.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GroupBox("Account") {
                VStack(alignment: .leading, spacing: 8) {
                    if engine.isSignedIn {
                        Text("Signed in as \(engine.username ?? "Flickr user")")
                        Button("Sign Out") {
                            Task { await engine.signOut() }
                        }
                    } else {
                        Text(
                            engine.credentialsConfigured
                                ? "Sign in with write access to edit album membership."
                                : "Add Flickr API key & secret in Config/Secrets.xcconfig."
                        )
                        Button("Sign In with Flickr") {
                            Task { await engine.signIn() }
                        }
                        .disabled(!engine.credentialsConfigured)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Run") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(engine.statusLine)
                    if engine.total > 0 {
                        ProgressView(
                            value: Double(engine.processed),
                            total: Double(max(engine.total, 1))
                        )
                        Text("Checked \(engine.processed)/\(engine.total) · removed \(engine.removed) · kept \(engine.kept)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Toggle(
                        "No rate limit for first \(UploadTidyEngine.freeCallBurstLimit) API calls",
                        isOn: $engine.skipRateLimitForBurst
                    )
                    .disabled(engine.isRunning)

                    HStack {
                        Button(engine.isRunning ? "Running…" : "Tidy “\(UploadTidyEngine.targetAlbumTitle)”") {
                            engine.startTidy()
                        }
                        .disabled(!engine.isSignedIn || engine.isRunning)
                        .keyboardShortcut(.defaultAction)

                        if engine.isRunning {
                            Button("Stop", role: .cancel) {
                                engine.stop()
                            }
                        }
                    }
                    Text(engine.rateLimitCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if engine.isRunning || engine.apiCallsUsed > 0 {
                        Text("API calls this run: \(engine.apiCallsUsed)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Log") {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(engine.logLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(minHeight: 220, maxHeight: .infinity)
            }

            Text("Version \(FlickrKitVersion.current)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(24)
        .frame(minWidth: 640, minHeight: 560)
    }
}
