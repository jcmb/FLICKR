import Foundation

/// Selects ~1080p-class Flickr size URLs only (never original / 3K / 4K / 6K).
public enum ImageSizePicker {
    /// True when Flickr returned at least one ~1080-class size for this photo.
    /// Smaller-only photos (thumb / 640 / etc.) are not showable and should be skipped.
    public static func hasPreferredSize(_ photo: FlickrPhoto) -> Bool {
        preferredURL(for: photo) != nil
    }

    public static func preferredURL(for photo: FlickrPhoto) -> URL? {
        // Prefer Large 1600 (h), then Large 2048 (k) only as fallback, then 1024 (b), then 800 (c).
        if let h = photo.urlH, let url = URL(string: h) { return url }
        if let k = photo.urlK, let url = URL(string: k) { return url }
        if let b = photo.urlB, let url = URL(string: b) { return url }
        if let c = photo.urlC, let url = URL(string: c) { return url }
        return nil
    }

    /// Smaller mid-size first — used for duplicate fingerprinting downloads.
    public static func fingerprintURL(for photo: FlickrPhoto) -> URL? {
        if let c = photo.urlC, let url = URL(string: c) { return url }
        if let b = photo.urlB, let url = URL(string: b) { return url }
        if let h = photo.urlH, let url = URL(string: h) { return url }
        if let k = photo.urlK, let url = URL(string: k) { return url }
        return nil
    }

    public static func sizeLabel(for photo: FlickrPhoto) -> String? {
        if photo.urlH != nil { return "h" }
        if photo.urlK != nil { return "k" }
        if photo.urlB != nil { return "b" }
        if photo.urlC != nil { return "c" }
        return nil
    }
}
