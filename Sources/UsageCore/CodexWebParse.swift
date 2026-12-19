import Foundation

/// chatgpt.com/settings/usage 페이지의 텍스트에서 수치를 뽑는다.
///
/// 로컬 세션 로그(`rate_limits`)만으로도 이 맥의 사용량은 정확하다 — 실제로 웹과 대조해
/// 같은 값이 나오는 걸 확인했다. 웹이 필요한 이유는 **다른 기기에서 쓴 사용량** 때문이다.
/// 로컬 로그에는 이 맥의 세션만 남는다.
///
/// 2026-12 페이지 (ChatGPT 와 Codex 가 한 한도를 같이 쓴다):
///
///   5시간 단위 한도 / 4시간 32분 후 초기화됩니다 / 85% 남음
///   주간 사용 한도 / 3일 21시간 후 초기화됩니다 / 73% 남음
///
/// 2026-09 의 옛 주소(codex/cloud/settings/analytics)는 이리로 넘어온다. 그때는 퍼센트와 "남음"이
/// 다른 줄에 있었고 리셋이 뒤에 붙었다 ("주간 사용 한도 / 55% / 남음 / 2026. 9. 19. 오후 9:57 초기화").
/// 둘 다 읽는다. 차트 축 눈금(`0%` `100%`)은 "남음"이 붙지 않아서 걸러진다.
public enum CodexWebParse {
    public static func isLoaded(_ text: String) -> Bool {
        text.contains("사용 한도") || text.localizedCaseInsensitiveContains("usage limit")
    }

    private static let remainingWords = ["남음", "left", "remaining"]
    private static let knownPlans = ["FREE", "PLUS", "PRO", "BUSINESS", "ENTERPRISE", "TEAM", "GO"]

    /// "ChatGPT Plus" → "PLUS". 옛 페이지는 "PLUS" 배지만 있었다.
    public static func plan(from text: String) -> String? {
        let lines = ClaudeWebParse.cleanLines(text)
        for line in lines where line.hasPrefix("ChatGPT ") {
            let name = line.dropFirst("ChatGPT ".count).uppercased()
            if knownPlans.contains(name) { return name }
        }
        return lines.prefix(20).first { knownPlans.contains($0) }
    }

    static func kind(for label: String) -> WindowKind {
        let lowered = label.lowercased()
        if label.contains("5시간") || lowered.contains("5-hour") || lowered.contains("5 hour") {
            return .session(hours: 5)
        }
        if label.contains("주간") || lowered.contains("weekly") || lowered.contains("week") {
            return .weekly
        }
        return .other(label)
    }

    public static func windows(from text: String, now: Date = Date(),
                               calendar: Calendar = .current) -> [UsageWindow] {
        guard isLoaded(text) else { return [] }
        let lines = ClaudeWebParse.cleanLines(text)
        var result: [UsageWindow] = []

        for (i, line) in lines.enumerated() {
            // "85% 남음" 한 줄, 또는 "55%" 다음 줄 "남음".
            var after = i + 1
            let remaining: Double
            if let p = barePercent(line, followedBy: true) {
                remaining = p
            } else if let p = barePercent(line), after < lines.count, isRemainingWord(lines[after]) {
                remaining = p
                after += 1
            } else { continue }

            // 리셋은 라벨과 퍼센트 사이(새 페이지)나 퍼센트 뒤(옛 페이지)에 온다. 라벨은 그 위.
            var j = i - 1
            var reset: Date?
            if j >= 0, isResetLine(lines[j]) {
                reset = parseReset(lines[j], now: now, calendar: calendar)
                j -= 1
            }
            guard j >= 0 else { continue }
            if reset == nil, after < lines.count {
                reset = parseReset(lines[after], now: now, calendar: calendar)
            }
            // 페이지는 "남은 비율"로 보여준다. 모델은 사용률 기준이라 뒤집는다 (화면은 다시 남은 쪽으로 보여준다).
            result.append(UsageWindow(kind: kind(for: lines[j]), usedPercent: 100 - remaining, resetsAt: reset))
        }
        return result
    }

    private static func isRemainingWord(_ s: String) -> Bool {
        remainingWords.contains { s.caseInsensitiveCompare($0) == .orderedSame }
    }

    private static func isResetLine(_ s: String) -> Bool {
        s.contains("초기화") || s.localizedCaseInsensitiveContains("reset")
    }

    /// "100%" 처럼 퍼센트만 있는 줄. `followedBy` 면 "85% 남음" · "85% left" 처럼 붙어 온 줄.
    static func barePercent(_ line: String, followedBy: Bool = false) -> Double? {
        let pattern = followedBy
            ? #"^([0-9]+(?:\.[0-9]+)?)\s*%\s*(?:남음|left|remaining)$"#
            : #"^([0-9]+(?:\.[0-9]+)?)\s*%$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let r = Range(m.range(at: 1), in: line) else { return nil }
        return Double(line[r])
    }

    /// "4시간 32분 후 초기화됩니다" · "Resets in 4 hours" · (옛 페이지) "2026. 9. 19. 오후 9:57 초기화"
    public static func parseReset(_ line: String, now: Date, calendar: Calendar) -> Date? {
        guard isResetLine(line) else { return nil }
        let pattern = #"(\d{4})\.\s*(\d{1,2})\.\s*(\d{1,2})\.\s*(오전|오후)?\s*(\d{1,2}):(\d{2})"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
        else { return relativeReset(line, now: now) }

        func part(_ i: Int) -> String? {
            Range(m.range(at: i), in: line).map { String(line[$0]) }
        }
        guard let year = part(1).flatMap(Int.init),
              let month = part(2).flatMap(Int.init),
              let day = part(3).flatMap(Int.init),
              var hour = part(5).flatMap(Int.init),
              let minute = part(6).flatMap(Int.init) else { return nil }

        let marker = part(4) ?? ""
        if marker == "오후", hour < 12 { hour += 12 }
        if marker == "오전", hour == 12 { hour = 0 }

        return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                  hour: hour, minute: minute))
    }
}
