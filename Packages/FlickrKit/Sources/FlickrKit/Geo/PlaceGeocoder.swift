import CoreLocation
import Foundation

public enum PlaceGeocoder {
    /// Reverse-geocode coordinates into a human-readable place label.
    /// Honors Flickr geo accuracy so coarse tags don't invent a street address.
    public static func placeName(
        latitude: Double,
        longitude: Double,
        geoAccuracy: Int?
    ) async -> String? {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        let geocoder = CLGeocoder()
        do {
            let placemarks = try await geocoder.reverseGeocodeLocation(location)
            guard let placemark = placemarks.first else { return nil }
            return format(placemark: placemark, geoAccuracy: geoAccuracy)
        } catch {
            FlickrLog.error("Reverse geocode failed: \(error.localizedDescription)")
            return nil
        }
    }

    public static func format(placemark: CLPlacemark, geoAccuracy: Int?) -> String? {
        // Flickr: 1=world … 6≈city … 11≈street … 16≈building.
        let accuracy = geoAccuracy ?? 16
        var parts: [String] = []

        if accuracy >= 14 {
            if let thoroughfare = placemark.thoroughfare, !thoroughfare.isEmpty {
                parts.append(thoroughfare)
            } else if let name = placemark.name,
                      name != placemark.locality,
                      name != placemark.administrativeArea {
                parts.append(name)
            }
        }

        if accuracy >= 6, let locality = placemark.locality, !locality.isEmpty {
            parts.append(locality)
        }

        if let admin = placemark.administrativeArea, !admin.isEmpty,
           admin != parts.last {
            parts.append(admin)
        }

        if let country = placemark.country, !country.isEmpty {
            parts.append(country)
        }

        let joined = parts.joined(separator: ", ")
        return joined.isEmpty ? nil : joined
    }
}
