import Foundation

/// claude.ai/settings/usage 페이지의 텍스트에서 수치를 뽑는다.
///
/// `~/.claude.json` 캐시는 `/usage` 를 돌려야만 갱신되므로 실시간이 아니다 (실측: 12분간 26회
/// 샘플링해도 안 움직였고, 설정 백업을 되짚으니 키 자체가 /usage 실행 순간 생겼다).
/// 이 페이지는 살아 있다 — 같은 시점에 웹은 14%, 캐시는 10%였다.
///
/// 페이지 모양은 자주 바뀐다. 2026-12 한국어 페이지 (라벨 → 재설정 → 진행 → 퍼센트):
///
///   현재 세션 / 오후 2:50에 초기화 / 현재: 5시간 중 45분 / 3%
///   이번 주 / (일요일) 오후 12:00에 초기화 / 현재: 7일 중 6일째 / 1% / Claude Code / 1%
///   Fable / 주간 한도의 최대 50% / (일요일) 오후 12:00에 초기화 / 현재: 7일 중 6일째 / Fable 한도의 0%
///
/// 2026-09 에는 "현재 세션 / 오후 9:10에 재설정 / 14% 사용됨" 이었다. 문구에 기대지 않고
/// **재설정 줄 바로 밑(사이에 한 두 줄)의 퍼센트**를 한도로 본다. 그래야 둘 다 읽힌다.
public enum ClaudeWebParse {
    /// 이 문구가 없으면 사용량 화면이 아니다 (미로그인이거나 아직 렌더 전).
    public static func isLoaded(_ text: String) -> Bool {
        ["사용됨", "초기화", "재설정"].contains { text.contains($0) }
            || ["% used", "resets"].contains { text.localizedCaseInsensitiveContains($0) }
    }

    /// 페이지 라벨을 의미로 바꾼다. 문구를 그대로 들고 가면 그 언어에 갇힌다.
    /// "Fable" · "이번 주 Fable" · "Current week (Fable)" · "Opus only" 는 모두 모델 한정 주간 창이다.
    static func kind(for label: String) -> WindowKind {
        if label.contains("세션") || label.localizedCaseInsensitiveContains("session") {
            return .session(hours: 5)
        }
        var model = label
        for filler in ["이번 주", "Current week", "This week", "Weekly", "only", "all models", "모든 모델"] {
            model = model.replacingOccurrences(of: filler, with: "", options: .caseInsensitive)
        }
        model = model.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "()·-:")))
        return model.isEmpty ? .weeklyAllModels : .weeklyScoped(model)
    }

    /// 플랜 이름만 받는다. 예전엔 "사용량" 다음 줄을 썼는데, 옆 메뉴의 "사용량 / 화면 모드" 나
    /// 영어 페이지의 "Your usage limits" 를 플랜으로 읽었다.
    public static func plan(from text: String) -> String? {
        let pattern = #"^(Free|Pro|Max|Team|Enterprise)(\s*\(\d+x\))?$"#
        return cleanLines(text).first { $0.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// 빈 줄을 걸러낸 줄 목록. 다른 페이지 파서도 같이 쓴다.
    public static func cleanLines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    public static func windows(from text: String, now: Date = Date(),
                               calendar: Calendar = .current) -> [UsageWindow] {
        guard isLoaded(text) else { return [] }
        let lines = cleanLines(text)
        var result: [UsageWindow] = []

        for (i, line) in lines.enumerated() {
            guard let percent = usedPercent(in: line),
                  // 위로 세 줄 안에 재설정 줄이 있어야 한도다. 사이에 다른 퍼센트가 끼면
                  // "이번 주" 밑의 제품별 막대(Claude Code 1%)다.
                  let r = (max(0, i - 3)..<i).reversed().first(where: { isResetLine(lines[$0]) }),
                  !lines[(r + 1)..<i].contains(where: { usedPercent(in: $0) != nil }),
                  // 라벨은 재설정 줄 위에서 퍼센트가 없는 첫 줄 ("주간 한도의 최대 50%" 같은 설명은 건너뛴다).
                  // 글자가 없는 줄(아이콘)도 건너뛴다. 영어 페이지에서 빈 라벨로 읽힌 원인이다.
                  let label = lines[max(0, r - 3)..<r].last(where: {
                      !$0.contains("%") && $0.rangeOfCharacter(from: .letters) != nil })
            else { continue }
            result.append(UsageWindow(kind: kind(for: label), usedPercent: percent,
                                      resetsAt: parseReset(lines[r], now: now, calendar: calendar)))
        }
        return result
    }

    /// 재설정 시각이 적힌 줄. 낱말만 있는 "제한 초기화" 같은 제목은 아니다.
    static func isResetLine(_ line: String) -> Bool {
        guard ["초기화", "재설정"].contains(where: { line.contains($0) })
                || line.localizedCaseInsensitiveContains("reset") else { return false }
        return clock(in: line) != nil || relativeReset(line, now: Date()) != nil
    }

    /// "3%" · "14% 사용됨" · "5% used" · "Fable 한도의 0%"
    static func usedPercent(in line: String) -> Double? {
        let pattern = #"^(?:.{0,40}\s)?([0-9]+(?:\.[0-9]+)?)\s*%(?:\s*(?:사용됨|used))?$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let r = Range(m.range(at: 1), in: line) else { return nil }
        return Double(line[r])
    }

    /// "오후 9:10에 재설정" · "(일요일) 오후 12:00에 재설정" · "Resets at 9:10 PM"
    ///
    /// 요일이 붙으면 다음 그 요일로 잡는다. 안 붙으면 오늘, 이미 지났으면 내일.
    public static func parseReset(_ line: String, now: Date, calendar: Calendar) -> Date? {
        guard let (hour, minute) = clock(in: line) else { return relativeReset(line, now: now) }

        if let weekday = weekday(in: line) {
            var comps = DateComponents()
            comps.weekday = weekday
            comps.hour = hour
            comps.minute = minute
            // 지금 이후로 처음 오는 그 요일.
            return calendar.nextDate(after: now, matching: comps,
                                     matchingPolicy: .nextTime, direction: .forward)
        }

        guard var d = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else {
            return nil
        }
        if d <= now { d = calendar.date(byAdding: .day, value: 1, to: d) ?? d }
        return d
    }

    /// 12시간제를 24시간제로. 한국어 오전/오후와 영어 AM/PM을 모두 받는다.
    static func clock(in line: String) -> (hour: Int, minute: Int)? {
        let pattern = #"(오전|오후|AM|PM)?\s*([0-9]{1,2}):([0-9]{2})\s*(AM|PM)?"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let hr = Range(m.range(at: 2), in: line).map({ Int(line[$0]) }) ?? nil,
              let mr = Range(m.range(at: 3), in: line).map({ Int(line[$0]) }) ?? nil
        else { return nil }

        let prefix = Range(m.range(at: 1), in: line).map { String(line[$0]) }
        let suffix = Range(m.range(at: 4), in: line).map { String(line[$0]) }
        let marker = (prefix ?? suffix ?? "").uppercased()

        var hour = hr
        let isPM = marker == "오후" || marker == "PM"
        let isAM = marker == "오전" || marker == "AM"
        if isPM, hour < 12 { hour += 12 }
        if isAM, hour == 12 { hour = 0 }
        guard (0...23).contains(hour), (0...59).contains(minute(mr)) else { return nil }
        return (hour, mr)
    }

    private static func minute(_ m: Int) -> Int { m }

    static func weekday(in line: String) -> Int? {
        // Calendar의 weekday는 일요일이 1이다.
        let korean = ["일요일": 1, "월요일": 2, "화요일": 3, "수요일": 4,
                      "목요일": 5, "금요일": 6, "토요일": 7]
        for (name, value) in korean where line.contains(name) { return value }

        // 페이지가 "재설정: (목) 오전 2:10" 처럼 축약형을 쓰기도 한다.
        // 한 글자라 아무 데서나 찾으면 오탐이 나므로 괄호로 감싼 형태만 받는다.
        let short = ["(일)": 1, "(월)": 2, "(화)": 3, "(수)": 4,
                     "(목)": 5, "(금)": 6, "(토)": 7]
        for (name, value) in short where line.contains(name) { return value }

        let english = ["Sunday": 1, "Monday": 2, "Tuesday": 3, "Wednesday": 4,
                       "Thursday": 5, "Friday": 6, "Saturday": 7]
        for (name, value) in english where line.localizedCaseInsensitiveContains(name) { return value }

        // "Resets Sun 12:00 PM". 세 글자라 단어 경계가 있어야 받는다.
        let abbr = ["Sun": 1, "Mon": 2, "Tue": 3, "Wed": 4, "Thu": 5, "Fri": 6, "Sat": 7]
        for (name, value) in abbr where line.range(of: "\\b\(name)\\b", options: .regularExpression) != nil {
            return value
        }
        return nil
    }
}
