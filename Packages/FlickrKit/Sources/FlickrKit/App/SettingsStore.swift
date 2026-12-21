import Foundation
import Combine

@MainActor
public final class SettingsStore: ObservableObject {
    @Published public var settings: AppSettings {
        didSet {
            guard !isApplyingNormalizedSettings else { return }
            persist()
        }
    }

    private let fileURL: URL
    private var isApplyingNormalizedSettings = false

    public init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("settings.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var initial: AppSettings
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            initial = decoded
        } else {
            initial = AppSettings()
        }
        initial.normalizeDwell()
        // Assign once in init (didSet is not called during init).
        self.settings = initial
        // Persist normalized defaults without going through didSet mutation loops.
        if let data = try? JSONEncoder().encode(initial) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func persist() {
        var normalized = settings
        normalized.normalizeDwell()
        if normalized != settings {
            isApplyingNormalizedSettings = true
            settings = normalized
            isApplyingNormalizedSettings = false
        }
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
