import Foundation

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = [
            "Accept": "application/json",
            "User-Agent": "UsageBar/1.0 (macOS)"
        ]
        return URLSession(configuration: config)
    }()

    static func failureReason(_ response: URLResponse?, _ data: Data) -> String {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = Redaction.snippet(data)
        return body.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(body)"
    }
}

public enum ClaudeQuotaClient {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let tokenURL = URL(string: "https://console.anthropic.com/v1/oauth/token")!
    static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    public static func fetch() async -> PlanQuota {
        var loaded: (credentials: ClaudeCredentials, storage: ClaudeAuthStorage, raw: [String: Any])
        switch ClaudeAuth.loadResult() {
        case .loaded(let credentials, let storage, let raw):
            loaded = (credentials, storage, raw)
        case .keychainDenied:
            return PlanQuota(
                provider: .claude,
                planName: nil,
                windows: [],
                source: .unavailable,
                error: "Keychain denied access to Claude Code — click Retry or sign in again"
            )
        case .missing:
            return PlanQuota(
                provider: .claude,
                planName: nil,
                windows: [],
                source: .unavailable,
                error: "Claude Code not signed in — open Claude Code once"
            )
        }
        var refreshedNote: String?

        let stale = loaded.credentials.expiresAt.map { $0 < Date().addingTimeInterval(60) } ?? false
        if stale {
            switch await refresh(loaded) {
            case .success(let updated):
                loaded = updated
                refreshedNote = "token refreshed"
            case .failure(let message):
                return PlanQuota(
                    provider: .claude,
                    planName: loaded.credentials.subscriptionType,
                    windows: [],
                    source: .unavailable,
                    error: "Re-connect: open Claude Code (\(message))"
                )
            }
        }

        var (data, response) = await get(loaded.credentials.accessToken)
        var status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 {
            switch await refresh(loaded) {
            case .success(let updated):
                loaded = updated
                refreshedNote = "token refreshed"
                (data, response) = await get(loaded.credentials.accessToken)
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            case .failure(let message):
                return PlanQuota(
                    provider: .claude,
                    planName: loaded.credentials.subscriptionType,
                    windows: [],
                    source: .unavailable,
                    error: "Re-connect: open Claude Code (\(message))"
                )
            }
        }

        guard status == 200 else {
            return PlanQuota(
                provider: .claude,
                planName: loaded.credentials.subscriptionType,
                windows: [],
                source: .unavailable,
                error: reason(for: status, response: response, data: data)
            )
        }

        let parsed = QuotaParsing.claudeUsage(data)
        return PlanQuota(
            provider: .claude,
            planName: loaded.credentials.subscriptionType?.uppercased()
                ?? loaded.credentials.rateLimitTier,
            windows: parsed.windows,
            source: .live,
            error: parsed.windows.isEmpty ? "plan reports no active usage windows" : refreshedNote
        )
    }

    static func reason(for status: Int, response: URLResponse?, data: Data) -> String {
        if status == 429 {
            return "Rate limited by the usage endpoint (HTTP 429)"
        }
        return "usage endpoint rejected us — \(HTTP.failureReason(response, data))"
    }

    static func get(_ token: String) async -> (Data, URLResponse?) {
        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("claude-cli/2.0.0 (external, cli)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await HTTP.session.data(for: request)
            return (data, response)
        } catch {
            return (Data(), nil)
        }
    }

    enum RefreshOutcome {
        case success((credentials: ClaudeCredentials, storage: ClaudeAuthStorage, raw: [String: Any]))
        case failure(String)
    }

    static func refresh(_ loaded: (credentials: ClaudeCredentials, storage: ClaudeAuthStorage, raw: [String: Any])) async -> RefreshOutcome {
        guard let refreshToken = loaded.credentials.refreshToken, !refreshToken.isEmpty else {
            return .failure("no refresh token stored")
        }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientID
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await HTTP.session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = object["access_token"] as? String else {
                return .failure("refresh failed — \(HTTP.failureReason(response, data))")
            }
            let newRefresh = object["refresh_token"] as? String
            let expiresIn = object["expires_in"] as? Double
            let updated = ClaudeAuth.withRefreshedTokens(
                raw: loaded.raw,
                accessToken: access,
                refreshToken: newRefresh,
                expiresIn: expiresIn
            )
            guard ClaudeAuth.save(updated, to: loaded.storage) else {
                let target: String
                switch loaded.storage {
                case .keychain: target = "Keychain"
                case .file: target = "credentials file"
                }
                return .failure("refreshed token could not be written to \(target)")
            }
            let credentials = ClaudeCredentials(
                accessToken: access,
                refreshToken: newRefresh ?? loaded.credentials.refreshToken,
                expiresAt: expiresIn.map { Date().addingTimeInterval($0) },
                subscriptionType: loaded.credentials.subscriptionType,
                rateLimitTier: loaded.credentials.rateLimitTier
            )
            return .success((credentials, loaded.storage, updated))
        } catch {
            return .failure("refresh request failed")
        }
    }
}

public enum CodexQuotaClient {
    static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    static let tokenURL = URL(string: "https://auth.openai.com/oauth/token")!
    static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"

    public static func fetch(fallback: QuotaReading?) async -> PlanQuota {
        guard var loaded = CodexAuth.load() else {
            if let fallback {
                return QuotaParsing.codexFallback(from: fallback)
            }
            return PlanQuota(
                provider: .codex,
                planName: nil,
                windows: [],
                source: .unavailable,
                error: "No ~/.codex/auth.json — run `codex login`"
            )
        }

        var (data, response) = await get(loaded.credentials)
        var status = (response as? HTTPURLResponse)?.statusCode ?? 0

        if status == 401 {
            if case .success(let updated) = await refresh(loaded) {
                loaded = updated
                (data, response) = await get(loaded.credentials)
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            } else {
                return fallbackOrError(fallback, error: "Codex token expired — run `codex login`")
            }
        }

        guard status == 200 else {
            let message = status == 429
                ? "Rate limited by the usage endpoint (HTTP 429)"
                : "Codex usage endpoint rejected us — \(HTTP.failureReason(response, data))"
            return fallbackOrError(fallback, error: message)
        }

        let parsed = QuotaParsing.codexUsage(data)
        if parsed.windows.isEmpty {
            return fallbackOrError(fallback, error: parsed.error ?? "no utilisation windows in response")
        }
        return PlanQuota(
            provider: .codex,
            planName: parsed.plan,
            windows: parsed.windows,
            source: .live,
            error: parsed.error
        )
    }

    static func fallbackOrError(_ fallback: QuotaReading?, error: String) -> PlanQuota {
        if let fallback {
            var quota = QuotaParsing.codexFallback(from: fallback)
            quota.error = error
            return quota
        }
        return PlanQuota(provider: .codex, planName: nil, windows: [], source: .unavailable, error: error)
    }

    static func get(_ credentials: CodexCredentials) async -> (Data, URLResponse?) {
        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("codex_cli_rs/0.167.0", forHTTPHeaderField: "User-Agent")
        if let account = credentials.accountId, !account.isEmpty {
            request.setValue(account, forHTTPHeaderField: "chatgpt-account-id")
        }
        do {
            let (data, response) = try await HTTP.session.data(for: request)
            return (data, response)
        } catch {
            return (Data(), nil)
        }
    }

    enum RefreshOutcome {
        case success((credentials: CodexCredentials, raw: [String: Any]))
        case failure
    }

    static func refresh(_ loaded: (credentials: CodexCredentials, raw: [String: Any])) async -> RefreshOutcome {
        guard let refreshToken = loaded.credentials.refreshToken, !refreshToken.isEmpty else {
            return .failure
        }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "client_id": clientID,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "scope": "openid profile email"
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await HTTP.session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = object["access_token"] as? String else { return .failure }

            var raw = loaded.raw
            var tokens = (raw["tokens"] as? [String: Any]) ?? [:]
            tokens["access_token"] = access
            if let newRefresh = object["refresh_token"] as? String {
                tokens["refresh_token"] = newRefresh
            }
            if let idToken = object["id_token"] as? String {
                tokens["id_token"] = idToken
            }
            raw["tokens"] = tokens
            raw["last_refresh"] = ISO8601DateFormatter().string(from: Date())
            guard CodexAuth.save(raw) else { return .failure }

            let credentials = CodexCredentials(
                accessToken: access,
                accountId: loaded.credentials.accountId,
                refreshToken: (tokens["refresh_token"] as? String)
            )
            return .success((credentials, raw))
        } catch {
            return .failure
        }
    }
}
