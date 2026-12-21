import Foundation

public extension FlickrPhoto {
    var privacyLabel: String {
        if isPublic { return "Public" }
        if isFriend && isFamily { return "Friends & family" }
        if isFriend { return "Friends" }
        if isFamily { return "Family" }
        return "Private"
    }

    var sizeLabel: String {
        if urlH != nil { return "Large 1600 (h)" }
        if urlK != nil { return "Large 2048 (k)" }
        if urlB != nil { return "Large 1024 (b)" }
        if urlC != nil { return "Medium 800 (c)" }
        return "Unknown"
    }

    var hasGeoCoordinates: Bool {
        guard let latitude, let longitude else { return false }
        // Flickr uses 0,0 when no geotag is present on some list payloads.
        return !(latitude == 0 && longitude == 0)
    }

    var locationLabel: String? {
        guard hasGeoCoordinates, let latitude, let longitude else { return nil }
        return LocationFormat.dms(latitude: latitude, longitude: longitude)
    }

    /// Non-empty title, or nil when the photo is untitled.
    var displayTitle: String? {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    var trimmedDescription: String? {
        guard let photoDescription else { return nil }
        let text = photoDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Full on-screen metadata rows (photos only — excluded fields omitted).
    func metadataRows(
        dateFormatter: DateFormatter = FlickrPhoto.defaultMetadataDateFormatter
    ) -> [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if let displayTitle {
            rows.append(("Title", displayTitle))
        }

        if let dateTaken {
            rows.append(("Taken", dateFormatter.string(from: dateTaken)))
        }

        if let description = trimmedDescription {
            rows.append(("Description", description))
        }
        rows.append(("Privacy", privacyLabel))

        if hasGeoCoordinates, let latitude, let longitude {
            if let placeName, !placeName.isEmpty {
                rows.append(("Location", placeName))
            }
            rows.append(("Coordinates", LocationFormat.dms(latitude: latitude, longitude: longitude)))
        }

        if !tags.isEmpty {
            rows.append(("Tags", tags.joined(separator: ", ")))
        }
        if let views {
            rows.append(("Views", "\(views)"))
        }

        if let camera, !camera.isEmpty {
            rows.append(("Camera", camera))
        }
        if let lens, !lens.isEmpty {
            rows.append(("Lens", lens))
        }
        if let focalLength, !focalLength.isEmpty {
            rows.append(("Focal length", focalLength))
        }
        if let aperture, !aperture.isEmpty {
            rows.append(("Aperture", aperture))
        }
        if let exposure, !exposure.isEmpty {
            rows.append(("Exposure", exposure))
        }
        if let iso, !iso.isEmpty {
            rows.append(("ISO", iso))
        }

        if !machineTags.isEmpty {
            rows.append(("Machine tags", machineTags.joined(separator: ", ")))
        }
        let albumNames = albumDisplayNames
        if albumNames.count == 1 {
            rows.append(("Album", albumNames[0]))
        } else if albumNames.count > 1 {
            rows.append(("Albums", albumNames.joined(separator: ", ")))
        }
        if let albumIndex {
            rows.append(("Album position", "\(albumIndex + 1)"))
        }

        rows.append(("Playback", resolvedPlaybackFrequency.title))

        return rows
    }

    static let defaultMetadataDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}
