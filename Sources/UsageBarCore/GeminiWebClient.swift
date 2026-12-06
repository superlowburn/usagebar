import Foundation

public enum GeminiWebClient {
    public static let usagePage = URL(string: "https://gemini.google.com/usage")!
    public static let missingSession = "Connect Gemini in Settings"
    static let expiredSession = "Gemini session expired. Update it in Settings."
    static let rotateCookiesURL = URL(string: "https://accounts.google.com/RotateCookies")!
    private static let rotateCookiesBody = Data(#"[000,"-0000000000000000000"]"#.utf8)
    private static let proactiveRotateInterval: TimeInterval = 8 * 60
    private static let rotationLock = NSLock()
    private static var lastProactiveRotation: Date = .distantPast

    // Google's web usage query provides the same quota windows as the Usage Limits page.
    private static let endpoint: URL = {
        var url = URLComponents(url: usagePage, resolvingAgainstBaseURL: false)!
        url.path = "/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
        url.queryItems = [
            URLQueryItem(name: "query_signature", value: "2/dWbCvkVB0X16r9NPnxifeOAAqdCqMf0xeWvau9yPy7g="),
            URLQueryItem(name: "variables", value: #"{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]}}"#)
        ]
        return url.url!
    }()

    public static func sessionCookies(from text: String) -> String? {
        var header = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if header.hasPrefix("curl ") {
            guard let copied = cookieHeader(fromCopiedRequest: header) else { return nil }
            header = copied
        }
        guard !header.contains(where: \.isNewline) else { return nil }
        if header.lowercased().hasPrefix("cookie:") { header.removeFirst("cookie:".count) }

        let pairs = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let cookies = ["__Secure-1PSID=", "__Secure-1PSIDTS="].compactMap { prefix in
            pairs.first { pair in
                pair.hasPrefix(prefix) && pair.count > prefix.count
                    && pair.utf8.allSatisfy { (33...126).contains($0) }
            }
        }
        guard cookies.first?.hasPrefix("__Secure-1PSID=") == true else { return nil }
        return cookies.joined(separator: "; ")
    }

    static func primarySessionCookie(from cookieHeader: String) -> String? {
        guard let normalized = sessionCookies(from: cookieHeader) else { return nil }
        return normalized
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("__Secure-1PSID=") }
    }

    static func mergingPSIDTS(_ newValue: String, into cookieHeader: String) -> String? {
        guard let primary = primarySessionCookie(from: cookieHeader) else { return nil }
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return sessionCookies(from: "\(primary); __Secure-1PSIDTS=\(trimmed)")
    }

    static func extractPSIDTS(from response: HTTPURLResponse, url: URL) -> String? {
        var headers: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            if let ks = k as? String, let vs = v as? String {
                headers[ks] = vs
            }
        }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        if let found = parsed.first(where: { $0.name == "__Secure-1PSIDTS" }), !found.value.isEmpty {
            return found.value
        }
        // Fallback for non-standard Set-Cookie casing/formatting.
        guard let rawSetCookie = headers.first(where: { $0.key.lowercased() == "set-cookie" })?.value else {
            return nil
        }
        let pattern = #"__Secure-1PSIDTS=([^;,\s]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: rawSetCookie, range: NSRange(rawSetCookie.startIndex..., in: rawSetCookie)),
              let range = Range(match.range(at: 1), in: rawSetCookie) else {
            return nil
        }
        let value = String(rawSetCookie[range])
        return value.isEmpty ? nil : value
    }

    private static func cookieHeader(fromCopiedRequest request: String) -> String? {
        let expected = #"^curl\s+['"]https://gemini\.google\.com/_/BardChatUi/data/batchexecute\?"#
        guard request.range(of: expected, options: .regularExpression) != nil else { return nil }
        let option = try! NSRegularExpression(pattern: #"\s(-b|--cookie|-H|--header)\s+(['"])([^\r\n]*?)\2"#)
        for match in option.matches(in: request, range: NSRange(request.startIndex..., in: request)) {
            guard let flag = Range(match.range(at: 1), in: request),
                  let argument = Range(match.range(at: 3), in: request) else { continue }
            let value = String(request[argument])
            if ["-b", "--cookie"].contains(request[flag]) || value.lowercased().hasPrefix("cookie:") {
                return value
            }
        }
        return nil
    }

    struct QueryAttempt: Sendable {
        let quota: PlanQuota
        let needsRotation: Bool
        let updatedCookies: String?
    }

    public static func fetch(
        cookieHeader: String?,
        onCookiesUpdated: (@Sendable (String) -> Void)? = { _ = ProviderKeys.save($0, for: .gemini) }
    ) async -> PlanQuota {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return await fetch(
            cookieHeader: cookieHeader,
            onCookiesUpdated: onCookiesUpdated,
            execute: { cookies in
                await executeUsageQuery(cookies: cookies, session: session)
            },
            rotate: { cookies in
                await rotateCookies(cookies: cookies, session: session)
            }
        )
    }

    static func fetch(
        cookieHeader: String?,
        onCookiesUpdated: (@Sendable (String) -> Void)?,
        execute: @Sendable (String) async -> QueryAttempt,
        rotate: @Sendable (String) async -> String?
    ) async -> PlanQuota {
        guard let cookieHeader, let cookies = sessionCookies(from: cookieHeader) else {
            return unavailable(missingSession)
        }

        let first = await execute(cookies)
        if let updated = first.updatedCookies, updated != cookies {
            onCookiesUpdated?(updated)
        }
        guard first.needsRotation else {
            // Proactively rotate __Secure-1PSIDTS before Google expires the short-lived cookie.
            if first.quota.hasWindows && shouldProactivelyRotate() {
                let current = first.updatedCookies ?? cookies
                if let rotated = await rotate(current), rotated != current {
                    onCookiesUpdated?(rotated)
                }
                markProactivelyRotated()
            }
            return first.quota
        }

        let currentCookies = first.updatedCookies ?? cookies
        guard let rotated = await rotate(currentCookies) else {
            return first.quota
        }
        markProactivelyRotated()
        if rotated != currentCookies {
            onCookiesUpdated?(rotated)
        }

        let retried = await execute(rotated)
        if let updated = retried.updatedCookies, updated != rotated {
            onCookiesUpdated?(updated)
        }
        return retried.quota
    }

    private static func shouldProactivelyRotate() -> Bool {
        rotationLock.lock()
        defer { rotationLock.unlock() }
        return Date().timeIntervalSince(lastProactiveRotation) >= proactiveRotateInterval
    }

    private static func markProactivelyRotated() {
        rotationLock.lock()
        lastProactiveRotation = Date()
        rotationLock.unlock()
    }

    private static func executeUsageQuery(cookies: String, session: URLSession) async -> QueryAttempt {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(cookies, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(usagePage.absoluteString, forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return QueryAttempt(quota: unavailable("Could not read Gemini usage limits"), needsRotation: false, updatedCookies: nil)
            }
            let updatedCookies = extractPSIDTS(from: http, url: endpoint)
                .flatMap { mergingPSIDTS($0, into: cookies) }
            switch http.statusCode {
            case 200:
                let quota = parse(data)
                let expired = !quota.hasWindows && quota.error == expiredSession
                return QueryAttempt(quota: quota, needsRotation: expired, updatedCookies: updatedCookies)
            case 300..<400, 401, 403:
                return QueryAttempt(quota: unavailable(expiredSession), needsRotation: true, updatedCookies: updatedCookies)
            default:
                return QueryAttempt(quota: unavailable("Gemini usage limits returned HTTP \(http.statusCode)"), needsRotation: false, updatedCookies: updatedCookies)
            }
        } catch {
            return QueryAttempt(quota: unavailable("Could not reach Gemini usage limits"), needsRotation: false, updatedCookies: nil)
        }
    }

    private static func rotateCookies(cookies: String, session: URLSession) async -> String? {
        var cookieVariants = [cookies]
        if let primaryOnly = primarySessionCookie(from: cookies), primaryOnly != cookies {
            cookieVariants.append(primaryOnly)
        }

        for candidateCookie in cookieVariants {
            var request = URLRequest(url: rotateCookiesURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.httpMethod = "POST"
            request.httpBody = rotateCookiesBody
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("*/*", forHTTPHeaderField: "Accept")
            request.setValue("https://accounts.google.com", forHTTPHeaderField: "Origin")
            request.setValue("https://accounts.google.com/", forHTTPHeaderField: "Referer")
            request.setValue(candidateCookie, forHTTPHeaderField: "Cookie")

            guard let (_, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  let freshTS = extractPSIDTS(from: http, url: rotateCookiesURL),
                  let merged = mergingPSIDTS(freshTS, into: cookies) else {
                continue
            }
            return merged
        }
        return nil
    }

    static func parse(_ data: Data) -> PlanQuota {
        var body = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("<") { return unavailable(expiredSession) }
        if body.hasPrefix(")]}'") { body.removeFirst(4) }

        struct Result: Decodable {
            struct QueryError: Decodable {
                struct Extensions: Decodable {
                    struct Status: Decodable { let code: Int? }
                    let status: Status?
                }
                let path: [String]?
                let extensions: Extensions?

                var usagePermissionDenied: Bool {
                    guard let code = extensions?.status?.code else { return false }
                    return path?.last == "getUsageInfo" && (code == 7 || code == 16)
                }
            }
            struct Viewer: Decodable {
                struct RPCs: Decodable {
                    struct Usage: Decodable {
                        struct Pool: Decodable {
                            struct GXU: Decodable { let windowRefreshesAt: String? }
                            let poolType: String?
                            let percentageUsed: Double?
                            let gxu: GXU?
                        }
                        let pools: [Pool]?
                    }
                    let getUsageInfo: Usage?
                }
                let rpcs: RPCs?
            }
            struct Payload: Decodable {
                let viewer: Viewer?
                let hasViewer: Bool

                enum CodingKeys: String, CodingKey { case viewer }

                init(from decoder: Decoder) throws {
                    let fields = try decoder.container(keyedBy: CodingKeys.self)
                    hasViewer = fields.contains(.viewer)
                    viewer = try fields.decodeIfPresent(Viewer.self, forKey: .viewer)
                }
            }
            let data: Payload?
            let errors: [QueryError]?
        }
        // Decode only the viewer field: the batch may also carry unrelated data.
        guard let payload = try? JSONDecoder().decode([Result].self, from: Data(body.utf8)),
              let result = payload.first(where: { $0.data?.hasViewer == true }) else {
            return unavailable("Gemini usage response changed")
        }
        guard let viewer = result.data?.viewer else { return unavailable(expiredSession) }
        guard let pools = viewer.rpcs?.getUsageInfo?.pools else {
            if result.errors?.contains(where: \.usagePermissionDenied) == true {
                return unavailable(expiredSession)
            }
            return unavailable("Gemini usage response changed")
        }
        let windows = [("GXU_FIVE_HOURLY", "5-hour", 5 * 3600), ("GXU_WEEKLY", "Weekly", 7 * 86400)]
            .compactMap { id, label, seconds -> QuotaWindow? in
                guard let pool = pools.first(where: { $0.poolType == id }),
                      let fraction = pool.percentageUsed, fraction >= 0 else { return nil }
                return QuotaWindow(
                    id: id, label: label, usedPercent: min(1, fraction) * 100, windowSeconds: seconds,
                    resetsAt: pool.gxu?.windowRefreshesAt.flatMap(ISOClock.date(from:))
                )
            }
        guard !windows.isEmpty else { return unavailable("This Google account reports no Gemini usage limits") }
        return PlanQuota(provider: .gemini, planName: nil, windows: windows, source: .live)
    }

    private static func unavailable(_ message: String) -> PlanQuota {
        PlanQuota(provider: .gemini, planName: nil, windows: [], source: .unavailable, error: message)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
