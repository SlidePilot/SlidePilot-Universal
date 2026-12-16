// A small App Store Connect API client: JWT (ES256) from an API key, JSON requests with paging and
// retries, and the asset upload operations. Foundation and CryptoKit only (no dependencies).
import CryptoKit
import Foundation

typealias JSON = [String: Any]

final class AppStoreConnect {
    private let keyID: String
    private let issuerID: String
    private let key: P256.Signing.PrivateKey
    private let base = URL(string: "https://api.appstoreconnect.apple.com")!
    private var token: (value: String, expires: Date)?
    // No cache: every answer must be current, and the cache folder may not be writable.
    private let session = URLSession(configuration: .ephemeral)

    /// Reads ASC_KEY_ID, ASC_ISSUER_ID and ASC_PRIVATE_KEY (the contents of the .p8 file).
    init(environment env: [String: String]) throws {
        guard let keyID = env["ASC_KEY_ID"], !keyID.isEmpty,
              let issuerID = env["ASC_ISSUER_ID"], !issuerID.isEmpty,
              let pem = env["ASC_PRIVATE_KEY"], !pem.isEmpty
        else { throw UploadError("set ASC_KEY_ID, ASC_ISSUER_ID and ASC_PRIVATE_KEY (see docs/store-screenshots.md)") }
        self.keyID = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.issuerID = issuerID.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            key = try P256.Signing.PrivateKey(pemRepresentation: pem.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            throw UploadError("ASC_PRIVATE_KEY is not a readable .p8 key")
        }
    }

    // Tokens live at most 20 minutes; renew after 10.
    private func bearer() throws -> String {
        if let token, token.expires > Date() { return token.value }
        let now = Int(Date().timeIntervalSince1970)
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"], options: .sortedKeys)
        let claims = try JSONSerialization.data(
            withJSONObject: ["iss": issuerID, "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"], options: .sortedKeys)
        let input = base64URL(header) + "." + base64URL(claims)
        let signature = try key.signature(for: Data(input.utf8)).rawRepresentation
        let value = input + "." + base64URL(signature)
        token = (value, Date().addingTimeInterval(600))
        return value
    }

    /// One API request. Retries rate limits, server errors and network failures a few times.
    @discardableResult
    func call(_ method: String, _ path: String, query: [String: String] = [:], body: JSON? = nil) async throws -> JSON {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return try await send(method, components.url!, body: body)
    }

    /// GETs a list and follows `links.next` until all pages are read.
    func list(_ path: String, query: [String: String] = [:]) async throws -> [JSON] {
        var query = query
        query["limit"] = query["limit"] ?? "200"
        var page = try await call("GET", path, query: query)
        var items = page["data"] as? [JSON] ?? []
        while let next = (page["links"] as? JSON)?["next"] as? String, let url = URL(string: next) {
            page = try await send("GET", url, body: nil)
            items += page["data"] as? [JSON] ?? []
        }
        return items
    }

    private func send(_ method: String, _ url: URL, body: JSON?) async throws -> JSON {
        var attempt = 0
        while true {
            attempt += 1
            var request = URLRequest(url: url, timeoutInterval: 60)
            request.httpMethod = method
            request.setValue("Bearer \(try bearer())", forHTTPHeaderField: "Authorization")
            if let body {
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let data: Data, response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if attempt < 4 { try await backoff(attempt); continue }
                throw UploadError("\(method) \(url.path): \(error.localizedDescription)")
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if [429, 500, 502, 503, 504].contains(status), attempt < 4 { try await backoff(attempt); continue }
            let json = data.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: data)) as? JSON ?? [:]
            guard (200..<300).contains(status) else {
                let errors = (json["errors"] as? [JSON] ?? []).map { "\($0["title"] ?? ""): \($0["detail"] ?? "")" }
                throw UploadError("\(method) \(url.path) failed with \(status). \(errors.joined(separator: "; "))")
            }
            return json
        }
    }

    private func backoff(_ attempt: Int) async throws {
        try await Task.sleep(for: .seconds(2 << attempt))
    }

    /// Sends the file in the parts App Store Connect asked for (`uploadOperations`), outside the API.
    func upload(_ file: Data, operations: [JSON]) async throws {
        for op in operations {
            guard let method = op["method"] as? String, let urlString = op["url"] as? String, let url = URL(string: urlString),
                  let offset = op["offset"] as? Int, let length = op["length"] as? Int, offset + length <= file.count
            else { throw UploadError("unexpected upload operation \(op)") }
            var request = URLRequest(url: url, timeoutInterval: 120)
            request.httpMethod = method
            for header in op["requestHeaders"] as? [JSON] ?? [] {
                if let name = header["name"] as? String, let value = header["value"] as? String {
                    request.setValue(value, forHTTPHeaderField: name)
                }
            }
            let part = file.subdata(in: offset..<offset + length)
            var attempt = 0
            while true {
                attempt += 1
                do {
                    let (_, response) = try await session.upload(for: request, from: part)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if (200..<300).contains(status) { break }
                    if attempt < 4 { try await backoff(attempt); continue }
                    throw UploadError("upload part at \(offset) failed with \(status)")
                } catch let error as UploadError {
                    throw error
                } catch {
                    if attempt < 4 { try await backoff(attempt); continue }
                    throw UploadError("upload part at \(offset): \(error.localizedDescription)")
                }
            }
        }
    }
}

private func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}
