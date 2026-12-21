import SwiftUI
import FlickrKit

struct TVAuthView: View {
    @EnvironmentObject private var session: FlickrSession
    @State private var authURL: URL?
    @State private var verifier = ""
    @State private var message: String?
    @State private var showRawURL = false

    var body: some View {
        Form {
            Section("Flickr account") {
                if session.isSignedIn {
                    Text("Signed in as \(session.username ?? "Flickr user")")
                    if let permission = session.oauthPermission {
                        Text(permission == .read
                              ? "Access: read-only (cannot edit albums)"
                              : "Access: \(permission.rawValue)")
                            .foregroundStyle(permission == .read ? .orange : .secondary)
                    }
                    Button("Sign Out") {
                        Task { await session.signOut() }
                    }
                    if session.oauthPermission == .read {
                        Button("Re-authorize with write access") {
                            Task {
                                await session.signOut()
                                await start()
                            }
                        }
                    }
                } else if !session.credentials.isConfigured {
                    Text("Configure API key & secret in Config/Secrets.xcconfig, then rebuild.")
                } else {
                    Text("Scan the QR code with your phone, authorize Flickr with write access, then enter the short code Flickr shows you.")
                        .foregroundStyle(.secondary)

                    Button(authURL == nil ? "Start Sign-In" : "Refresh QR Code") {
                        Task { await start() }
                    }

                    if let authURL {
                        HStack {
                            Spacer()
                            QRCodeView(string: authURL.absoluteString, dimension: 420)
                            Spacer()
                        }
                        .listRowBackground(Color.clear)

                        Text("1. Scan with Camera / Photos\n2. Sign in to Flickr and Allow\n3. Type the verifier / PIN below (not the URL)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Button(showRawURL ? "Hide URL" : "Show URL instead") {
                            showRawURL.toggle()
                        }
                        if showRawURL {
                            Text(authURL.absoluteString)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        TextField("Verifier / PIN from Flickr", text: $verifier)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .onChange(of: verifier) { _, newValue in
                                let digits = newValue.filter(\.isNumber)
                                if digits != newValue {
                                    verifier = digits
                                }
                            }
                        Button("Complete Sign-In") {
                            Task { await complete() }
                        }
                        .disabled(verifier.filter(\.isNumber).isEmpty)
                    }
                }
                if let message {
                    Text(message).foregroundStyle(.secondary)
                }
            }
        }
        .padding()
    }

    private func start() async {
        do {
            verifier = ""
            showRawURL = false
            authURL = try await session.beginOAuth(callback: "oob", permissions: .write)
            message = "Scan the QR code on your phone (approve write access)."
            FlickrLog.info("tvOS OAuth QR ready (write)")
        } catch {
            message = error.localizedDescription
            FlickrLog.error("tvOS OAuth start failed: \(error.localizedDescription)")
        }
    }

    private func complete() async {
        do {
            try await session.completeOAuth(verifier: verifier.trimmingCharacters(in: .whitespacesAndNewlines))
            await session.refreshAlbums()
            message = "Signed in"
            verifier = ""
            authURL = nil
        } catch {
            message = error.localizedDescription
        }
    }
}
