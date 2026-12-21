import Foundation

/// A confirmed set of same-shot duplicates. `photos` is ordered keep-first (newest upload).
public struct DuplicateCluster: Sendable, Identifiable, Equatable {
    public let id: String
    public let photos: [FlickrPhoto]
    public let keepID: String
    public let removeIDs: [String]

    public init(photos: [FlickrPhoto]) {
        precondition(!photos.isEmpty)
        let ordered = photos.sorted {
            ($0.dateUpload ?? .distantPast) > ($1.dateUpload ?? .distantPast)
        }
        self.photos = ordered
        self.keepID = ordered[0].id
        self.removeIDs = Array(ordered.dropFirst().map(\.id))
        self.id = ordered.map(\.id).joined(separator: "+")
    }
}

/// Groups photostream photos into duplicate candidates, then confirms via dHash.
public enum DuplicateDetector {
    /// Metadata key for candidate grouping, or `nil` when the photo cannot be grouped safely.
    public static func candidateKey(for photo: FlickrPhoto) -> String? {
        let title = photo.title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)

        if let taken = photo.dateTaken {
            let seconds = Int(taken.timeIntervalSince1970)
            return "t:\(seconds)|\(title)"
        }
        // Without dateTaken, only group when title is non-empty (avoids one giant untitled bucket).
        guard !title.isEmpty, let upload = photo.dateUpload else { return nil }
        let seconds = Int(upload.timeIntervalSince1970)
        return "u:\(seconds)|\(title)"
    }

    /// Photos that share a candidate key, each group sorted newest-upload first. Size ≥ 2 only.
    public static func candidateGroups(from photos: [FlickrPhoto]) -> [[FlickrPhoto]] {
        var buckets: [String: [FlickrPhoto]] = [:]
        for photo in photos {
            guard let key = candidateKey(for: photo) else { continue }
            buckets[key, default: []].append(photo)
        }
        return buckets.values
            .filter { $0.count >= 2 }
            .map { group in
                group.sorted {
                    ($0.dateUpload ?? .distantPast) > ($1.dateUpload ?? .distantPast)
                }
            }
            .sorted { ($0.first?.dateUpload ?? .distantPast) > ($1.first?.dateUpload ?? .distantPast) }
    }

    /// Within each candidate group, cluster photos whose fingerprints are within `maxHamming`.
    public static func confirmedClusters(
        candidateGroups: [[FlickrPhoto]],
        fingerprints: [String: UInt64],
        maxHamming: Int = ImageFingerprint.defaultMaxHammingDistance
    ) -> [DuplicateCluster] {
        var result: [DuplicateCluster] = []
        for group in candidateGroups {
            let withHash = group.filter { fingerprints[$0.id] != nil }
            guard withHash.count >= 2 else { continue }

            let n = withHash.count
            var parent = Array(0..<n)
            func find(_ i: Int) -> Int {
                var x = i
                while parent[x] != x {
                    parent[x] = parent[parent[x]]
                    x = parent[x]
                }
                return x
            }
            func union(_ a: Int, _ b: Int) {
                let ra = find(a)
                let rb = find(b)
                if ra != rb { parent[rb] = ra }
            }

            for i in 0..<n {
                guard let hi = fingerprints[withHash[i].id] else { continue }
                for j in (i + 1)..<n {
                    guard let hj = fingerprints[withHash[j].id] else { continue }
                    if ImageFingerprint.hammingDistance(hi, hj) <= maxHamming {
                        union(i, j)
                    }
                }
            }

            var components: [Int: [FlickrPhoto]] = [:]
            for i in 0..<n {
                components[find(i), default: []].append(withHash[i])
            }
            for members in components.values where members.count >= 2 {
                result.append(DuplicateCluster(photos: members))
            }
        }
        return result.sorted {
            ($0.photos.first?.dateUpload ?? .distantPast) > ($1.photos.first?.dateUpload ?? .distantPast)
        }
    }
}
