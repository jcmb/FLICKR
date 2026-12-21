import Foundation
import CryptoKit

enum OAuthSigner {
    static func nonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    static func timestamp() -> String {
        String(Int(Date().timeIntervalSince1970))
    }

    static func percentEncode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    static func signatureBaseString(method: String, url: URL, params: [String: String]) -> String {
        let sorted = params.keys.sorted().map { key in
            "\(percentEncode(key))=\(percentEncode(params[key] ?? ""))"
        }.joined(separator: "&")
        return [
            method.uppercased(),
            percentEncode(url.absoluteString),
            percentEncode(sorted)
        ].joined(separator: "&")
    }

    static func hmacSHA1(base: String, consumerSecret: String, tokenSecret: String) -> String {
        let key = "\(percentEncode(consumerSecret))&\(percentEncode(tokenSecret))"
        let keyData = SymmetricKey(data: Data(key.utf8))
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(base.utf8), using: keyData)
        return Data(mac).base64EncodedString()
    }

    static func authorizationHeader(
        method: String,
        url: URL,
        consumerKey: String,
        consumerSecret: String,
        token: String?,
        tokenSecret: String?,
        extraParams: [String: String] = [:]
    ) -> (header: String, queryItems: [URLQueryItem]) {
        var oauth: [String: String] = [
            "oauth_consumer_key": consumerKey,
            "oauth_nonce": nonce(),
            "oauth_signature_method": "HMAC-SHA1",
            "oauth_timestamp": timestamp(),
            "oauth_version": "1.0"
        ]
        if let token {
            oauth["oauth_token"] = token
        }
        for (k, v) in extraParams {
            oauth[k] = v
        }

        // Signature covers oauth_* plus any request params that are not oauth (for REST, method params go in query).
        let all = oauth
        let base = signatureBaseString(method: method, url: url, params: all)
        let sig = hmacSHA1(base: base, consumerSecret: consumerSecret, tokenSecret: tokenSecret ?? "")
        oauth["oauth_signature"] = sig

        let header = "OAuth " + oauth.keys.sorted().map { key in
            "\(percentEncode(key))=\"\(percentEncode(oauth[key] ?? ""))\""
        }.joined(separator: ", ")

        return (header, [])
    }

    /// Signs including additional query/body parameters in the signature base string.
    static func signedAuthorizationHeader(
        method: String,
        url: URL,
        consumerKey: String,
        consumerSecret: String,
        token: String?,
        tokenSecret: String?,
        oauthExtra: [String: String] = [:],
        requestParams: [String: String] = [:]
    ) -> String {
        var oauth: [String: String] = [
            "oauth_consumer_key": consumerKey,
            "oauth_nonce": nonce(),
            "oauth_signature_method": "HMAC-SHA1",
            "oauth_timestamp": timestamp(),
            "oauth_version": "1.0"
        ]
        if let token {
            oauth["oauth_token"] = token
        }
        for (k, v) in oauthExtra {
            oauth[k] = v
        }

        var all = oauth
        for (k, v) in requestParams {
            all[k] = v
        }

        let base = signatureBaseString(method: method, url: url, params: all)
        let sig = hmacSHA1(base: base, consumerSecret: consumerSecret, tokenSecret: tokenSecret ?? "")
        oauth["oauth_signature"] = sig

        return "OAuth " + oauth.keys.sorted().map { key in
            "\(percentEncode(key))=\"\(percentEncode(oauth[key] ?? ""))\""
        }.joined(separator: ", ")
    }
}
