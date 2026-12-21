import Foundation

public struct AppSettings: Codable, Equatable, Sendable {
    public static let minimumDwellSeconds: TimeInterval = 15
    public static let defaultDwellSeconds: TimeInterval = 30
    public static let testModeMinimumDwellSeconds: TimeInterval = 1
    public static let defaultCacheMinimumAgeDays: Int = 3
    /// Legacy fixed default (1 GB). Kept so we can migrate existing installs to free-space sizing.
    public static let legacyDefaultCacheBudgetBytes: Int64 = 1_073_741_824
    public static let minimumCacheFreeSpacePercent: Int = 10
    public static let maximumCacheFreeSpacePercent: Int = 80
    public static let defaultCacheFreeSpacePercent: Int = 80
    /// Preferred first-run macOS cache size (~2 GB of free disk).
    public static let targetDefaultCacheBudgetBytes: Int64 = 2 * 1_073_741_824
    public static let minimumCacheBudgetBytes: Int64 = 512 * 1_048_576
    public static let maximumCacheBudgetBytes: Int64 = 64 * 1_048_576 * 1_024

    /// Suggested cache budget from currently free volume space using the configured percent (10–80).
    public static func suggestedCacheBudgetBytes(
        volumeAvailableBytes: Int64?,
        freeSpacePercent: Int = AppSettings.defaultCacheFreeSpacePercent
    ) -> Int64 {
        let free = max(Int64(0), volumeAvailableBytes ?? legacyDefaultCacheBudgetBytes)
        let percent = min(maximumCacheFreeSpacePercent, max(minimumCacheFreeSpacePercent, freeSpacePercent))
        let suggested = Int64(Double(free) * (Double(percent) / 100.0))
        return min(maximumCacheBudgetBytes, max(minimumCacheBudgetBytes, suggested))
    }

    /// Percent of free disk that yields about `targetBytes` (clamped 10–80).
    public static func percentTowardTargetBudget(
        volumeAvailableBytes: Int64?,
        targetBytes: Int64 = AppSettings.targetDefaultCacheBudgetBytes
    ) -> Int {
        let free = max(Int64(1), volumeAvailableBytes ?? (targetBytes * 10))
        let raw = Int(ceil(Double(targetBytes) / Double(free) * 100.0))
        return min(maximumCacheFreeSpacePercent, max(minimumCacheFreeSpacePercent, raw))
    }

    public var source: PhotoSource
    public var privacyLevel: PrivacyLevel
    public var order: PlaybackOrder
    public var dwellSeconds: TimeInterval
    public var testMode: Bool
    public var cacheBudgetBytes: Int64
    /// Percent of currently free disk to use when sizing the cache budget (10–80).
    public var cacheFreeSpacePercent: Int
    public var preloadCount: Int
    /// When true (macOS), keep the app window above other apps.
    public var keepFrontmost: Bool
    /// Last photo shown during ordered playback; used to resume newest/oldest/album order.
    public var orderedResumePhotoID: String?
    /// Cached files younger than this many days are not evicted to make room for downloads.
    public var cacheMinimumAgeDays: Int
    /// Shows a live overlay of remote / interaction events (tvOS + macOS slideshow).
    public var showInteractionDebug: Bool
    /// Keeps the photo info overlay visible for every slide (Select/click no longer toggles it).
    public var alwaysShowPhotoInfo: Bool
    /// Briefly shows title, description, date taken, and geocoded place at the bottom of each slide.
    public var showBasicInformation: Bool
    /// When true, playlist/cache eligibility requires an exact privacy match (not a ceiling).
    public var exactPrivacyMatch: Bool
    /// When true, only photos that are not in any album are eligible.
    public var notInAlbumOnly: Bool
    /// Photo info always visible; auto-advance disabled — ← → / Space only.
    public var reviewMode: Bool
    /// When adding a photo to another album, also remove it from the album currently selected as Library.
    public var removeFromExistingAlbumOnAssignment: Bool

    public init(
        source: PhotoSource = .photostream,
        privacyLevel: PrivacyLevel = .default,
        order: PlaybackOrder = .newestFirst,
        dwellSeconds: TimeInterval = AppSettings.defaultDwellSeconds,
        testMode: Bool = false,
        cacheBudgetBytes: Int64 = AppSettings.legacyDefaultCacheBudgetBytes,
        cacheFreeSpacePercent: Int = AppSettings.defaultCacheFreeSpacePercent,
        preloadCount: Int = 15,
        keepFrontmost: Bool = false,
        orderedResumePhotoID: String? = nil,
        cacheMinimumAgeDays: Int = AppSettings.defaultCacheMinimumAgeDays,
        showInteractionDebug: Bool = false,
        alwaysShowPhotoInfo: Bool = false,
        showBasicInformation: Bool = false,
        exactPrivacyMatch: Bool = false,
        notInAlbumOnly: Bool = false,
        reviewMode: Bool = false,
        removeFromExistingAlbumOnAssignment: Bool = false
    ) {
        self.source = source
        self.privacyLevel = privacyLevel
        self.order = order
        self.dwellSeconds = dwellSeconds
        self.testMode = testMode
        self.cacheBudgetBytes = cacheBudgetBytes
        self.cacheFreeSpacePercent = cacheFreeSpacePercent
        self.preloadCount = preloadCount
        self.keepFrontmost = keepFrontmost
        self.orderedResumePhotoID = orderedResumePhotoID
        self.cacheMinimumAgeDays = cacheMinimumAgeDays
        self.showInteractionDebug = showInteractionDebug
        self.alwaysShowPhotoInfo = alwaysShowPhotoInfo
        self.showBasicInformation = showBasicInformation
        self.exactPrivacyMatch = exactPrivacyMatch
        self.notInAlbumOnly = notInAlbumOnly
        self.reviewMode = reviewMode
        self.removeFromExistingAlbumOnAssignment = removeFromExistingAlbumOnAssignment
        normalizeDwell()
    }

    /// “Not in an album” only applies to photostream; album sources ignore the flag.
    public var effectiveNotInAlbumOnly: Bool {
        notInAlbumOnly && source == .photostream
    }

    /// Label for the Library picker (includes the “Not in an album” virtual source).
    public var libraryDisplayName: String {
        if effectiveNotInAlbumOnly {
            return "Not in an album"
        }
        return source.displayName
    }

    /// Playback order used for the playlist. Non-album-only mode never uses random.
    public var effectivePlaybackOrder: PlaybackOrder {
        if effectiveNotInAlbumOnly, order == .random {
            return .newestFirst
        }
        return order
    }

    public var effectiveDwellSeconds: TimeInterval {
        if testMode {
            return max(Self.testModeMinimumDwellSeconds, dwellSeconds)
        }
        return max(Self.minimumDwellSeconds, dwellSeconds)
    }

    public var cacheMinimumRetention: TimeInterval {
        TimeInterval(max(0, cacheMinimumAgeDays)) * 24 * 60 * 60
    }

    public mutating func normalizeDwell() {
        if !testMode {
            dwellSeconds = max(Self.minimumDwellSeconds, dwellSeconds)
        } else {
            dwellSeconds = max(Self.testModeMinimumDwellSeconds, dwellSeconds)
        }
        cacheMinimumAgeDays = max(0, cacheMinimumAgeDays)
        cacheFreeSpacePercent = min(
            Self.maximumCacheFreeSpacePercent,
            max(Self.minimumCacheFreeSpacePercent, cacheFreeSpacePercent)
        )
        // Album library source cannot use “not in an album”.
        if source != .photostream {
            notInAlbumOnly = false
        }
        if effectiveNotInAlbumOnly, order == .random {
            order = .newestFirst
        }
    }

    enum CodingKeys: String, CodingKey {
        case source, privacyLevel, order, dwellSeconds, testMode
        case cacheBudgetBytes, cacheFreeSpacePercent, preloadCount, keepFrontmost, orderedResumePhotoID
        case cacheMinimumAgeDays, showInteractionDebug, alwaysShowPhotoInfo, showBasicInformation
        case exactPrivacyMatch, notInAlbumOnly, reviewMode, removeFromExistingAlbumOnAssignment
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(PhotoSource.self, forKey: .source) ?? .photostream
        privacyLevel = try c.decodeIfPresent(PrivacyLevel.self, forKey: .privacyLevel) ?? .default
        order = try c.decodeIfPresent(PlaybackOrder.self, forKey: .order) ?? .newestFirst
        dwellSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .dwellSeconds) ?? Self.defaultDwellSeconds
        testMode = try c.decodeIfPresent(Bool.self, forKey: .testMode) ?? false
        cacheBudgetBytes = try c.decodeIfPresent(Int64.self, forKey: .cacheBudgetBytes)
            ?? Self.legacyDefaultCacheBudgetBytes
        cacheFreeSpacePercent = try c.decodeIfPresent(Int.self, forKey: .cacheFreeSpacePercent)
            ?? Self.defaultCacheFreeSpacePercent
        preloadCount = try c.decodeIfPresent(Int.self, forKey: .preloadCount) ?? 15
        keepFrontmost = try c.decodeIfPresent(Bool.self, forKey: .keepFrontmost) ?? false
        orderedResumePhotoID = try c.decodeIfPresent(String.self, forKey: .orderedResumePhotoID)
        cacheMinimumAgeDays = try c.decodeIfPresent(Int.self, forKey: .cacheMinimumAgeDays)
            ?? Self.defaultCacheMinimumAgeDays
        showInteractionDebug = try c.decodeIfPresent(Bool.self, forKey: .showInteractionDebug) ?? false
        alwaysShowPhotoInfo = try c.decodeIfPresent(Bool.self, forKey: .alwaysShowPhotoInfo) ?? false
        showBasicInformation = try c.decodeIfPresent(Bool.self, forKey: .showBasicInformation) ?? false
        exactPrivacyMatch = try c.decodeIfPresent(Bool.self, forKey: .exactPrivacyMatch) ?? false
        notInAlbumOnly = try c.decodeIfPresent(Bool.self, forKey: .notInAlbumOnly) ?? false
        reviewMode = try c.decodeIfPresent(Bool.self, forKey: .reviewMode) ?? false
        removeFromExistingAlbumOnAssignment = try c.decodeIfPresent(
            Bool.self,
            forKey: .removeFromExistingAlbumOnAssignment
        ) ?? false
        normalizeDwell()
    }
}
