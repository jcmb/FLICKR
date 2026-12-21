import Foundation

public struct OAuthRequestToken: Sendable {
    public let token: String
    public let tokenSecret: String
    public let authorizationURL: URL
}

/// Permission level requested during Flickr OAuth authorization.
public enum FlickrOAuthPermission: String, Sendable {
    case read
    case write
    case delete
}

/// Flickr OAuth 1.0a (supports `oob` PIN flow for tvOS and callback flow for macOS).
public actor FlickrOAuth {
    private let credentials: FlickrCredentials
    private let session: URLSession

    private let requestTokenURL = URL(string: "https://www.flickr.com/services/oauth/request_token")!
    private let accessTokenURL = URL(string: "https://www.flickr.com/services/oauth/access_token")!
    private let authorizeBase = URL(string: "https://www.flickr.com/services/oauth/authorize")!

    public init(credentials: FlickrCredentials, session: URLSession = .shared) {
        self.credentials = credentials
        self.session = session
    }

    /// - Parameter callback: Use `oob` for PIN entry (tvOS) or a custom scheme for macOS.
    /// - Parameter permissions: `read` (tvOS), `write` (macOS editing), or `delete`.
    public func fetchRequestToken(
        callback: String,
        permissions: FlickrOAuthPermission = .read
    ) async throws -> OAuthRequestToken {
        guard credentials.isConfigured else { throw FlickrError.notConfigured }

        let oauthExtra = ["oauth_callback": callback]
        let header = OAuthSigner.signedAuthorizationHeader(
            method: "GET",
            url: requestTokenURL,
            consumerKey: credentials.apiKey,
            consumerSecret: credentials.apiSecret,
            token: nil,
            tokenSecret: nil,
            oauthExtra: oauthExtra
        )

        var request = URLRequest(url: requestTokenURL)
        request.httpMethod = "GET"
        request.setValue(header, forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: request)
        try Self.throwIfHTTPError(data: data, response: response)
        let params = Self.parseForm(data)
        guard let token = params["oauth_token"],
              let secret = params["oauth_token_secret"] else {
            throw FlickrError.oauth("Missing request token in response")
        }

        var comps = URLComponents(url: authorizeBase, resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "oauth_token", value: token),
            URLQueryItem(name: "perms", value: permissions.rawValue)
        ]
        guard let authURL = comps.url else {
            throw FlickrError.oauth("Could not build authorize URL")
        }
        return OAuthRequestToken(token: token, tokenSecret: secret, authorizationURL: authURL)
    }

    public func exchangeAccessToken(
        requestToken: OAuthRequestToken,
        verifier: String
    ) async throws -> OAuthToken {
        guard credentials.isConfigured else { throw FlickrError.notConfigured }

        let header = OAuthSigner.signedAuthorizationHeader(
            method: "GET",
            url: accessTokenURL,
            consumerKey: credentials.apiKey,
            consumerSecret: credentials.apiSecret,
            token: requestToken.token,
            tokenSecret: requestToken.tokenSecret,
            oauthExtra: ["oauth_verifier": verifier]
        )

        var request = URLRequest(url: accessTokenURL)
        request.httpMethod = "GET"
        request.setValue(header, forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: request)
        try Self.throwIfHTTPError(data: data, response: response)
        let params = Self.parseForm(data)
        guard let token = params["oauth_token"],
              let secret = params["oauth_token_secret"] else {
            throw FlickrError.oauth("Missing access token in response")
        }
        let nsid = params["user_nsid"]?.removingPercentEncoding ?? params["user_nsid"]
        let username = params["username"]?.removingPercentEncoding ?? params["username"]
        let fullname = params["fullname"]?.removingPercentEncoding ?? params["fullname"]
        FlickrLog.info("OAuth access token exchanged (nsid=\(nsid ?? "nil"), user=\(username ?? "nil"))")
        return OAuthToken(
            token: token.removingPercentEncoding ?? token,
            tokenSecret: secret.removingPercentEncoding ?? secret,
            userNSID: nsid,
            username: username,
            fullname: fullname
        )
    }

    /// Extracts oauth_verifier from a callback URL (macOS ASWebAuthenticationSession).
    public static func verifier(fromCallbackURL url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "oauth_verifier" })?
            .value
    }

    private static func parseForm(_ data: Data) -> [String: String] {
        guard let string = String(data: data, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for pair in string.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                result[parts[0]] = parts[1]
            }
        }
        return result
    }

    private static func throwIfHTTPError(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw FlickrError.http(status: http.statusCode, body: body)
        }
    }
}
