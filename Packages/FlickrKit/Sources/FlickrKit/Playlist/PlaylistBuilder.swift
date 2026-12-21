import Foundation

public enum PlaylistBuilder {
    public static func build(
        photos: [FlickrPhoto],
        order: PlaybackOrder,
        shuffleSeed: UInt64? = nil,
        albumID: String? = nil,
        albumPhotoOrder: [String]? = nil
    ) -> [FlickrPhoto] {
        switch order {
        case .newestFirst:
            return photos.sorted { $0.sortDate > $1.sortDate }
        case .oldestFirst:
            return photos.sorted { $0.sortDate < $1.sortDate }
        case .albumOrder:
            return albumOrdered(
                photos: photos,
                albumID: albumID,
                albumPhotoOrder: albumPhotoOrder
            )
        case .random:
            var weighted: [FlickrPhoto] = []
            weighted.reserveCapacity(photos.count * PlaybackFrequency.normal.weight)
            for photo in photos {
                let tickets = max(1, photo.resolvedPlaybackFrequency.weight)
                for _ in 0..<tickets {
                    weighted.append(photo)
                }
            }
            var generator = SeededGenerator(seed: shuffleSeed ?? UInt64(Date().timeIntervalSince1970))
            weighted.shuffle(using: &generator)
            return weighted
        }
    }

    /// Prefer Flickr’s photoset sequence when we have it; otherwise sort by per-album position.
    private static func albumOrdered(
        photos: [FlickrPhoto],
        albumID: String?,
        albumPhotoOrder: [String]?
    ) -> [FlickrPhoto] {
        if let albumPhotoOrder {
            let byID = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
            var result: [FlickrPhoto] = []
            result.reserveCapacity(photos.count)
            var seen = Set<String>()
            for id in albumPhotoOrder {
                guard let photo = byID[id] else { continue }
                result.append(photo)
                seen.insert(id)
            }
            let missing = photos
                .filter { !seen.contains($0.id) }
                .sorted { lhs, rhs in
                    compareAlbumPositions(lhs, rhs, albumID: albumID)
                }
            return result + missing
        }

        return photos.sorted { lhs, rhs in
            compareAlbumPositions(lhs, rhs, albumID: albumID)
        }
    }

    private static func compareAlbumPositions(
        _ lhs: FlickrPhoto,
        _ rhs: FlickrPhoto,
        albumID: String?
    ) -> Bool {
        if let albumID {
            let leftIndex = lhs.albumPosition(for: albumID)
            let rightIndex = rhs.albumPosition(for: albumID)
            if leftIndex != rightIndex {
                return leftIndex < rightIndex
            }
            return lhs.id < rhs.id
        }

        // Photostream “album order”: group by album label, then photoset index.
        let leftAlbum = lhs.albumTitle ?? lhs.albumId ?? ""
        let rightAlbum = rhs.albumTitle ?? rhs.albumId ?? ""
        if leftAlbum != rightAlbum {
            return leftAlbum.localizedCaseInsensitiveCompare(rightAlbum) == .orderedAscending
        }
        let leftIndex = lhs.albumIndex ?? Int.max
        let rightIndex = rhs.albumIndex ?? Int.max
        if leftIndex != rightIndex {
            return leftIndex < rightIndex
        }
        return lhs.id < rhs.id
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x4d595df4d0f33173 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
}
