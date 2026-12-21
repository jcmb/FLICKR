import Foundation

#if canImport(AppKit)
import AppKit
public typealias PlatformImage = NSImage
#elseif canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#endif

public actor ImageCache {
    private let directory: URL
    private let metadata: PhotoMetadataStore
    private let session: URLSession
    private var budgetBytes: Int64
    private var minimumRetention: TimeInterval

    public init(
        directory: URL,
        metadata: PhotoMetadataStore,
        budgetBytes: Int64 = 1_073_741_824,
        minimumRetention: TimeInterval = TimeInterval(AppSettings.defaultCacheMinimumAgeDays * 24 * 60 * 60),
        session: URLSession = .shared
    ) throws {
        self.directory = directory
        self.metadata = metadata
        self.budgetBytes = budgetBytes
        self.minimumRetention = minimumRetention
        self.session = session
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func setBudgetBytes(_ bytes: Int64) {
        budgetBytes = bytes
    }

    public func setMinimumRetention(_ seconds: TimeInterval) {
        minimumRetention = max(0, seconds)
    }

    public struct UsageSnapshot: Sendable, Equatable {
        public var usedBytes: Int64
        public var fileCount: Int
        public var budgetBytes: Int64
        /// Bytes still available under the configured budget.
        public var remainingBudgetBytes: Int64
        /// Cached bytes older than the minimum retention (can be evicted when full).
        public var reclaimableBytes: Int64
        /// Free space on the volume that holds the cache, if known.
        public var volumeAvailableBytes: Int64?
        /// Estimated free volume space after the cache grows to its budget.
        public var projectedVolumeFreeWhenFullBytes: Int64?
    }

    /// Total bytes of cached image files on disk.
    public func usedBytes() -> Int64 {
        cacheEntries().reduce(into: Int64(0)) { $0 += $1.size }
    }

    public func cachedFileCount() -> Int {
        cacheEntries().count
    }

    public func usageSnapshot() -> UsageSnapshot {
        let entries = cacheEntries()
        let used = entries.reduce(into: Int64(0)) { $0 += $1.size }
        let remaining = max(Int64(0), budgetBytes - used)
        let reclaimable = entries
            .filter { Date().timeIntervalSince($0.date) >= minimumRetention }
            .reduce(into: Int64(0)) { $0 += $1.size }
        let volumeFree = volumeAvailableCapacity()
        let projected: Int64?
        if let volumeFree {
            projected = max(Int64(0), volumeFree - remaining)
        } else {
            projected = nil
        }
        return UsageSnapshot(
            usedBytes: used,
            fileCount: entries.count,
            budgetBytes: budgetBytes,
            remainingBudgetBytes: remaining,
            reclaimableBytes: reclaimable,
            volumeAvailableBytes: volumeFree,
            projectedVolumeFreeWhenFullBytes: projected
        )
    }

    private func volumeAvailableCapacity() -> Int64? {
        #if os(tvOS)
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        if let available = values?.volumeAvailableCapacity, available >= 0 {
            return Int64(available)
        }
        return nil
        #else
        let values = try? directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important >= 0 {
            return important
        }
        if let available = values?.volumeAvailableCapacity, available >= 0 {
            return Int64(available)
        }
        return nil
        #endif
    }

    public func localURL(for photo: FlickrPhoto) -> URL? {
        guard let name = photo.localFileName else { return nil }
        let url = directory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Downloads only if the photo passes `privacyLevel`. Never fetches ineligible images.
    /// If the cache is full and nothing older than `minimumRetention` can be evicted, skips download.
    @discardableResult
    public func ensureLocalImage(
        for photo: FlickrPhoto,
        privacyLevel: PrivacyLevel,
        allowNetwork: Bool,
        exactPrivacyMatch: Bool = false
    ) async throws -> URL {
        guard PrivacyFilter.isEligible(photo, level: privacyLevel, exact: exactPrivacyMatch) else {
            throw FlickrError.privacyBlocked
        }

        if let existing = localURL(for: photo) {
            return existing
        }

        guard allowNetwork else {
            throw FlickrError.testModeBlocksNetwork
        }

        guard let remote = ImageSizePicker.preferredURL(for: photo),
              let label = ImageSizePicker.sizeLabel(for: photo) else {
            throw FlickrError.missingSizeURL
        }

        // Estimate ~2 MB before knowing exact size; refine after download headers if needed.
        let estimatedBytes: Int64 = 2_000_000
        guard try await prepareSpace(for: estimatedBytes) else {
            FlickrLog.info("Skip download \(photo.id) — cache full, no evictable files older than retention")
            throw FlickrError.cacheFullProtected
        }

        let (data, response) = try await session.data(from: remote)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FlickrError.http(status: http.statusCode, body: "")
        }

        guard PrivacyFilter.isEligible(photo, level: privacyLevel, exact: exactPrivacyMatch) else {
            throw FlickrError.privacyBlocked
        }

        let actual = Int64(data.count)
        if actual > estimatedBytes {
            guard try await prepareSpace(for: actual - estimatedBytes) else {
                FlickrLog.info("Skip storing \(photo.id) — not enough reclaimable cache space")
                throw FlickrError.cacheFullProtected
            }
        }

        let fileName = "\(photo.id)_\(label).jpg"
        let fileURL = directory.appendingPathComponent(fileName)
        try data.write(to: fileURL, options: .atomic)
        try await metadata.updateLocalFile(photoID: photo.id, fileName: fileName)
        try await enforceBudget()
        return fileURL
    }

    public func loadImage(
        for photo: FlickrPhoto,
        privacyLevel: PrivacyLevel,
        allowNetwork: Bool,
        exactPrivacyMatch: Bool = false
    ) async throws -> PlatformImage {
        let url = try await ensureLocalImage(
            for: photo,
            privacyLevel: privacyLevel,
            allowNetwork: allowNetwork,
            exactPrivacyMatch: exactPrivacyMatch
        )
        #if canImport(AppKit)
        guard let image = NSImage(contentsOf: url) else {
            throw FlickrError.decoding("NSImage")
        }
        return image
        #else
        guard let image = UIImage(contentsOfFile: url.path) else {
            throw FlickrError.decoding("UIImage")
        }
        return image
        #endif
    }

    public func purgeIneligible(
        privacyLevel: PrivacyLevel,
        exactPrivacyMatch: Bool = false
    ) async throws {
        let blocked = await metadata.photosWithLocalFilesOutside(
            privacy: privacyLevel,
            exact: exactPrivacyMatch
        )
        for photo in blocked {
            if let name = photo.localFileName {
                let url = directory.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: url)
            }
            try await metadata.clearLocalFile(photoID: photo.id)
        }
    }

    public func clearAll() async throws {
        for entry in cacheEntries() {
            try? FileManager.default.removeItem(at: entry.url)
        }
        try await metadata.clearAllLocalFiles()
        FlickrLog.info("Image cache cleared")
    }

    public func purgePhotoFile(photoID: String) async throws {
        guard let photo = await metadata.photo(id: photoID),
              let name = photo.localFileName else {
            try? await metadata.clearLocalFile(photoID: photoID)
            return
        }
        let url = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        try await metadata.clearLocalFile(photoID: photoID)
    }

    public func preload(
        photos: [FlickrPhoto],
        privacyLevel: PrivacyLevel,
        allowNetwork: Bool,
        count: Int,
        exactPrivacyMatch: Bool = false
    ) async {
        guard allowNetwork else { return }
        for photo in photos.prefix(count) {
            guard PrivacyFilter.isEligible(photo, level: privacyLevel, exact: exactPrivacyMatch) else { continue }
            if localURL(for: photo) != nil { continue }
            do {
                _ = try await ensureLocalImage(
                    for: photo,
                    privacyLevel: privacyLevel,
                    allowNetwork: true,
                    exactPrivacyMatch: exactPrivacyMatch
                )
            } catch FlickrError.cacheFullProtected {
                FlickrLog.info("Preload stopped — cache full under retention rules")
                return
            } catch {
                continue
            }
        }
    }

    private struct CacheEntry {
        let url: URL
        let date: Date
        let size: Int64
    }

    private func cacheEntries() -> [CacheEntry] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return files.compactMap { url -> CacheEntry? in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let size = Int64(values?.fileSize ?? 0)
            let date = values?.contentModificationDate ?? .distantPast
            return CacheEntry(url: url, date: date, size: size)
        }
    }

    /// Evicts only files older than `minimumRetention` until `needed` bytes are free (or budget allows).
    @discardableResult
    private func prepareSpace(for needed: Int64) async throws -> Bool {
        var used = usedBytes()
        if used + needed <= budgetBytes {
            return true
        }
        var deficit = used + needed - budgetBytes
        let entries = cacheEntries()
            .filter { Date().timeIntervalSince($0.date) >= minimumRetention }
            .sorted { $0.date < $1.date }

        for entry in entries {
            guard deficit > 0 else { break }
            try? FileManager.default.removeItem(at: entry.url)
            deficit -= entry.size
            used -= entry.size
            let id = entry.url.deletingPathExtension().lastPathComponent.split(separator: "_").first.map(String.init)
            if let id {
                try? await metadata.clearLocalFile(photoID: id)
            }
        }
        return used + needed <= budgetBytes
    }

    private func enforceBudget() async throws {
        var used = usedBytes()
        guard used > budgetBytes else { return }
        let entries = cacheEntries()
            .filter { Date().timeIntervalSince($0.date) >= minimumRetention }
            .sorted { $0.date < $1.date }

        for entry in entries {
            guard used > budgetBytes else { break }
            try? FileManager.default.removeItem(at: entry.url)
            used -= entry.size
            let id = entry.url.deletingPathExtension().lastPathComponent.split(separator: "_").first.map(String.init)
            if let id {
                try? await metadata.clearLocalFile(photoID: id)
            }
        }
    }
}

public enum ByteFormat {
    public static func string(bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
