import SwiftUI
import AppKit
import FlickrKit

struct SettingsView: View {
    @EnvironmentObject private var settingsStore: SettingsStore

    var body: some View {
        SettingsForm(compact: false)
            .formStyle(.grouped)
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear {
                // Defer — mutating window level during layout triggers NSLayout recursion warnings.
                DispatchQueue.main.async {
                    WindowFrontmostController.applyToMainWindows(enabled: false)
                }
            }
            .onDisappear {
                DispatchQueue.main.async {
                    WindowFrontmostController.applyToMainWindows(
                        enabled: settingsStore.settings.keepFrontmost
                    )
                }
            }
    }
}

struct SettingsForm: View {
    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore
    var compact: Bool
    @State private var cacheUsageText = "Measuring…"

    var body: some View {
        Form {
            Section("Source") {
                Picker("Library", selection: Binding(
                    get: { settingsStore.settings.source },
                    set: { source in
                        var s = settingsStore.settings
                        s.source = source
                        if source != .photostream {
                            s.notInAlbumOnly = false
                            // Albums should follow Flickr’s photoset order by default.
                            s.order = .albumOrder
                        }
                        s.normalizeDwell()
                        settingsStore.settings = s
                    }
                )) {
                    Text("Photostream").tag(PhotoSource.photostream)
                    ForEach(session.albums) { album in
                        Text(album.title).tag(PhotoSource.album(id: album.id, title: album.title))
                    }
                }
                .pickerStyle(.menu)
                Button("Refresh Albums") {
                    Task { await session.refreshAlbums() }
                }
                .disabled(settingsStore.settings.testMode || !session.isSignedIn)
                if settingsStore.settings.testMode {
                    Text("Disable test mode to call Flickr.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !session.isSignedIn {
                    Text("Sign in to load albums.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if session.albums.isEmpty {
                    Text("No albums loaded yet — tap Refresh Albums.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(session.albums.count) album(s) available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Privacy") {
                Picker("Photo level", selection: binding(\.privacyLevel)) {
                    ForEach(PrivacyLevel.allCases) { level in
                        Text("\(level.rawValue). \(level.title)").tag(level)
                    }
                }
                .pickerStyle(.menu)
                Text("Current: \(settingsStore.settings.privacyLevel.rawValue). \(settingsStore.settings.privacyLevel.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Exact privacy match only", isOn: binding(\.exactPrivacyMatch))
                Text(
                    settingsStore.settings.exactPrivacyMatch
                        ? "Shows only photos at the selected privacy level."
                        : "Default is a ceiling (level 4 = friends & family and less restricted). Images that fail are never downloaded."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Toggle("Not in an album only", isOn: Binding(
                    get: { settingsStore.settings.notInAlbumOnly },
                    set: { enabled in
                        var s = settingsStore.settings
                        guard s.source == .photostream else {
                            s.notInAlbumOnly = false
                            s.normalizeDwell()
                            settingsStore.settings = s
                            return
                        }
                        s.notInAlbumOnly = enabled
                        if enabled, s.order == .random {
                            s.order = .newestFirst
                        }
                        s.normalizeDwell()
                        settingsStore.settings = s
                    }
                ))
                .disabled(settingsStore.settings.source != .photostream)
                Text(
                    settingsStore.settings.source == .photostream
                        ? "Limits the photostream playlist to photos with no album membership. Uses ordered playback (not random)."
                        : "Available only when Library is Photostream."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Toggle(
                    "Remove from existing album on assignment",
                    isOn: binding(\.removeFromExistingAlbumOnAssignment)
                )
                Text(
                    "When adding a photo to another album, also remove it from the album currently selected as Library."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("Playback") {
                Picker("Order", selection: binding(\.order)) {
                    ForEach(PlaybackOrder.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }
                .pickerStyle(.menu)

                LabeledContent("Dwell") {
                    HStack(spacing: 8) {
                        Text("\(Int(settingsStore.settings.dwellSeconds)) s")
                            .monospacedDigit()
                            .frame(minWidth: 44, alignment: .trailing)
                        Stepper(
                            "",
                            value: dwellBinding,
                            in: settingsStore.settings.testMode
                                ? AppSettings.testModeMinimumDwellSeconds...120
                                : AppSettings.minimumDwellSeconds...120,
                            step: settingsStore.settings.testMode ? 1 : 5
                        )
                        .labelsHidden()
                    }
                }
                Text(settingsStore.settings.testMode ? "Minimum 1s in test mode." : "Minimum 15 seconds.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Review mode", isOn: binding(\.reviewMode))
                Text("Keeps photo info open and disables auto-advance — use ← → or Space only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Test mode (cache only, short dwell allowed)", isOn: binding(\.testMode))
                Toggle("Keep window frontmost", isOn: binding(\.keepFrontmost))
                Text("Floats above other apps (useful for slideshow). Turned off while Settings is open.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Always show photo info", isOn: binding(\.alwaysShowPhotoInfo))
                Text("Keeps the metadata overlay visible on every slide.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Show basic information", isOn: binding(\.showBasicInformation))
                Text("Shows title, description, date taken, and place at the bottom of each slide for 5 seconds.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Interaction debug overlay", isOn: binding(\.showInteractionDebug))
                Text("Shows live remote/key events on the slideshow.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Cache") {
                Text(cacheUsageText)
                    .foregroundStyle(.secondary)
                if !compact {
                    LabeledContent("Free disk for cache") {
                        HStack(spacing: 8) {
                            Text("\(settingsStore.settings.cacheFreeSpacePercent)%")
                                .monospacedDigit()
                                .frame(minWidth: 40, alignment: .trailing)
                            Stepper(
                                "",
                                value: Binding(
                                    get: { settingsStore.settings.cacheFreeSpacePercent },
                                    set: { percent in
                                        var s = settingsStore.settings
                                        s.cacheFreeSpacePercent = percent
                                        s.normalizeDwell()
                                        settingsStore.settings = s
                                        Task {
                                            await session.useRecommendedCacheBudget()
                                            await refreshCacheUsage()
                                        }
                                    }
                                ),
                                in: AppSettings.minimumCacheFreeSpacePercent...AppSettings.maximumCacheFreeSpacePercent,
                                step: 5
                            )
                            .labelsHidden()
                        }
                    }
                    Text("Budget: \(ByteFormat.string(bytes: settingsStore.settings.cacheBudgetBytes))")
                        .foregroundStyle(.secondary)
                    Button("Apply \(settingsStore.settings.cacheFreeSpacePercent)% of free disk now") {
                        Task {
                            await session.useRecommendedCacheBudget()
                            await refreshCacheUsage()
                        }
                    }
                    Text("Default targets about 2 GB of free disk. On launch, a leftover 1 GB budget is raised using that percent.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    LabeledContent("Keep images at least") {
                        HStack(spacing: 8) {
                            Text("\(settingsStore.settings.cacheMinimumAgeDays) day(s)")
                                .monospacedDigit()
                                .frame(minWidth: 64, alignment: .trailing)
                            Stepper(
                                "",
                                value: Binding(
                                    get: { settingsStore.settings.cacheMinimumAgeDays },
                                    set: { days in
                                        var s = settingsStore.settings
                                        s.cacheMinimumAgeDays = days
                                        s.normalizeDwell()
                                        settingsStore.settings = s
                                    }
                                ),
                                in: 0...30,
                                step: 1
                            )
                            .labelsHidden()
                        }
                    }
                    Text("When the cache is full, new downloads are skipped unless a file older than this age can be removed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Refresh cache size") {
                    Task { await refreshCacheUsage() }
                }
                Button("Clear Cache", role: .destructive) {
                    Task {
                        await session.clearImageCache()
                        await refreshCacheUsage()
                    }
                }
            }

            if !compact {
                Section("Transitions") {
                    Text("v1 uses a hard cut. Additional transitions (\(TransitionStyle.allCases.count - 1) planned) come later.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Diagnostics") {
                    Text("Log file")
                    Text(session.logFilePath)
                        .font(.caption2)
                        .textSelection(.enabled)
                    Button("Reveal Log in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.logFilePath)])
                    }
                }
            }
        }
        .onChange(of: settingsStore.settings) { _, _ in
            Task {
                await session.applySettings()
                await refreshCacheUsage()
            }
        }
        .task {
            await refreshCacheUsage()
        }
    }

    private func refreshCacheUsage() async {
        let usage = await session.cacheUsage()
        cacheUsageText = usage.summary
    }

    private var dwellBinding: Binding<TimeInterval> {
        Binding(
            get: { settingsStore.settings.dwellSeconds },
            set: { value in
                var s = settingsStore.settings
                s.dwellSeconds = value
                s.normalizeDwell()
                settingsStore.settings = s
            }
        )
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { settingsStore.settings[keyPath: keyPath] },
            set: { value in
                var s = settingsStore.settings
                s[keyPath: keyPath] = value
                s.normalizeDwell()
                settingsStore.settings = s
            }
        )
    }
}
