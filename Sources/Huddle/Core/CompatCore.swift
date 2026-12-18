import AVFoundation
import Foundation

// MARK: - Task.sleep (macOS 12 compat for Task.sleep(for:))

extension Task where Success == Never, Failure == Never {
    /// macOS 12-compatible replacement for `Task.sleep(seconds: ...)`.
    static func sleep(seconds: Double) async throws {
        guard seconds > 0 else { return }
        let clamped = min(seconds, Double(UInt64.max) / 1_000_000_000.0)
        try await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000.0))
    }

    /// macOS 12-compatible replacement for `Task.sleep(milliseconds: ...)`.
    static func sleep(milliseconds: Double) async throws {
        guard milliseconds > 0 else { return }
        let clamped = min(milliseconds, Double(UInt64.max) / 1_000_000.0)
        try await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000.0))
    }

    static func sleep(milliseconds: Int) async throws {
        try await sleep(milliseconds: Double(milliseconds))
    }
}

// MARK: - Duration formatting (macOS 12 compat for Swift.Duration.formatted)

enum DurationFormat {
    /// Matches `Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))`.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    /// Matches `Duration.seconds(Int(seconds.rounded())).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))`.
    static func abbreviatedUnits(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if #available(macOS 13.0, *) {
            return Duration.seconds(total)
                .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
        }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .dropAll
        if total == 0 { return "0 sec" }
        return formatter.string(from: TimeInterval(total)) ?? "\(total) sec"
    }

    /// Matches `Duration.seconds(...).formatted(.units(allowed: ..., width: .wide))`.
    static func wideUnits(_ seconds: TimeInterval, includeHours: Bool) -> String {
        let total = max(0, Int(seconds))
        if #available(macOS 13.0, *) {
            let units: Set<Duration.UnitsFormatStyle.Unit> = includeHours ? [.hours, .minutes, .seconds] : [.minutes, .seconds]
            return Duration.seconds(total).formatted(.units(allowed: units, width: .wide))
        }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = includeHours ? [.hour, .minute, .second] : [.minute, .second]
        formatter.unitsStyle = .full
        formatter.zeroFormattingBehavior = .dropAll
        if total == 0 { return "0 seconds" }
        return formatter.string(from: TimeInterval(total)) ?? "\(total) seconds"
    }
}

// MARK: - NSRegularExpression helpers (macOS 12 compat for Swift 5.7 Regex)

struct RegexMatch {
    let range: Range<String.Index>
    let full: String
    private let source: String
    private let result: NSTextCheckingResult

    init(source: String, result: NSTextCheckingResult, range: Range<String.Index>) {
        self.source = source
        self.result = result
        self.range = range
        self.full = String(source[range])
    }

    func group(_ index: Int) -> String? {
        guard index < result.numberOfRanges else { return nil }
        let nsRange = result.range(at: index)
        guard nsRange.location != NSNotFound, let r = Range(nsRange, in: source) else { return nil }
        return String(source[r])
    }
}

final class CompatRegex: @unchecked Sendable {
    private let regex: NSRegularExpression

    init(_ pattern: String, options: NSRegularExpression.Options = []) {
        do {
            self.regex = try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            fatalError("Invalid CompatRegex pattern \(pattern): \(error)")
        }
    }

    func matches(in text: String) -> [RegexMatch] {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: fullRange).compactMap { res in
            guard let r = Range(res.range, in: text) else { return nil }
            return RegexMatch(source: text, result: res, range: r)
        }
    }

    func firstMatch(in text: String) -> RegexMatch? {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let res = regex.firstMatch(in: text, options: [], range: fullRange),
              let r = Range(res.range, in: text) else { return nil }
        return RegexMatch(source: text, result: res, range: r)
    }

    func prefixMatch(in text: String) -> RegexMatch? {
        guard let m = firstMatch(in: text), m.range.lowerBound == text.startIndex else { return nil }
        return m
    }

    func wholeMatch(in text: String) -> RegexMatch? {
        guard let m = firstMatch(in: text),
              m.range.lowerBound == text.startIndex,
              m.range.upperBound == text.endIndex else { return nil }
        return m
    }

    func replacing(in text: String, with template: String) -> String {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: fullRange, withTemplate: template)
    }

    func replacing(in text: String, transform: (RegexMatch) -> String) -> String {
        let all = matches(in: text)
        guard !all.isEmpty else { return text }
        var out = ""
        var cursor = text.startIndex
        for m in all {
            out += text[cursor..<m.range.lowerBound]
            out += transform(m)
            cursor = m.range.upperBound
        }
        out += text[cursor..<text.endIndex]
        return out
    }
}

// MARK: - URL & Locale & AVAssetImageGenerator compat

extension URL {
    func appendingCompatPath(_ component: String, isDirectory: Bool = false) -> URL {
        if #available(macOS 13.0, *) {
            return appending(path: component, directoryHint: isDirectory ? .isDirectory : .notDirectory)
        }
        return appendingPathComponent(component, isDirectory: isDirectory)
    }

    mutating func appendCompatPath(_ component: String) {
        if #available(macOS 13.0, *) {
            append(path: component)
        } else {
            appendPathComponent(component)
        }
    }

    mutating func appendCompatQueryItems(_ items: [URLQueryItem]) {
        if #available(macOS 13.0, *) {
            append(queryItems: items)
            return
        }
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return }
        var existing = components.queryItems ?? []
        existing.append(contentsOf: items)
        components.queryItems = existing
        if let updated = components.url { self = updated }
    }

    var compatHost: String? {
        if #available(macOS 13.0, *) {
            return host()
        }
        return host
    }
}

extension Locale {
    var bcp47Identifier: String {
        if #available(macOS 13, *) {
            return identifier(.bcp47)
        }
        return identifier.replacingOccurrences(of: "_", with: "-")
    }
}

extension AVAssetImageGenerator {
    /// macOS 12-compatible async first-frame extraction.
    func compatImage(at time: CMTime) async -> CGImage? {
        if #available(macOS 13.0, *) {
            return try? await image(at: time).image
        }
        return try? copyCGImage(at: time, actualTime: nil)
    }
}
