import Foundation

public struct FlickrCredentials: Sendable, Equatable {
    public let apiKey: String
    public let apiSecret: String

    public init(apiKey: String, apiSecret: String) {
        self.apiKey = apiKey
        self.apiSecret = apiSecret
    }

    public var isConfigured: Bool {
        !apiKey.isEmpty
            && !apiSecret.isEmpty
            && apiKey != "REPLACE_ME"
            && apiSecret != "REPLACE_ME"
    }

    /// Loads from Info.plist keys `FlickrAPIKey` / `FlickrAPISecret`.
    public static func fromBundle(_ bundle: Bundle = .main) -> FlickrCredentials {
        let key = bundle.object(forInfoDictionaryKey: "FlickrAPIKey") as? String ?? ""
        let secret = bundle.object(forInfoDictionaryKey: "FlickrAPISecret") as? String ?? ""
        return FlickrCredentials(apiKey: key, apiSecret: secret)
    }
}
