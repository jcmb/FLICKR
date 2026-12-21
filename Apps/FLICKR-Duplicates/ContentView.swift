import SwiftUI
import FlickrKit

struct ContentView: View {
    @StateObject private var engine = DuplicatesEngine()
    @State private var confirmHardDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("FLICKR Duplicates")
                .font(.system(size: 28, weight: .bold, design: .serif))
            Text(
                "Finds same-shot duplicates (matching date taken + title, confirmed by image fingerprint). Keep the newest upload by default; remove the rest."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            GroupBox("Account") {
                VStack(alignment: .leading, spacing: 8) {
                    if engine.isSignedIn {
                        Text("Signed in as \(engine.username ?? "Flickr user")")
                        if let perm = engine.tokenPermission {
                            Text("Token permission: \(perm.rawValue)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Sign Out") {
                            Task { await engine.signOut() }
                        }
                    } else {
                        Text(
                            engine.credentialsConfigured
                                ? "Sign in with write access (or delete for hard remove)."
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

            GroupBox("Scan") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(engine.statusLine)
                    if engine.scannedCount > 0 || engine.isRunning {
                        Text(
                            "Photostream \(engine.scannedCount) · candidates \(engine.candidatePhotoCount) · fingerprints \(engine.fingerprinted)/\(max(engine.fingerprintTotal, 0))"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    if engine.fingerprintTotal > 0, engine.phase == .fingerprinting {
                        ProgressView(
                            value: Double(engine.fingerprinted),
                            total: Double(max(engine.fingerprintTotal, 1))
                        )
                    }
                    Toggle(
                        "No rate limit for first \(DuplicatesEngine.freeCallBurstLimit) API calls",
                        isOn: $engine.skipRateLimitForBurst
                    )
                    .disabled(engine.isRunning)

                    HStack {
                        Button(engine.isRunning && isScanPhase ? "Scanning…" : "Scan Photostream") {
                            engine.startScan()
                        }
                        .disabled(!engine.isSignedIn || engine.isRunning)
                        .keyboardShortcut("r", modifiers: [.command])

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

            GroupBox("Remove") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Mode", selection: $engine.removalMode) {
                        ForEach(DuplicatesEngine.RemovalMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .disabled(engine.isRunning)

                    if engine.removalMode == .hard {
                        Text("Hard delete requires Flickr delete permission and cannot be undone.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack {
                        Button(removeButtonTitle) {
                            if engine.removalMode == .hard {
                                confirmHardDelete = true
                            } else {
                                engine.startRemove()
                            }
                        }
                        .disabled(!engine.isSignedIn || engine.isRunning || engine.markedRemovalCount == 0)
                        .keyboardShortcut(.defaultAction)

                        Text("\(engine.markedRemovalCount) marked")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if engine.removeTotal > 0, engine.phase == .removing {
                        ProgressView(
                            value: Double(engine.removed),
                            total: Double(max(engine.removeTotal, 1))
                        )
                        Text("Removed \(engine.removed)/\(engine.removeTotal)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Duplicates (\(engine.groups.count) groups)") {
                if engine.groups.isEmpty {
                    Text("No confirmed duplicates yet.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(engine.groups) { group in
                                duplicateGroupView(group)
                            }
                        }
                    }
                    .frame(minHeight: 180, maxHeight: 280)
                }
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
                .frame(minHeight: 120, maxHeight: .infinity)
            }

            Text("Version \(FlickrKitVersion.current)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(24)
        .frame(minWidth: 720, minHeight: 700)
        .confirmationDialog(
            "Permanently delete \(engine.markedRemovalCount) photo(s)?",
            isPresented: $confirmHardDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Permanently", role: .destructive) {
                engine.startRemove()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This calls flickr.photos.delete and cannot be undone from the app.")
        }
    }

    private var isScanPhase: Bool {
        switch engine.phase {
        case .scanning, .fingerprinting: return true
        default: return false
        }
    }

    private var removeButtonTitle: String {
        if engine.isRunning, engine.phase == .removing {
            return "Removing…"
        }
        switch engine.removalMode {
        case .soft: return "Soft-Remove Marked"
        case .hard: return "Hard-Delete Marked"
        }
    }

    @ViewBuilder
    private func duplicateGroupView(_ group: DuplicatesEngine.ReviewGroup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Group · keep \(group.keepCount) · remove \(group.removeCount)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(group.photos) { item in
                HStack(alignment: .top, spacing: 10) {
                    AsyncImage(url: ImageSizePicker.fingerprintURL(for: item.photo)) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFill()
                        default:
                            Color.gray.opacity(0.2)
                        }
                    }
                    .frame(width: 72, height: 54)
                    .clipped()
                    .cornerRadius(4)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.photo.displayTitle ?? "(untitled)")
                            .lineLimit(1)
                        Text(metaLine(for: item.photo))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(item.markedForRemoval ? "Remove" : "Keep")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(item.markedForRemoval ? .red : .green)
                    }
                    Spacer()
                    Button(item.markedForRemoval ? "Keep" : "Remove") {
                        engine.toggleRemoval(groupID: group.id, photoID: item.id)
                    }
                    .disabled(engine.isRunning)
                }
            }
            Divider()
        }
    }

    private func metaLine(for photo: FlickrPhoto) -> String {
        var parts: [String] = ["id \(photo.id)"]
        if let taken = photo.dateTaken {
            parts.append("taken \(Self.dateFormatter.string(from: taken))")
        }
        if let upload = photo.dateUpload {
            parts.append("upload \(Self.dateFormatter.string(from: upload))")
        }
        return parts.joined(separator: " · ")
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
}
