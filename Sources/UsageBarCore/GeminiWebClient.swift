import Foundation

public enum GeminiWebClient {
    public static let usagePage = URL(string: "https://gemini.google.com/usage")!
    public static let missingSession = "Connect Gemini in Settings"
    static let expiredSession = "Gemini session expired. Update it in Settings."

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

    public static func fetch(cookieHeader: String?) async -> PlanQuota {
        guard let cookieHeader, let cookies = sessionCookies(from: cookieHeader) else {
            return unavailable(missingSession)
        }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(cookies, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(usagePage.absoluteString, forHTTPHeaderField: "Referer")

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode else {
                return unavailable("Could not read Gemini usage limits")
            }
            switch status {
            case 200: return parse(data)
            case 300..<400, 401, 403: return unavailable(expiredSession)
            default: return unavailable("Gemini usage limits returned HTTP \(status)")
            }
        } catch {
            return unavailable("Could not reach Gemini usage limits")
        }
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
