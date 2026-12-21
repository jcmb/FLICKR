import SwiftUI
import FlickrKit

struct TVSettingsView: View {
    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var cacheUsageText = "Measuring…"

    private var dwellChoices: [TimeInterval] {
        if settingsStore.settings.testMode {
            return [1, 2, 5, 10, 15, 30, 60]
        }
        return [15, 20, 30, 45, 60, 90, 120]
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Source") {
                    NavigationLink {
                        sourcePicker
                    } label: {
                        settingRow("Library", value: settingsStore.settings.libraryDisplayName)
                    }

                    Button("Refresh Albums") {
                        Task { await session.refreshAlbums() }
                    }
                    .disabled(settingsStore.settings.testMode || !session.isSignedIn)

                    if settingsStore.settings.effectiveNotInAlbumOnly {
                        Text("Photostream photos with no album membership. Connect a game controller and press Y during slideshow to add or remove albums.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let status = session.authStatus {
                        Text(status).foregroundStyle(.secondary)
                    }
                }

                Section("Privacy (default 4)") {
                    NavigationLink {
                        privacyPicker
                    } label: {
                        settingRow(
                            "Photo level",
                            value: "\(settingsStore.settings.privacyLevel.rawValue). \(settingsStore.settings.privacyLevel.title)"
                        )
                    }
                    Toggle("Exact privacy match only", isOn: exactPrivacyBinding)
                    Text(
                        settingsStore.settings.exactPrivacyMatch
                            ? "Shows only photos at the selected privacy level."
                            : "Default is a ceiling (level 4 includes friends & family and less restricted)."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Toggle(
                        "Remove from existing album on assignment",
                        isOn: removeFromExistingAlbumBinding
                    )
                    Text("When adding to another album, also leave the Library album.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Playback") {
                    NavigationLink {
                        orderPicker
                    } label: {
                        settingRow("Order", value: settingsStore.settings.order.title)
                    }

                    NavigationLink {
                        dwellPicker
                    } label: {
                        settingRow("Dwell", value: "\(Int(settingsStore.settings.dwellSeconds))s")
                    }

                    Toggle("Test mode (cache only)", isOn: testModeBinding)
                    Toggle("Always show photo info", isOn: alwaysShowInfoBinding)
                    Toggle("Show basic information", isOn: basicInfoBinding)
                    Toggle("Interaction debug overlay", isOn: debugBinding)
                }

                Section("Cache") {
                    Text(cacheUsageText)
                        .foregroundStyle(.secondary)
                    Text("Budget: \(ByteFormat.string(bytes: settingsStore.settings.cacheBudgetBytes))")
                        .foregroundStyle(.secondary)
                    NavigationLink {
                        freeSpacePercentPicker
                    } label: {
                        settingRow(
                            "Free disk to use",
                            value: "\(settingsStore.settings.cacheFreeSpacePercent)%"
                        )
                    }
                    Button("Apply \(settingsStore.settings.cacheFreeSpacePercent)% of free disk now") {
                        Task {
                            await session.useRecommendedCacheBudget()
                            await refreshCacheUsage()
                        }
                    }
                    NavigationLink {
                        retentionPicker
                    } label: {
                        settingRow(
                            "Min. cache age",
                            value: "\(settingsStore.settings.cacheMinimumAgeDays) day(s)"
                        )
                    }
                    Button("Refresh cache size") {
                        Task { await refreshCacheUsage() }
                    }
                    Button("Clear Cache") {
                        Task {
                            await session.clearImageCache()
                            await refreshCacheUsage()
                        }
                    }
                }

                Section("About") {
                    Text("Transitions: hard cut in v1")
                    Text("Version \(FlickrKitVersion.current)")
                }
            }
            .navigationTitle("Settings")
            .task {
                await refreshCacheUsage()
            }
        }
    }

    private func refreshCacheUsage() async {
        let usage = await session.cacheUsage()
        cacheUsageText = usage.summary
    }

    private var sourcePicker: some View {
        List {
            choiceButton(
                title: "Photostream",
                selected: settingsStore.settings.source == .photostream
                    && !settingsStore.settings.notInAlbumOnly
            ) {
                selectPhotostream(notInAlbumOnly: false)
            }
            choiceButton(
                title: "Not in an album",
                selected: settingsStore.settings.effectiveNotInAlbumOnly
            ) {
                selectPhotostream(notInAlbumOnly: true)
            }
            ForEach(session.albums) { album in
                let source = PhotoSource.album(id: album.id, title: album.title)
                choiceButton(
                    title: album.title,
                    selected: {
                        if case .album(let id, _) = settingsStore.settings.source {
                            return id == album.id
                        }
                        return false
                    }()
                ) {
                    selectAlbum(source)
                }
            }
        }
        .navigationTitle("Library")
    }

    private func selectPhotostream(notInAlbumOnly: Bool) {
        var s = settingsStore.settings
        s.source = .photostream
        s.notInAlbumOnly = notInAlbumOnly
        if notInAlbumOnly, s.order == .random {
            s.order = .newestFirst
        }
        s.normalizeDwell()
        settingsStore.settings = s
        Task { await session.applySettings() }
    }

    private func selectAlbum(_ source: PhotoSource) {
        var s = settingsStore.settings
        s.source = source
        s.notInAlbumOnly = false
        // Albums should follow Flickr’s photoset order by default.
        s.order = .albumOrder
        s.normalizeDwell()
        settingsStore.settings = s
        Task { await session.applySettings() }
    }

    private var privacyPicker: some View {
        List {
            ForEach(PrivacyLevel.allCases) { level in
                choiceButton(
                    title: "\(level.rawValue). \(level.title)",
                    selected: settingsStore.settings.privacyLevel == level
                ) {
                    update(\.privacyLevel, level)
                }
            }
        }
        .navigationTitle("Photo level")
    }

    private var orderPicker: some View {
        List {
            ForEach(PlaybackOrder.allCases) { order in
                choiceButton(
                    title: order.title,
                    selected: settingsStore.settings.order == order
                ) {
                    update(\.order, order)
                }
            }
        }
        .navigationTitle("Order")
    }

    private var dwellPicker: some View {
        List {
            ForEach(dwellChoices, id: \.self) { seconds in
                choiceButton(
                    title: "\(Int(seconds)) seconds",
                    selected: settingsStore.settings.dwellSeconds == seconds
                ) {
                    var s = settingsStore.settings
                    s.dwellSeconds = seconds
                    s.normalizeDwell()
                    settingsStore.settings = s
                    Task { await session.applySettings() }
                }
            }
        }
        .navigationTitle("Dwell")
    }

    private var retentionPicker: some View {
        List {
            ForEach([0, 1, 2, 3, 7, 14, 30], id: \.self) { days in
                choiceButton(
                    title: days == 0 ? "No minimum" : "\(days) day\(days == 1 ? "" : "s")",
                    selected: settingsStore.settings.cacheMinimumAgeDays == days
                ) {
                    update(\.cacheMinimumAgeDays, days)
                }
            }
        }
        .navigationTitle("Min. cache age")
    }

    private var freeSpacePercentPicker: some View {
        List {
            ForEach(Array(stride(from: AppSettings.minimumCacheFreeSpacePercent,
                                 through: AppSettings.maximumCacheFreeSpacePercent,
                                 by: 5)), id: \.self) { percent in
                choiceButton(
                    title: "\(percent)% of free disk",
                    selected: settingsStore.settings.cacheFreeSpacePercent == percent
                ) {
                    var s = settingsStore.settings
                    s.cacheFreeSpacePercent = percent
                    s.normalizeDwell()
                    settingsStore.settings = s
                    Task {
                        await session.useRecommendedCacheBudget()
                        await refreshCacheUsage()
                    }
                }
            }
        }
        .navigationTitle("Free disk to use")
    }

    private func settingRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func choiceButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private var testModeBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.testMode },
            set: { newValue in
                var s = settingsStore.settings
                s.testMode = newValue
                s.normalizeDwell()
                settingsStore.settings = s
                Task { await session.applySettings() }
            }
        )
    }

    private var alwaysShowInfoBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.alwaysShowPhotoInfo },
            set: { newValue in
                var s = settingsStore.settings
                s.alwaysShowPhotoInfo = newValue
                settingsStore.settings = s
            }
        )
    }

    private var basicInfoBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.showBasicInformation },
            set: { newValue in
                var s = settingsStore.settings
                s.showBasicInformation = newValue
                settingsStore.settings = s
            }
        )
    }

    private var debugBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.showInteractionDebug },
            set: { newValue in
                var s = settingsStore.settings
                s.showInteractionDebug = newValue
                settingsStore.settings = s
            }
        )
    }

    private var exactPrivacyBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.exactPrivacyMatch },
            set: { newValue in
                var s = settingsStore.settings
                s.exactPrivacyMatch = newValue
                s.normalizeDwell()
                settingsStore.settings = s
                Task { await session.applySettings() }
            }
        )
    }

    private var removeFromExistingAlbumBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.removeFromExistingAlbumOnAssignment },
            set: { newValue in
                var s = settingsStore.settings
                s.removeFromExistingAlbumOnAssignment = newValue
                settingsStore.settings = s
            }
        )
    }

    private func update<T>(_ keyPath: WritableKeyPath<AppSettings, T>, _ value: T) {
        var s = settingsStore.settings
        s[keyPath: keyPath] = value
        s.normalizeDwell()
        settingsStore.settings = s
        Task { await session.applySettings() }
    }
}
