import Foundation

public enum PrivacyFilter {
    public static func eligible(
        _ photos: [FlickrPhoto],
        level: PrivacyLevel,
        exact: Bool = false
    ) -> [FlickrPhoto] {
        photos.filter { isEligible($0, level: level, exact: exact) }
    }

    public static func isEligible(
        _ photo: FlickrPhoto,
        level: PrivacyLevel,
        exact: Bool = false
    ) -> Bool {
        photo.passes(level, exact: exact)
    }
}
