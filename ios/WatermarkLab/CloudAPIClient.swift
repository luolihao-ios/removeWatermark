import Foundation

actor CloudAPIClient {
    private let session: URLSession
    private let defaults = UserDefaults.standard

    private static let baseURLKey = "watermarklab.backend.baseURL"
    private static let deviceIDKey = "watermarklab.device.id"
    private static let appAccountTokenKey = "watermarklab.appAccountToken"
    private static let accessTokenKey = "watermarklab.accessToken"

    init(session: URLSession = .shared) {
        self.session = session
    }

    private static let defaultProductionBaseURL = "https://jingzhen-edge-api.luolihao1234.workers.dev"

    var baseURLString: String {
        let saved = defaults.string(forKey: Self.baseURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let saved, !saved.isEmpty, saved != "http://127.0.0.1:8000" {
            return saved
        }
        return Self.defaultProductionBaseURL
    }

    func setBaseURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        defaults.set(normalized, forKey: Self.baseURLKey)
        defaults.removeObject(forKey: Self.accessTokenKey)
    }

    var deviceID: String {
        if let existing = defaults.string(forKey: Self.deviceIDKey), !existing.isEmpty {
            return existing
        }
        let created = "dev-\(UUID().uuidString)"
        defaults.set(created, forKey: Self.deviceIDKey)
        return created
    }

    var appAccountToken: UUID {
        if let existing = defaults.string(forKey: Self.appAccountTokenKey), let uuid = UUID(uuidString: existing) {
            return uuid
        }
        let created = UUID()
        defaults.set(created.uuidString, forKey: Self.appAccountTokenKey)
        return created
    }

    private var accessToken: String? {
        get { defaults.string(forKey: Self.accessTokenKey) }
        set {
            if let newValue { defaults.set(newValue, forKey: Self.accessTokenKey) }
            else { defaults.removeObject(forKey: Self.accessTokenKey) }
        }
    }

    private func endpoint(_ path: String) throws -> URL {
        let base = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, let url = URL(string: base + path) else {
            throw RepairError.message("后端服务地址无效，请在设置中检查服务器 URL。")
        }
        return url
    }

    func checkHealth() async throws -> Bool {
        let url = try endpoint("/health")
        let (_, resp) = try await session.data(from: url)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw RepairError.message("无法连接后端服务器。")
        }
        return true
    }

    func authenticate() async throws -> AuthResponse {
        let payload: [String: String] = [
            "device_id": deviceID,
            "app_account_token": appAccountToken.uuidString,
        ]
        let auth: AuthResponse = try await requestJSON("/v1/auth/anonymous", method: "POST", body: payload, authorized: false)
        accessToken = auth.accessToken
        return auth
    }

    private func ensureToken() async throws -> String {
        if let accessToken, !accessToken.isEmpty { return accessToken }
        let auth = try await authenticate()
        return auth.accessToken
    }

    func fetchWallet() async throws -> UserWallet {
        try await requestJSON("/v1/me", method: "GET", body: Optional<String>.none, authorized: true)
    }

    func parseIntent(prompt: String, duration: Double, position: Double, tapPoint: CGPoint?) async throws -> ParsedIntent {
        struct Payload: Encodable {
            let prompt: String
            let video_duration: Double
            let current_position: Double
            let tap_x: Double?
            let tap_y: Double?
        }
        let body = Payload(
            prompt: prompt,
            video_duration: duration,
            current_position: position,
            tap_x: tapPoint.map { Double($0.x) },
            tap_y: tapPoint.map { Double($0.y) }
        )
        return try await requestJSON("/v1/intent/parse", method: "POST", body: body, authorized: true)
    }

    func quoteJob(start: Double, end: Double, metadata: VideoMetadata, tier: ExportResolutionTier) async throws -> JobQuote {
        struct Payload: Encodable {
            let start: Double
            let end: Double
            let width: Int
            let height: Int
            let fps: Double
            let resolution_tier: String
        }
        let body = Payload(
            start: start,
            end: end,
            width: metadata.width,
            height: metadata.height,
            fps: metadata.nominalFrameRate,
            resolution_tier: tier.rawValue
        )
        return try await requestJSON("/v1/jobs/quote", method: "POST", body: body, authorized: true)
    }

    func presignUpload(filename: String = "clip.mp4") async throws -> PresignUploadResponse {
        struct Payload: Encodable {
            let filename: String
            let content_type: String
        }
        return try await requestJSON(
            "/v1/storage/presign-upload",
            method: "POST",
            body: Payload(filename: filename, content_type: "video/mp4"),
            authorized: true
        )
    }

    func uploadFile(fileURL: URL, to uploadURLString: String) async throws {
        guard let url = URL(string: uploadURLString) else {
            throw RepairError.message("上传地址无效。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        let data = try Data(contentsOf: fileURL)
        let (respData, resp) = try await session.upload(for: request, from: data)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(data: respData, encoding: .utf8) ?? ""
            throw RepairError.message("片段上传失败：\(msg)")
        }
    }

    func createJob(
        objectKey: String,
        start: Double,
        end: Double,
        target: String,
        metadata: VideoMetadata,
        tier: ExportResolutionTier,
        tapPoint: CGPoint?
    ) async throws -> CloudJob {
        struct Payload: Encodable {
            let object_key: String
            let start: Double
            let end: Double
            let target: String
            let width: Int
            let height: Int
            let fps: Double
            let resolution_tier: String
            let tap_x: Double?
            let tap_y: Double?
        }
        let body = Payload(
            object_key: objectKey,
            start: start,
            end: end,
            target: target,
            width: metadata.width,
            height: metadata.height,
            fps: metadata.nominalFrameRate,
            resolution_tier: tier.rawValue,
            tap_x: tapPoint.map { Double($0.x) },
            tap_y: tapPoint.map { Double($0.y) }
        )
        return try await requestJSON("/v1/jobs", method: "POST", body: body, authorized: true)
    }

    func getJob(id: String) async throws -> CloudJob {
        try await requestJSON("/v1/jobs/\(id)", method: "GET", body: Optional<String>.none, authorized: true)
    }

    func downloadResult(from resultURLString: String) async throws -> URL {
        guard let url = URL(string: resultURLString) else {
            throw RepairError.message("云端结果下载地址无效。")
        }
        let (tempURL, resp) = try await session.download(from: url)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw RepairError.message("下载云端修复视频失败。")
        }
        let dst = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloud-\(UUID().uuidString)")
            .appendingPathExtension("mp4")
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.moveItem(at: tempURL, to: dst)
        return dst
    }

    func verifyIAP(signedTransactionInfo: String) async throws -> UserWallet {
        struct Payload: Encodable { let signed_transaction_info: String }
        return try await requestJSON("/v1/iap/verify", method: "POST", body: Payload(signed_transaction_info: signedTransactionInfo), authorized: true)
    }

    private func requestJSON<Body: Encodable, Output: Decodable>(
        _ path: String,
        method: String,
        body: Body?,
        authorized: Bool
    ) async throws -> Output {
        var req = URLRequest(url: try endpoint(path))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if authorized {
            let tok = try await ensureToken()
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw RepairError.message("网络响应异常。")
        }
        if http.statusCode == 401 && authorized {
            accessToken = nil
            let refreshed = try await ensureToken()
            req.setValue("Bearer \(refreshed)", forHTTPHeaderField: "Authorization")
            let (retryData, retryResp) = try await session.data(for: req)
            guard let retryHttp = retryResp as? HTTPURLResponse, (200...299).contains(retryHttp.statusCode) else {
                throw Self.extractError(from: retryData, statusCode: (retryResp as? HTTPURLResponse)?.statusCode ?? 500)
            }
            return try JSONDecoder().decode(Output.self, from: retryData)
        }
        guard (200...299).contains(http.statusCode) else {
            throw Self.extractError(from: data, statusCode: http.statusCode)
        }
        return try JSONDecoder().decode(Output.self, from: data)
    }

    private static func extractError(from data: Data, statusCode: Int) -> RepairError {
        struct DetailError: Decodable { let detail: String? }
        if let parsed = try? JSONDecoder().decode(DetailError.self, from: data), let detail = parsed.detail {
            return .message(detail)
        }
        return .message("请求失败（HTTP \(statusCode)）")
    }
}
