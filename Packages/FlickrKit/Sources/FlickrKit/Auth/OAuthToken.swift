import Foundation

public struct OAuthToken: Codable, Equatable, Sendable {
    public var token: String
    public var tokenSecret: String
    public var userNSID: String?
    public var username: String?
    public var fullname: String?

    public init(
        token: String,
        tokenSecret: String,
        userNSID: String? = nil,
        username: String? = nil,
        fullname: String? = nil
    ) {
        self.token = token
        self.tokenSecret = tokenSecret
        self.userNSID = userNSID
        self.username = username
        self.fullname = fullname
    }

    public var isValid: Bool {
        !token.isEmpty && !tokenSecret.isEmpty
    }

    /// Decodes percent-encoded NSID/username values from older OAuth form parses.
    public func normalized() -> OAuthToken {
        OAuthToken(
            token: token.removingPercentEncoding ?? token,
            tokenSecret: tokenSecret.removingPercentEncoding ?? tokenSecret,
            userNSID: userNSID?.removingPercentEncoding ?? userNSID,
            username: username?.removingPercentEncoding ?? username,
            fullname: fullname?.removingPercentEncoding ?? fullname
        )
    }
}
