import Foundation

public enum FlickrError: Error, LocalizedError, Sendable {
    case notConfigured
    case notAuthenticated
    case testModeBlocksNetwork
    case rateLimited(retryAfter: TimeInterval)
    case http(status: Int, body: String)
    case api(code: Int, message: String)
    case decoding(String)
    case missingSizeURL
    case privacyBlocked
    case cacheFullProtected
    case keychain(OSStatus)
    case oauth(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Flickr API key and secret are not configured."
        case .notAuthenticated:
            return "Sign in with Flickr to access your photos."
        case .testModeBlocksNetwork:
            return "Test mode uses the on-device cache only."
        case .rateLimited(let retryAfter):
            return String(format: "Flickr API limited to 1 call/minute. Retry in %.0fs.", retryAfter)
        case .http(let status, let body):
            return "HTTP \(status): \(body)"
        case .api(let code, let message):
            return "Flickr error \(code): \(message)"
        case .decoding(let detail):
            return "Failed to decode Flickr response: \(detail)"
        case .missingSizeURL:
            return "No 1080-equivalent size URL available for this photo."
        case .privacyBlocked:
            return "Photo does not pass the current privacy filter."
        case .cacheFullProtected:
            return "Cache is full and no files older than the minimum cache age can be removed."
        case .keychain(let status):
            return "Keychain error (\(status))."
        case .oauth(let message):
            return "OAuth error: \(message)"
        case .cancelled:
            return "Cancelled."
        }
    }
}
