import Foundation

public struct ScanReport: Sendable {
    public var cache: RollupCache
    public var providers: [ProviderKind: ProviderActivity]
    public var duration: TimeInterval
    public var fileCount: Int
    public var didFullScan: Bool
    public var error: String?
}

private let newlineByte = Data([0x0A])
private let claudeMarker = Data("\"usage\"".utf8)
private let codexTokenMarker = Data("\"token_count\"".utf8)
private let codexContextMarker = Data("\"turn_context\"".utf8)

public enum Scanner {
    private struct FileInfo {
        var url: URL
        var path: String
        var size: Int64
        var mtime: Double
    }

    private struct ReadResult {
        var offset: Int64
        var buckets: [String: TokenCounts] = [:]
        var currentModel: String?
        var lastRecordAt: Date?
        var quota: QuotaReading?
        var records: Int = 0
    }

    public static func scan(paths: ScanPaths = Paths.scanPaths(), previous: RollupCache?) -> ScanReport {
        let start = Date()
        let claudeFiles = jsonlFiles(under: paths.claudeRoot, prefixes: nil)
        let codexFiles = jsonlFiles(under: paths.codexRoot, prefixes: ["rollout-"])
        let claudePaths = Set(claudeFiles.map(\.path))
        let codexPaths = Set(codexFiles.map(\.path))
        var all = claudeFiles + codexFiles

        var base = previous
        if let previous {
            let known = Set(previous.files.keys)
            let listed = Set(all.map(\.path))
            // Only start over when parsing rules changed or a previously tracked file
            // was deleted/moved. Brand-new session files are scanned incrementally.
            if previous.version != RollupCache.currentVersion || !known.isSubset(of: listed) {
                base = nil
            }
        }

        var didFullScan = false
        var cache: RollupCache
        var seen: Set<UInt64>

        if let base {
            cache = base
            seen = Set(base.seen.compactMap { UInt64($0, radix: 16) })
        } else {
            didFullScan = true
            cache = RollupCache()
            seen = []
            all.sort { $0.path < $1.path }
        }

        var bucketer = DayBucketer()
        var changed = didFullScan
        var error: String?

        for file in all {
            let provider: ProviderKind = claudePaths.contains(file.path) ? .claude : .codex
            if !didFullScan, let record = cache.files[file.path] {
                if record.size == file.size && abs(record.mtime - file.mtime) < 0.001 {
                    continue
                }
                let appended = file.size >= record.size && file.size >= record.offset && file.size > record.offset
                if appended {
                    if let result = read(
                        file.url,
                        provider: provider,
                        from: record.offset,
                        startingModel: record.currentModel,
                        bucketer: &bucketer,
                        seen: &seen
                    ) {
                        var updated = record
                        updated.size = file.size
                        updated.mtime = file.mtime
                        updated.offset = result.offset
                        updated.currentModel = result.currentModel ?? record.currentModel
                        for (key, tokens) in result.buckets {
                            var merged = updated.buckets[key] ?? TokenCounts()
                            merged.add(tokens)
                            updated.buckets[key] = merged
                        }
                        if let last = result.lastRecordAt {
                            updated.lastRecordAt = max(updated.lastRecordAt ?? 0, last.timeIntervalSince1970)
                        }
                        cache.files[file.path] = updated
                        if let quota = result.quota {
                            if (cache.codexQuota?.capturedAt ?? .distantPast) <= (quota.capturedAt ?? .distantPast) {
                                cache.codexQuota = quota
                            }
                        }
                        changed = true
                        continue
                    }
                }
                // File was rewritten, truncated, unreadable or otherwise unclear:
                // redo everything so cross-file dedupe stays trustworthy.
                return scan(paths: paths, previous: nil)
            }

            if let result = read(
                file.url,
                provider: provider,
                from: 0,
                startingModel: nil,
                bucketer: &bucketer,
                seen: &seen
            ) {
                var record = FileRecord(size: file.size, mtime: file.mtime, offset: result.offset)
                record.buckets = result.buckets
                record.currentModel = result.currentModel
                record.lastRecordAt = result.lastRecordAt?.timeIntervalSince1970
                cache.files[file.path] = record
                if let quota = result.quota {
                    if (cache.codexQuota?.capturedAt ?? .distantPast) <= (quota.capturedAt ?? .distantPast) {
                        cache.codexQuota = quota
                    }
                }
                changed = true
            } else {
                error = "Could not read \(file.path)"
            }
        }

        if changed {
            cache.seen = seen.map { String($0, radix: 16) }
            cache.scannedAt = Date()
        }
        cache.version = RollupCache.currentVersion

        return ScanReport(
            cache: cache,
            providers: activities(from: cache, claudePaths: claudePaths, codexPaths: codexPaths),
            duration: Date().timeIntervalSince(start),
            fileCount: all.count,
            didFullScan: didFullScan,
            error: error
        )
    }

    public static func activities(from cache: RollupCache) -> [ProviderKind: ProviderActivity] {
        activities(from: cache, claudePaths: nil, codexPaths: nil)
    }

    private static func activities(
        from cache: RollupCache,
        claudePaths: Set<String>?,
        codexPaths: Set<String>?
    ) -> [ProviderKind: ProviderActivity] {
        var result: [ProviderKind: ProviderActivity] = [
            .claude: ProviderActivity(),
            .codex: ProviderActivity()
        ]
        for (path, record) in cache.files {
            let provider: ProviderKind
            if let claudePaths {
                provider = claudePaths.contains(path) ? .claude : .codex
            } else {
                provider = path.contains("/.codex/") ? .codex : .claude
            }
            var activity = result[provider] ?? ProviderActivity()
            if !record.buckets.isEmpty { activity.sourceFiles += 1 }
            for (serialized, tokens) in record.buckets {
                guard let key = BucketKey(serialized: serialized) else { continue }
                var merged = activity.buckets[key] ?? TokenCounts()
                merged.add(tokens)
                activity.buckets[key] = merged
            }
            if let last = record.lastRecordAt {
                let date = Date(timeIntervalSince1970: last)
                if activity.lastRecordAt == nil || date > activity.lastRecordAt! {
                    activity.lastRecordAt = date
                }
            }
            result[provider] = activity
        }
        return result
    }

    private static func jsonlFiles(under root: URL, prefixes: [String]?) -> [FileInfo] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var files: [FileInfo] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == "jsonl" else { continue }
            if let prefixes, !prefixes.contains(where: { url.lastPathComponent.hasPrefix($0) }) { continue }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            files.append(FileInfo(
                url: url,
                path: url.path,
                size: Int64(values.fileSize ?? 0),
                mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0
            ))
        }
        return files
    }

    private static func read(
        _ url: URL,
        provider: ProviderKind,
        from startOffset: Int64,
        startingModel: String?,
        bucketer: inout DayBucketer,
        seen: inout Set<UInt64>
    ) -> ReadResult? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let total = Int64((try? handle.seekToEnd()) ?? 0)
        if startOffset > total { return nil }
        do {
            try handle.seek(toOffset: UInt64(startOffset))
        } catch {
            return nil
        }

        let markers: [Data] = provider == .claude
            ? [claudeMarker]
            : [codexTokenMarker, codexContextMarker]
        func matches(_ slice: Data) -> Bool {
            markers.contains { slice.range(of: $0) != nil }
        }

        var result = ReadResult(offset: startOffset, currentModel: startingModel)
        var pending = Data()
        let chunkSize = 8 << 20
        var consumed = Int64(0)

        func handleLine(_ line: String) {
            switch provider {
            case .deepseek, .minimax, .gemini:
                return
            case .claude:
                guard let record = ClaudeLog.record(fromLine: line) else { return }
                guard !seen.contains(record.key) else { return }
                seen.insert(record.key)
                guard let day = bucketer.day(for: record.timestamp) else { return }
                let key = BucketKey(model: record.model, day: day).serialized
                var merged = result.buckets[key] ?? TokenCounts()
                merged.add(record.tokens)
                result.buckets[key] = merged
                result.records += 1
                if let date = ISOClock.date(from: record.timestamp) {
                    result.lastRecordAt = max(result.lastRecordAt ?? .distantPast, date)
                }
            case .codex:
                guard let event = CodexLog.event(fromLine: line) else { return }
                switch event {
                case .context(let model):
                    result.currentModel = model
                case .tokens(let model, let tokens, let timestamp, let quota):
                    let effective = (model == "unknown" ? result.currentModel : model) ?? "unknown"
                    guard !tokens.isEmpty, let day = bucketer.day(for: timestamp) else {
                        if let quota {
                            var stamped = quota
                            stamped.capturedAt = ISOClock.date(from: timestamp)
                            if (result.quota?.capturedAt ?? .distantPast) <= (stamped.capturedAt ?? .distantPast) {
                                result.quota = stamped
                            }
                        }
                        return
                    }
                    let key = BucketKey(model: effective, day: day).serialized
                    var merged = result.buckets[key] ?? TokenCounts()
                    merged.add(tokens)
                    result.buckets[key] = merged
                    result.records += 1
                    if let date = ISOClock.date(from: timestamp) {
                        result.lastRecordAt = max(result.lastRecordAt ?? .distantPast, date)
                    }
                    if let quota {
                        var stamped = quota
                        stamped.capturedAt = ISOClock.date(from: timestamp)
                        if (result.quota?.capturedAt ?? .distantPast) <= (stamped.capturedAt ?? .distantPast) {
                            result.quota = stamped
                        }
                    }
                }
            }
        }

        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: chunkSize) ?? Data()
            } catch {
                return nil
            }
            if chunk.isEmpty { break }
            pending.append(chunk)

            // Byte-level newline scan keeps a full rescan of ~900 MB near a second.
            var cursor = pending.startIndex
            var lastComplete = cursor
            while let newline = pending.range(of: newlineByte, in: cursor..<pending.endIndex) {
                let line = pending[cursor..<newline.lowerBound]
                if !line.isEmpty && matches(line) {
                    handleLine(String(decoding: line, as: UTF8.self))
                }
                cursor = newline.upperBound
                lastComplete = cursor
            }
            consumed += Int64(pending.distance(from: pending.startIndex, to: lastComplete))
            if lastComplete > pending.startIndex {
                pending = Data(pending[lastComplete...])
            }
        }

        result.offset = startOffset + consumed
        return result
    }
}
