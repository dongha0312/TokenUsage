import Foundation

public enum Provider: String, CaseIterable, Sendable {
    case claude = "Claude"
    case codex = "Codex"
    case gemini = "Gemini"
    case antigravity = "Antigravity"

    /// 벤더 화면이 "남은 비율"로 보여주는 제공자. 패널도 그 표현을 따른다 (막대도 남은 쪽을 채운다).
    /// chatgpt.com 은 "85% 남음", agy /usage 는 "Remaining 74%" 로 보여준다.
    /// Claude·Gemini 는 사용한 비율로 보여준다.
    public var showsRemaining: Bool { self == .codex || self == .antigravity }
}

/// 창의 종류. 파서는 벤더 페이지의 문구가 아니라 **의미**를 넘긴다.
///
/// 파서가 "5시간 한도" 같은 완성된 문자열을 만들면 그 언어에 갇힌다.
/// 벤더 페이지는 계정 언어를 따라가고, 앱 UI는 시스템 언어를 따라가야 하므로 둘을 분리한다.
public enum WindowKind: Sendable, Equatable, Hashable {
    /// 현재 진행 중인 짧은 창. 길이를 아는 벤더만 시간을 싣는다.
    /// Claude·Codex는 5시간이지만 Gemini는 길이를 공개하지 않으므로 nil이다.
    /// 여기에 5를 넣어두면 Gemini 창을 "5시간 한도"라고 거짓말하게 된다.
    case session(hours: Int?)
    /// 주간 한도. 모델 구분이 없는 벤더용.
    case weekly
    /// 주간 한도 중 "모든 모델" 몫. 모델별 한도가 따로 있는 벤더(Claude)에서만 쓴다.
    case weeklyAllModels
    /// 주간, 특정 모델 한정. 모델 이름은 벤더가 준 표기를 그대로 쓴다.
    case weeklyScoped(String)
    /// 알 수 없는 종류. 벤더 문구를 그대로 통과시킨다.
    case other(String)
    /// 한 제공자 안에서 따로 세는 묶음. Antigravity 는 "Gemini 모델"과 "Claude·GPT 모델"을
    /// 각각 5시간·주간으로 센다.
    indirect case scoped(String, WindowKind)

    /// 지금 진행 중인 짧은 창인가. 메뉴바 기준을 고를 때 쓴다.
    public var isSession: Bool {
        switch self {
        case .session: return true
        case .scoped(_, let inner): return inner.isSession
        default: return false
        }
    }

    /// 정렬·중복 제거용 안정 키
    public var id: String {
        switch self {
        case .session(let h): return "session:\(h.map(String.init) ?? "-")"
        case .weekly: return "weekly"
        case .weeklyAllModels: return "weekly:all"
        case .weeklyScoped(let m): return "weekly:\(m)"
        case .other(let s): return "other:\(s)"
        case .scoped(let scope, let inner): return "\(scope)|\(inner.id)"
        }
    }
}

/// 한도 창 하나.
///
/// 비율은 **사용한 쪽**을 담는다. 세 벤더가 모두 "얼마나 썼는가"로 보고하므로
/// 뒤집지 않고 그대로 쓴다. 뒤집으면 벤더 화면과 대조할 때마다 헷갈린다.
public struct UsageWindow: Sendable, Equatable {
    public let kind: WindowKind
    /// 한도를 모르면 nil. 모르는 분모를 지어내지 않는다.
    public let usedPercent: Double?
    public let resetsAt: Date?

    public init(kind: WindowKind, usedPercent: Double?, resetsAt: Date?) {
        self.kind = kind
        self.usedPercent = usedPercent.map { min(max($0, 0), 100) }
        self.resetsAt = resetsAt
    }

    /// "3시간" · "3일" · "47분". 리셋 시각을 모르거나 이미 지났으면 nil.
    /// 주간 창을 "76:53"으로 찍으면 읽히지 않으므로 가장 큰 눈금 하나만 쓴다.
    public func timeToReset(now: Date = Date()) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        let secs = Int(resetsAt.timeIntervalSince(now))
        if secs >= 86400 { return L10n.days(secs / 86400) }
        if secs >= 3600 { return L10n.hours(secs / 3600) }
        return L10n.minutes(max(secs / 60, 1))
    }

    /// "11% · 3시간 후 초기화" / "11% · resets in 3h".
    /// `remaining` 이면 벤더 화면처럼 남은 쪽으로: "89% 남음 · 3시간 후 초기화".
    public func summary(now: Date = Date(), remaining: Bool = false) -> String {
        let head = usedPercent.map { remaining ? L10n.left(remainingText($0)) : "\(Int($0.rounded()))%" } ?? "—"
        guard let t = timeToReset(now: now) else { return head }
        return L10n.resetsIn(head: head, time: t)
    }

    /// 리셋 시각이 지났으면 그 창은 이미 비워졌다. 웹에서 읽은 값은 다음 조회까지 그대로 남아서,
    /// 이걸 안 하면 리셋 뒤 최대 갱신 주기(30분)만큼 옛 수치를 보여준다. 로컬 판독기와 같은 규칙이다.
    public func current(at now: Date) -> UsageWindow {
        guard let resetsAt, resetsAt <= now else { return self }
        return UsageWindow(kind: kind, usedPercent: 0, resetsAt: nil)
    }

    /// 시스템 언어로 번역된 라벨.
    public var label: String { L10n.label(for: kind) }

    /// 한도에 얼마나 가까운가. 색과 알림 판단에 쓴다.
    public var severity: Severity {
        switch usedPercent ?? 0 {
        case 95...: return .critical
        case 80...: return .warning
        default: return .normal
        }
    }

    public enum Severity: Sendable, Equatable { case normal, warning, critical }
}

public struct ProviderUsage: Sendable, Equatable {
    public let provider: Provider
    public let windows: [UsageWindow]
    /// 이 수치가 언제 기준인지. 벤더가 내려준 시점이지 우리가 읽은 시점이 아니다.
    public let updatedAt: Date?
    /// "MAX" · "PLUS" · "PRO" 같은 플랜 표기. 없으면 nil.
    public let plan: String?
    public let note: String?

    public init(provider: Provider, windows: [UsageWindow], updatedAt: Date?,
                plan: String? = nil, note: String? = nil) {
        self.provider = provider
        self.windows = windows
        self.updatedAt = updatedAt
        self.plan = plan
        self.note = note
    }

    /// 가장 많이 쓴 창. 비율을 모르는 창은 비교 대상이 아니다.
    public var mostUrgent: UsageWindow? {
        windows.compactMap { w in w.usedPercent.map { (w, $0) } }
               .max { $0.1 < $1.1 }?.0
    }

    /// 리셋이 지난 창을 비운 모습. `UsageWindow.current(at:)` 참고.
    public func current(at now: Date) -> ProviderUsage {
        ProviderUsage(provider: provider, windows: windows.map { $0.current(at: now) },
                      updatedAt: updatedAt, plan: plan, note: note)
    }

    public static func unavailable(_ provider: Provider, _ note: String, at: Date? = nil) -> ProviderUsage {
        ProviderUsage(provider: provider, windows: [], updatedAt: at, note: note)
    }
}

/// 여러 제공자 중 메뉴바에 올릴 하나를 고른다.
///
/// **세션 창을 기준으로 삼는다.** 지금 당장 나를 막는 건 세션 한도이고, 주간은 며칠 뒤 얘기다.
/// 주간을 같이 놓고 최대값을 고르면 "주간 45%" 가 "세션 2%" 를 가려서, 정작 지금 여유가
/// 많은 서비스가 제일 급한 것처럼 보인다.
///
/// 다만 주간이 실제로 위험해지면(경고 이상) 숨기면 안 되므로 그때만 후보에 넣는다.
///
/// 다 쓴 창은 후보에서 뺀다. "0% 남음" 은 리셋될 때까지 몇 시간이고 그대로라 더 알려줄 게
/// 없는데, 그게 제일 높은 값이라 아직 여유가 있는 다른 서비스를 계속 가린다.
/// 전부 소진했을 때만 어쩔 수 없이 그대로 보여준다.
public func mostUrgent(among usages: [ProviderUsage]) -> (ProviderUsage, UsageWindow)? {
    let all = usages.flatMap { usage in usage.windows.map { (usage, $0) } }
                    .filter { $0.1.usedPercent != nil }
    let sessions = all.filter { $0.1.kind.isSession }
    let urgentOthers = all.filter { !$0.1.kind.isSession && $0.1.severity != .normal }

    // 세션 창이 아예 없는 제공자만 있을 수도 있다. 그때는 전부를 후보로 둔다.
    let pool = sessions.isEmpty ? all : sessions + urgentOthers
    // 메뉴바에 찍히는 숫자(반올림) 기준이다. 99.6% 도 화면에는 "0% 남음" 이라 똑같이 죽은 값이다.
    let withRoom = pool.filter { Int(($0.1.usedPercent ?? 0).rounded()) < 100 }
    return (withRoom.isEmpty ? pool : withRoom)
        .max { ($0.1.usedPercent ?? 0) < ($1.1.usedPercent ?? 0) }
}

/// 메뉴바에 올릴 남은 비율. 패널은 사용한 비율을 보여주므로, 반올림한 사용량에서 빼야
/// 두 숫자의 합이 정확히 100이 된다 (33.5% 사용 → 패널 34%, 메뉴바 66%).
func remainingText(_ used: Double) -> String { "\(100 - Int(used.rounded()))%" }

/// 메뉴바 한 줄에 들어갈 텍스트. 아이콘은 호출하는 쪽이 붙인다.
/// 고르는 기준은 여전히 "가장 많이 쓴 것"이고, 보여주는 숫자만 남은 비율이다.
/// `.all` 모드는 자리가 좁아 "남음" 을 빼고, 패널의 선택지 설명이 대신 밝힌다.
public func menuBarText(for usages: [ProviderUsage], now: Date = Date()) -> String {
    guard let (_, window) = mostUrgent(among: usages),
          let used = window.usedPercent else { return "—" }
    let pct = L10n.left(remainingText(used))
    if let t = window.timeToReset(now: now) { return "\(pct) · \(t)" }
    return pct
}

/// "4시간 32분 후" · "3일 21시간 후" · "Resets in 4 hr 12 min" → 지금부터 그만큼 뒤.
/// "후"나 "in" 이 없으면 남은 시간이 아니다 ("5시간 한도" 같은 라벨을 리셋으로 읽지 않게).
public func relativeReset(_ line: String, now: Date) -> Date? {
    guard line.contains("후") || line.range(of: #"\bin\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    else { return nil }
    let units: [(String, Double)] = [
        (#"(\d+)\s*(?:일|days?\b|d\b)"#, 86400),
        (#"(\d+)\s*(?:시간|hours?\b|hrs?\b|h\b)"#, 3600),
        (#"(\d+)\s*(?:분|minutes?\b|mins?\b|m\b)"#, 60),
    ]
    var secs = 0.0, found = false
    for (pattern, unit) in units {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let r = Range(m.range(at: 1), in: line), let n = Double(line[r]) else { continue }
        secs += n * unit
        found = true
    }
    return found ? now.addingTimeInterval(secs) : nil
}

/// "14분 전에 업데이트됨" / "updated 14m ago"
public func updatedAgo(_ updatedAt: Date?, now: Date = Date()) -> String? {
    guard let updatedAt else { return nil }
    let secs = Int(now.timeIntervalSince(updatedAt))
    if secs < 60 { return L10n.updatedJustNow }
    if secs < 3600 { return L10n.updatedAgo(L10n.minutes(secs / 60)) }
    if secs < 86400 { return L10n.updatedAgo(L10n.hours(secs / 3600)) }
    return L10n.updatedAgo(L10n.days(secs / 86400))
}

/// 웹에서 읽은 창에 리셋 시각이 비었으면 로컬 기록에서 채운다.
///
/// 퍼센트는 숫자라 언어를 안 타지만 리셋 시각은 "2026. 9. 19. 오후 9:57" 처럼 지역 형식을 탄다.
/// 로컬 로그·캐시에는 같은 값이 epoch나 ISO로 들어 있으므로, 못 읽었을 때 그쪽을 쓴다.
/// 덕분에 날짜 형식 하나 때문에 기능 전체가 무너지지 않는다.
public func fillingMissingResets(_ windows: [UsageWindow],
                                 from local: [UsageWindow]) -> [UsageWindow] {
    guard !local.isEmpty else { return windows }
    let byKind = Dictionary(local.map { ($0.kind.id, $0) }, uniquingKeysWith: { a, _ in a })
    return windows.map { window in
        guard window.resetsAt == nil, let match = byKind[window.kind.id],
              let resetsAt = match.resetsAt else { return window }
        return UsageWindow(kind: window.kind, usedPercent: window.usedPercent, resetsAt: resetsAt)
    }
}

/// 메뉴바에 뭘 띄울지.
public enum MenuBarStyle: String, CaseIterable, Sendable {
    /// 가장 급한 것 하나. 세션 창 기준이고, 주간은 위험할 때만 올라온다.
    case urgent
    /// 모든 제공자를 나란히.
    case all
}

/// `.all` 모드에서 제공자별로 보여줄 항목. 아이콘은 호출하는 쪽이 붙인다.
public func menuBarEntries(for usages: [ProviderUsage]) -> [(provider: Provider, text: String)] {
    usages.compactMap { usage in
        // 제공자 안에서도 세션을 우선한다. 메뉴바 전체 규칙과 같아야 헷갈리지 않는다.
        let sessions = usage.windows.filter { $0.kind.isSession && $0.usedPercent != nil }
        let pool = sessions.isEmpty
            ? usage.windows.filter { $0.usedPercent != nil }
            : sessions
        guard let window = pool.max(by: { ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) }),
              let used = window.usedPercent else { return nil }
        return (usage.provider, remainingText(used))
    }
}

/// `candidate` 가 `current` 보다 새 버전인가. 태그의 "v" 는 무시하고, 자리 수가 달라도
/// 빈 자리는 0으로 본다 ("1.1" == "v1.1.0").
///
/// 문자열 비교는 "1.10" < "1.9" 로 틀리고, `.numeric` 비교도 "1.1.0" > "1.1" 로 틀린다.
/// 후자면 최신 버전을 쓰는 사람에게 업데이트가 있다고 뜬다.
public func isNewerVersion(_ candidate: String, than current: String) -> Bool {
    func parts(_ s: String) -> [Int] {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
         .split(separator: ".").map { Int($0) ?? 0 }
    }
    let a = parts(candidate), b = parts(current)
    for i in 0..<max(a.count, b.count) {
        let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return false
}

/// 갱신 주기 선택지. 웹뷰가 벤더 페이지를 실제로 여는 작업이라 너무 짧게 두지 않는다.
public enum RefreshInterval: Int, CaseIterable, Sendable {
    case twoMinutes = 2
    case fiveMinutes = 5
    case fifteenMinutes = 15
    case thirtyMinutes = 30

    public var minutes: Int { rawValue }
    public var label: String { L10n.minutes(rawValue) }
}
