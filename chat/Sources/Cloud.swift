import Foundation
import CryptoKit

/// WebDAV / S3（SigV4）备份。
enum Cloud {
    static let fileName = "lunochat-backup.json"

    // MARK: WebDAV

    private static func davRequest(_ c: CloudConfig, method: String, body: Data? = nil) throws -> URLRequest {
        var base = c.webdavURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { throw LLMError(message: "请先填写 WebDAV 地址") }
        if !base.hasSuffix("/") { base += "/" }
        guard let url = URL(string: base + fileName) else { throw LLMError(message: "WebDAV 地址无效") }
        var r = URLRequest(url: url)
        r.httpMethod = method; r.httpBody = body; r.timeoutInterval = 60
        let cred = Data("\(c.webdavUser):\(c.webdavPass)".utf8).base64EncodedString()
        r.setValue("Basic \(cred)", forHTTPHeaderField: "Authorization")
        return r
    }

    static func webdavUpload(_ data: Data, _ c: CloudConfig) async throws -> String? {
        let (_, resp) = try await URLSession.shared.data(for: davRequest(c, method: "PUT", body: data))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw LLMError(message: "WebDAV HTTP \(code)") }
        return "已上传（\(data.count / 1024) KB）"
    }

    static func webdavDownload(_ c: CloudConfig) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: davRequest(c, method: "GET"))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw LLMError(message: "WebDAV HTTP \(code)") }
        return data
    }

    // MARK: S3 (SigV4)

    private static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
    private static func hmac(_ key: Data, _ msg: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: key)))
    }

    private static func s3Request(_ c: CloudConfig, method: String, body: Data?) throws -> URLRequest {
        guard !c.s3Endpoint.isEmpty, !c.s3Bucket.isEmpty, !c.s3Key.isEmpty, !c.s3Secret.isEmpty else {
            throw LLMError(message: "请先填写 S3 的 Endpoint、Bucket 和密钥")
        }
        guard var comps = URLComponents(string: c.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines)), let host = comps.host else {
            throw LLMError(message: "Endpoint 无效")
        }
        let path: String
        var hostHeader = host
        if c.s3PathStyle { path = "/\(c.s3Bucket)/\(fileName)" } else { path = "/\(fileName)"; hostHeader = "\(c.s3Bucket).\(host)"; comps.host = hostHeader }
        comps.path = path
        guard let url = comps.url else { throw LLMError(message: "Endpoint 无效") }

        let now = Date()
        let f1 = DateFormatter(); f1.dateFormat = "yyyyMMdd'T'HHmmss'Z'"; f1.timeZone = TimeZone(identifier: "UTC"); f1.locale = Locale(identifier: "en_US_POSIX")
        let f2 = DateFormatter(); f2.dateFormat = "yyyyMMdd"; f2.timeZone = TimeZone(identifier: "UTC"); f2.locale = Locale(identifier: "en_US_POSIX")
        let amz = f1.string(from: now), day = f2.string(from: now)
        let payloadHash = hex(SHA256.hash(data: body ?? Data()))
        let hostWithPort = comps.port.map { "\(hostHeader):\($0)" } ?? hostHeader

        let canonicalHeaders = "host:\(hostWithPort)\nx-amz-content-sha256:\(payloadHash)\nx-amz-date:\(amz)\n"
        let signedHeaders = "host;x-amz-content-sha256;x-amz-date"
        let canonical = [method, path, "", canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(day)/\(c.s3Region)/s3/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", amz, scope, hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var k = hmac(Data("AWS4\(c.s3Secret)".utf8), day)
        k = hmac(k, c.s3Region); k = hmac(k, "s3"); k = hmac(k, "aws4_request")
        let sig = hex(hmac(k, toSign))

        var r = URLRequest(url: url)
        r.httpMethod = method; r.httpBody = body; r.timeoutInterval = 60
        r.setValue(amz, forHTTPHeaderField: "x-amz-date")
        r.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        r.setValue("AWS4-HMAC-SHA256 Credential=\(c.s3Key)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(sig)", forHTTPHeaderField: "Authorization")
        return r
    }

    static func s3Put(_ data: Data, _ c: CloudConfig) async throws -> String? {
        let (body, resp) = try await URLSession.shared.data(for: s3Request(c, method: "PUT", body: data))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw LLMError(message: "S3 HTTP \(code)：\(String(decoding: body.prefix(200), as: UTF8.self))") }
        return "已上传（\(data.count / 1024) KB）"
    }

    static func s3Get(_ c: CloudConfig) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: s3Request(c, method: "GET", body: nil))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw LLMError(message: "S3 HTTP \(code)") }
        return data
    }
}
