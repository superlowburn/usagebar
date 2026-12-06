import Foundation

public struct GeminiOAuthCredentials: Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var clientID: String?
    public var clientSecret: String?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        clientID: String? = nil,
        clientSecret: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.clientID = clientID
        self.clientSecret = clientSecret
    }
}

public enum GeminiOAuthAuth {
    public static var fileURL: URL {
        if let override = ProcessInfo.processInfo.environment["USAGEBAR_GEMINI_OAUTH_PATH"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return Paths.home.appendingPathComponent(".gemini/oauth_creds.json")
    }

    public static func hasCredentials(at url: URL = fileURL) -> Bool {
        load(from: url) != nil
    }

    public static func load(from url: URL = fileURL) -> (credentials: GeminiOAuthCredentials, raw: [String: Any])? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = object["access_token"] as? String, !access.isEmpty else {
            return nil
        }
        var expiresAt: Date?
        if let rawExpiry = object["expiry_date"] as? Double {
            expiresAt = Date(timeIntervalSince1970: rawExpiry > 1e12 ? rawExpiry / 1000 : rawExpiry)
        } else if let rawExpiry = object["expiry_date"] as? Int {
            let value = Double(rawExpiry)
            expiresAt = Date(timeIntervalSince1970: value > 1e12 ? value / 1000 : value)
        }
        let creds = GeminiOAuthCredentials(
            accessToken: access,
            refreshToken: object["refresh_token"] as? String,
            expiresAt: expiresAt,
            clientID: object["client_id"] as? String,
            clientSecret: object["client_secret"] as? String
        )
        return (creds, object)
    }

    @discardableResult
    public static func save(_ object: [String: Any], to url: URL = fileURL) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted]) else {
            return false
        }
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }
}

public enum GeminiOAuthClient {
    static let loadCodeAssistURL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!
    static let retrieveQuotaURL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!
    static let tokenRefreshURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let missingCredentials = "Sign in to Gemini CLI (`gemini`) to use OAuth quota"
    static let expiredCredentials = "Gemini CLI token expired — run `gemini` once to refresh"

    public static func fetch(credentialsURL: URL = GeminiOAuthAuth.fileURL) async -> PlanQuota {
        guard var loaded = GeminiOAuthAuth.load(from: credentialsURL) else {
            return unavailable(missingCredentials)
        }

        let isStale = loaded.credentials.expiresAt.map { $0 < Date().addingTimeInterval(60) } ?? false
        if isStale {
            if let refreshed = await refreshIfPossible(loaded, credentialsURL: credentialsURL) {
                loaded = refreshed
            } else {
                return unavailable(expiredCredentials)
            }
        }

        var outcome = await fetchLive(accessToken: loaded.credentials.accessToken)
        if outcome.unauthorized {
            if let refreshed = await refreshIfPossible(loaded, credentialsURL: credentialsURL) {
                loaded = refreshed
                outcome = await fetchLive(accessToken: loaded.credentials.accessToken)
            } else {
                return unavailable(expiredCredentials)
            }
        }
        return outcome.quota
    }

    private struct FetchOutcome {
        let quota: PlanQuota
        let unauthorized: Bool
    }

    private static func fetchLive(accessToken: String) async -> FetchOutcome {
        let assistBody = Data(#"{"metadata":{"ideType":"IDE_UNSPECIFIED","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}"#.utf8)
        let (assistData, assistResp) = await postJSON(url: loadCodeAssistURL, token: accessToken, body: assistBody)
        let assistStatus = (assistResp as? HTTPURLResponse)?.statusCode ?? 0
        if assistStatus == 401 {
            return FetchOutcome(quota: unavailable(expiredCredentials), unauthorized: true)
        }
        if assistStatus == 403 {
            return FetchOutcome(quota: unavailable("Gemini CLI account is not licensed for Code Assist quota"), unauthorized: false)
        }

        let assistInfo = assistStatus == 200 ? parseLoadCodeAssist(assistData) : LoadCodeAssistInfo(projectID: nil, planName: nil, ineligibleReason: nil)
        if assistInfo.projectID == nil, let ineligible = assistInfo.ineligibleReason {
            return FetchOutcome(quota: unavailable(ineligible), unauthorized: false)
        }
        let quotaPayload: Data
        if let projectID = assistInfo.projectID,
           let encoded = try? JSONSerialization.data(withJSONObject: ["project": projectID]) {
            quotaPayload = encoded
        } else {
            quotaPayload = Data("{}".utf8)
        }

        let (quotaData, quotaResp) = await postJSON(url: retrieveQuotaURL, token: accessToken, body: quotaPayload)
        guard let status = (quotaResp as? HTTPURLResponse)?.statusCode else {
            return FetchOutcome(quota: unavailable("Could not reach Gemini Code Assist quota"), unauthorized: false)
        }
        if status == 401 {
            return FetchOutcome(quota: unavailable(expiredCredentials), unauthorized: true)
        }
        if status == 403 {
            return FetchOutcome(quota: unavailable("Gemini CLI quota requires an enterprise Code Assist license"), unauthorized: false)
        }
        if status == 429 {
            return FetchOutcome(quota: unavailable("Rate limited by Gemini quota endpoint (HTTP 429)"), unauthorized: false)
        }
        guard status == 200 else {
            return FetchOutcome(quota: unavailable("Gemini CLI quota returned HTTP \(status)"), unauthorized: false)
        }
        return FetchOutcome(quota: parseQuota(quotaData, planName: assistInfo.planName), unauthorized: false)
    }

    struct LoadCodeAssistInfo: Sendable {
        let projectID: String?
        let planName: String?
        let ineligibleReason: String?
    }

    static func parseLoadCodeAssist(_ data: Data) -> LoadCodeAssistInfo {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return LoadCodeAssistInfo(projectID: nil, planName: nil, ineligibleReason: nil)
        }
        var projectID: String?
        if let id = obj["cloudaicompanionProject"] as? String, !id.isEmpty {
            projectID = id
        } else if let proj = obj["cloudaicompanionProject"] as? [String: Any],
                  let id = proj["id"] as? String, !id.isEmpty {
            projectID = id
        }

        var planName: String?
        if let tier = obj["currentTier"] as? [String: Any] {
            let raw = (tier["name"] as? String) ?? (tier["id"] as? String)
            if let raw, !raw.isEmpty {
                planName = normalizeTierName(raw)
            }
        }

        var ineligibleReason: String?
        if let ineligible = obj["ineligibleTiers"] as? [[String: Any]] {
            if ineligible.contains(where: { ($0["reasonCode"] as? String) == "UNSUPPORTED_CLIENT" }) {
                ineligibleReason = "Gemini CLI individual sign-in was retired by Google (enterprise Code Assist only)"
            } else if let message = ineligible.first?["reasonMessage"] as? String, !message.isEmpty {
                ineligibleReason = message
            }
        }
        return LoadCodeAssistInfo(projectID: projectID, planName: planName, ineligibleReason: ineligibleReason)
    }

    static func normalizeTierName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("ultra") { return "ULTRA" }
        if lower.contains("pro") { return "PRO" }
        if lower.contains("standard") { return "STANDARD" }
        if lower.contains("enterprise") { return "ENTERPRISE" }
        if lower.contains("free") || lower.contains("legacy") { return "CLI" }
        return raw.uppercased()
    }

    static func parseQuota(_ data: Data, planName: String?) -> PlanQuota {
        struct Response: Decodable {
            struct Bucket: Decodable {
                let modelId: String?
                let tokenType: String?
                let remainingFraction: Double?
                let resetTime: String?
            }
            let buckets: [Bucket]?
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let buckets = decoded.buckets else {
            return unavailable("Gemini CLI quota response changed")
        }

        let valid = buckets.filter { bucket in
            guard let fraction = bucket.remainingFraction, fraction >= 0 else { return false }
            guard let modelId = bucket.modelId, !modelId.isEmpty else { return false }
            return true
        }
        guard !valid.isEmpty else {
            return unavailable("This Google account reports no Gemini CLI quota windows")
        }

        // Group into Pro / Flash / Ultra families (keeping the tightest bucket per family).
        struct GroupSpec {
            let id: String
            let label: String
            let matches: (String) -> Bool
        }
        let groups: [GroupSpec] = [
            GroupSpec(id: "cli_ultra", label: "Ultra", matches: { $0.lowercased().contains("ultra") }),
            GroupSpec(id: "cli_pro", label: "Pro", matches: { $0.lowercased().contains("pro") }),
            GroupSpec(id: "cli_flash", label: "Flash", matches: { $0.lowercased().contains("flash") })
        ]

        var windows: [QuotaWindow] = []
        for group in groups {
            let matching = valid.filter { group.matches($0.modelId ?? "") }
            guard let tightest = matching.min(by: { ($0.remainingFraction ?? 1) < ($1.remainingFraction ?? 1) }),
                  let fraction = tightest.remainingFraction else { continue }
            let clamped = max(0, min(1, fraction))
            windows.append(QuotaWindow(
                id: group.id,
                label: group.label,
                usedPercent: (1 - clamped) * 100,
                windowSeconds: 24 * 3600,
                resetsAt: tightest.resetTime.flatMap(ISOClock.date(from:))
            ))
        }

        // Fallback if Google introduces model IDs outside Ultra/Pro/Flash.
        if windows.isEmpty {
            var seen: Set<String> = []
            for bucket in valid {
                guard let modelId = bucket.modelId, !seen.contains(modelId),
                      let fraction = bucket.remainingFraction else { continue }
                seen.insert(modelId)
                let clamped = max(0, min(1, fraction))
                windows.append(QuotaWindow(
                    id: "cli_\(modelId)",
                    label: modelId,
                    usedPercent: (1 - clamped) * 100,
                    windowSeconds: 24 * 3600,
                    resetsAt: bucket.resetTime.flatMap(ISOClock.date(from:))
                ))
            }
        }

        return PlanQuota(
            provider: .gemini,
            planName: planName ?? "CLI",
            windows: windows,
            source: .live
        )
    }

    private static func refreshIfPossible(
        _ loaded: (credentials: GeminiOAuthCredentials, raw: [String: Any]),
        credentialsURL: URL
    ) async -> (credentials: GeminiOAuthCredentials, raw: [String: Any])? {
        guard let refreshToken = loaded.credentials.refreshToken, !refreshToken.isEmpty,
              let clientID = loaded.credentials.clientID, !clientID.isEmpty,
              let clientSecret = loaded.credentials.clientSecret, !clientSecret.isEmpty else {
            return nil
        }
        var request = URLRequest(url: tokenRefreshURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        request.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        guard let (data, response) = try? await HTTP.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = json["access_token"] as? String, !newAccess.isEmpty else {
            return nil
        }

        let expiresIn = (json["expires_in"] as? Double) ?? 3600
        let newExpiry = Date().addingTimeInterval(expiresIn)
        var raw = loaded.raw
        raw["access_token"] = newAccess
        raw["expiry_date"] = Int(newExpiry.timeIntervalSince1970 * 1000)
        if let newRefresh = json["refresh_token"] as? String, !newRefresh.isEmpty {
            raw["refresh_token"] = newRefresh
        }
        GeminiOAuthAuth.save(raw, to: credentialsURL)

        var creds = loaded.credentials
        creds.accessToken = newAccess
        creds.expiresAt = newExpiry
        if let newRefresh = json["refresh_token"] as? String, !newRefresh.isEmpty {
            creds.refreshToken = newRefresh
        }
        return (creds, raw)
    }

    private static func postJSON(url: URL, token: String, body: Data) async -> (Data, URLResponse?) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            let (data, response) = try await HTTP.session.data(for: request)
            return (data, response)
        } catch {
            return (Data(), nil)
        }
    }

    private static func unavailable(_ message: String) -> PlanQuota {
        PlanQuota(provider: .gemini, planName: nil, windows: [], source: .unavailable, error: message)
    }
}

/// Fetches Gemini quota from both the optional Gemini CLI OAuth sign-in
/// (`~/.gemini/oauth_creds.json`) and the optional Gemini website session
/// (`UsageBar-gemini` Keychain item with automatic `__Secure-1PSIDTS` rotation).
public enum GeminiQuotaClient {
    public static func fetch(
        cookieHeader: String?,
        oauthURL: URL = GeminiOAuthAuth.fileURL,
        onCookiesUpdated: (@Sendable (String) -> Void)? = { _ = ProviderKeys.save($0, for: .gemini) }
    ) async -> PlanQuota {
        let hasWeb = cookieHeader.flatMap(GeminiWebClient.sessionCookies(from:)) != nil
        let hasOAuth = GeminiOAuthAuth.hasCredentials(at: oauthURL)

        guard hasWeb || hasOAuth else {
            return PlanQuota(
                provider: .gemini,
                planName: nil,
                windows: [],
                source: .unavailable,
                error: GeminiWebClient.missingSession
            )
        }

        async let webQuota: PlanQuota? = hasWeb
            ? GeminiWebClient.fetch(cookieHeader: cookieHeader, onCookiesUpdated: onCookiesUpdated)
            : nil
        async let oauthQuota: PlanQuota? = hasOAuth
            ? GeminiOAuthClient.fetch(credentialsURL: oauthURL)
            : nil

        return combine(web: await webQuota, oauth: await oauthQuota)
    }

    static func combine(web: PlanQuota?, oauth: PlanQuota?) -> PlanQuota {
        let webLive = web?.hasWindows == true ? web : nil
        let oauthLive = oauth?.hasWindows == true ? oauth : nil

        if let webLive, let oauthLive {
            let cliWindows = oauthLive.windows.map { window in
                QuotaWindow(
                    id: window.id,
                    label: "CLI \(window.label)",
                    usedPercent: window.usedPercent,
                    windowSeconds: window.windowSeconds,
                    resetsAt: window.resetsAt,
                    remaining: window.remaining,
                    limit: window.limit
                )
            }
            return PlanQuota(
                provider: .gemini,
                planName: oauthLive.planName ?? webLive.planName,
                windows: webLive.windows + cliWindows,
                fetchedAt: max(webLive.fetchedAt, oauthLive.fetchedAt),
                source: .live
            )
        }
        if let oauthLive { return oauthLive }
        if let webLive { return webLive }

        if let webError = web?.error, !webError.isEmpty {
            return PlanQuota(provider: .gemini, planName: nil, windows: [], source: .unavailable, error: webError)
        }
        if let oauthError = oauth?.error, !oauthError.isEmpty {
            return PlanQuota(provider: .gemini, planName: nil, windows: [], source: .unavailable, error: oauthError)
        }
        return PlanQuota(provider: .gemini, planName: nil, windows: [], source: .unavailable, error: GeminiWebClient.missingSession)
    }
}
