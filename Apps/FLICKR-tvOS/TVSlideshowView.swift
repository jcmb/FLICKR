import SwiftUI
import UIKit
import FlickrKit

struct TVSlideshowView: View {
    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var engine: SlideshowEngine?

    var body: some View {
        Group {
            if let engine {
                TVSlideshowCanvas(engine: engine) {
                    engine.stop()
                    dismiss()
                }
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
                    ProgressView()
                }
            }
        }
        .task {
            UIApplication.shared.isIdleTimerDisabled = true
            let created = session.makeSlideshow()
            engine = created
            await created.start()
        }
        .onDisappear {
            engine?.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

private struct TVSlideshowCanvas: View {
    @ObservedObject var engine: SlideshowEngine
    @EnvironmentObject private var settingsStore: SettingsStore
    var onClose: () -> Void

    @EnvironmentObject private var session: FlickrSession
    @State private var showMetadata = false
    @State private var showAlbumManager = false
    @State private var lastNavigationAt = Date.distantPast
    @StateObject private var debugLog = InteractionDebugLog()
    @StateObject private var gameControllers = TVGameControllerMonitor()

    private var alwaysShowInfo: Bool { settingsStore.settings.alwaysShowPhotoInfo }
    private var infoVisible: Bool { alwaysShowInfo || showMetadata }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()

            if let image = engine.currentImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(engine.currentPhoto?.id)
            } else {
                VStack(spacing: 16) {
                    ProgressView()
                    Text(engine.statusMessage ?? "Loading…")
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if infoVisible, !showAlbumManager, let photo = engine.currentPhoto {
                TVPhotoMetadataOverlay(photo: photo)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            // Album review shows basic info at the top of its panel — hide the bottom banner.
            if let banner = engine.basicInfoBanner, !showAlbumManager {
                BasicInfoBannerView(banner: banner)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            
            if let hint = engine.actionHint {
                Text(hint)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color.black.opacity(0.75))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, (!showAlbumManager && engine.basicInfoBanner != nil) ? 110 : 48)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if gameControllers.hasGameController, !showAlbumManager {
                Text("Y · albums & privacy")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.45))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(28)
                    .allowsHitTesting(false)
            }

            if settingsStore.settings.showInteractionDebug {
                InteractionDebugOverlay(
                    log: debugLog,
                    engine: engine,
                    infoVisible: infoVisible,
                    alwaysShowInfo: alwaysShowInfo
                )
                .allowsHitTesting(false)
            }

            // Stays mounted so game-controller Y still works under the album cover.
            // Cover takes Siri Remote focus for List / Privacy picker selection.
            TVRemotePad(
                onSelect: {
                    guard !showAlbumManager else { return }
                    debugLog.log("action: toggle info")
                    toggleMetadata()
                },
                onLeft: {
                    guard !showAlbumManager else { return }
                    debugLog.log("action: previous image")
                    goPrevious()
                },
                onRight: {
                    guard !showAlbumManager else { return }
                    debugLog.log("action: next image")
                    goNext()
                },
                onUp: {
                    guard !showAlbumManager else { return }
                    debugLog.log("action: more often")
                    Task { await engine.bumpFrequencyUp() }
                },
                onDown: {
                    guard !showAlbumManager else { return }
                    debugLog.log("action: less often / hide")
                    Task { await engine.bumpFrequencyDown() }
                },
                onEdit: gameControllers.hasGameController ? {
                    debugLog.log("action: album manager (game controller)")
                    toggleAlbumManager()
                } : nil,
                onDebug: { debugLog.log($0) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(showAlbumManager ? 0 : 1)
            .allowsHitTesting(!showAlbumManager)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Do not make this SwiftUI view focusable — that steals Select from TVRemotePad.
        .fullScreenCover(isPresented: $showAlbumManager) {
            TVAlbumManagerView(
                engine: engine,
                onClose: {
                    closeAlbumManager()
                },
                onDone: {
                    finishAlbumManagerAndAdvance()
                }
            )
            .environmentObject(session)
            .environmentObject(settingsStore)
        }
        .onChange(of: showAlbumManager) { _, isOpen in
            if isOpen {
                engine.setInspecting(true)
            } else if !infoVisible {
                engine.setInspecting(false)
            }
        }
        .onChange(of: gameControllers.hasGameController) { _, hasController in
            Task { @MainActor in
                if !hasController {
                    closeAlbumManager()
                }
            }
        }
        .onExitCommand {
            debugLog.log("exit/menu")
            if showAlbumManager {
                closeAlbumManager()
            } else if infoVisible && !alwaysShowInfo {
                closeMetadata()
            } else {
                onClose()
            }
        }
        .onAppear {
            if alwaysShowInfo {
                openMetadata()
            }
        }
        .onChange(of: settingsStore.settings.alwaysShowPhotoInfo) { _, enabled in
            Task { @MainActor in
                if enabled {
                    openMetadata()
                } else {
                    closeMetadata()
                }
            }
        }
        .onChange(of: engine.currentPhoto?.id) { _, newID in
            // Defer — mutating @Published / @State during the view update is illegal.
            Task { @MainActor in
                debugLog.log("photo → \(newID ?? "nil")")
                // Y toggles the editor; if open, leave it up across slides (focus resets in the panel).
                if alwaysShowInfo {
                    openMetadata()
                } else if !showAlbumManager {
                    closeMetadata()
                }
            }
        }
    }

    private func goPrevious() {
        let now = Date()
        guard now.timeIntervalSince(lastNavigationAt) > 0.3 else {
            debugLog.log("previous ignored (debounce)")
            return
        }
        lastNavigationAt = now
        closeAlbumManager()
        if !alwaysShowInfo { closeMetadata() }
        Task { await engine.retreatFromRemote() }
    }

    private func goNext() {
        let now = Date()
        guard now.timeIntervalSince(lastNavigationAt) > 0.3 else {
            debugLog.log("next ignored (debounce)")
            return
        }
        lastNavigationAt = now
        closeAlbumManager()
        if !alwaysShowInfo { closeMetadata() }
        Task { await engine.advanceFromRemote() }
    }

    private func toggleMetadata() {
        if alwaysShowInfo {
            debugLog.log("toggle ignored (always show info)")
            return
        }
        guard engine.currentImage != nil else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            showMetadata.toggle()
        }
        if showMetadata {
            engine.setInspecting(true)
            Task { await engine.refreshDetailsForCurrentPhoto() }
        } else {
            engine.setInspecting(false)
        }
    }

    private func openMetadata() {
        guard engine.currentPhoto != nil else { return }
        showMetadata = true
        engine.setInspecting(true)
        Task { await engine.refreshDetailsForCurrentPhoto() }
    }

    private func closeMetadata() {
        showMetadata = false
        engine.setInspecting(false)
    }

    private func toggleAlbumManager() {
        if showAlbumManager {
            closeAlbumManager()
        } else {
            openAlbumManager()
        }
    }

    private func openAlbumManager() {
        guard gameControllers.hasGameController else {
            debugLog.log("album manager ignored (no game controller)")
            return
        }
        guard engine.currentPhoto != nil else {
            debugLog.log("album manager ignored (no photo)")
            return
        }
        showAlbumManager = true
        // Album review has its own info bar — hide the photo-detail overlay.
        if !alwaysShowInfo { closeMetadata() }
        // Same inspecting hold as photo info (blocks auto-advance until dwell + 300s).
        engine.setInspecting(true)
        // Soft refresh only — forced getAllContexts made every Y open wait on Flickr.
        Task {
            await engine.refreshAlbumMembershipsForCurrentPhoto(force: false)
            await engine.prefetchAlbumMembershipsAhead(count: 3)
        }
    }

    private func closeAlbumManager() {
        guard showAlbumManager else { return }
        showAlbumManager = false
        engine.endAlbumReviewBasicInfo()
        if !infoVisible {
            engine.setInspecting(false)
        }
    }

    private func finishAlbumManagerAndAdvance() {
        // Keep the album UI up; advance to the next photo (focus resets there).
        if !alwaysShowInfo { closeMetadata() }
        engine.setInspecting(true)
        Task { await engine.advanceFromRemote() }
    }
}

@MainActor
final class InteractionDebugLog: ObservableObject {
    @Published private(set) var lines: [String] = []

    func log(_ message: String) {
        let stamp = Self.formatter.string(from: Date())
        let line = "\(stamp)  \(message)"
        FlickrLog.info("RemoteDebug \(message)")
        // Always hop async so callers inside onChange / view updates don't publish inline.
        Task { @MainActor in
            lines.append(line)
            if lines.count > 12 {
                lines.removeFirst(lines.count - 12)
            }
        }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}

private struct InteractionDebugOverlay: View {
    @ObservedObject var log: InteractionDebugLog
    @ObservedObject var engine: SlideshowEngine
    var infoVisible: Bool
    var alwaysShowInfo: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(verbatim: "DEBUG")
                .font(.caption.bold())
            Text(verbatim: "photo \(engine.currentPhoto?.id ?? "—")")
            Text(verbatim: "info \(infoVisible ? "open" : "closed")\(alwaysShowInfo ? " (always)" : "")")
            Text(verbatim: "freq \(engine.currentPhoto?.resolvedPlaybackFrequency.title ?? "—")")
            Text(verbatim: "inspecting \(engine.isInspecting)  hold \(Int(engine.informationHoldSecondsRemaining))s")
            Text(verbatim: "blocked \(engine.isImageChangeBlockedByInspection)")
            Text(verbatim: "canAdvance \(engine.canAdvance)  dwell \(Int(engine.secondsRemaining))s")
            Divider().background(Color.white.opacity(0.4))
            ForEach(Array(log.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 14, design: .monospaced))
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(Color.black.opacity(0.78))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

private struct BasicInfoBannerView: View {
    let banner: SlideshowEngine.BasicInfoBanner

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                if let title = banner.title {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                if let privacyLabel = banner.privacyLabel {
                    Text(privacyLabel)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                if let dateTakenText = banner.dateTakenText {
                    Text(dateTakenText)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
            }
            if let description = banner.description {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }
            if !banner.albumNames.isEmpty {
                Text(banner.albumNames.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }
            if let placeName = banner.placeName {
                Text(placeName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.72))
    }
}

private struct TVPhotoMetadataOverlay: View {
    let photo: FlickrPhoto

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Photo info")
                .font(.title2.bold())
                .foregroundStyle(.white)
            ForEach(photo.metadataRows(), id: \.label) { row in
                HStack(alignment: .top) {
                    Text(row.label)
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 160, alignment: .leading)
                    Text(row.value)
                        .foregroundStyle(.white)
                }
                .font(.body)
            }
            Text("Center click toggles · ← → change photo · ↑ more often · ↓ less often · ↓↓ hide · Menu exits")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.45))
                .padding(.top, 6)
        }
        .padding(28)
        .frame(maxWidth: 700, alignment: .leading)
        .background(.black.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}
