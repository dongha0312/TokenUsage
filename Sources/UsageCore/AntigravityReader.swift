import Foundation

/// Antigravity(Google) 사용량. 웹 페이지가 없고, CLI 가 `/usage` 로 보여준다.
///
///     $ agy -p /usage --sandbox
///     Gemini Models	Weekly Limit Remaining	74%	2026-12-21T01:08:13Z
///     Gemini Models	Five Hour Limit Remaining	100%	2026-12-19T06:42:29Z
///     Claude and GPT models	Weekly Limit Remaining	100%
///     Claude and GPT models	Five Hour Limit Remaining	100%
///
/// 슬래시 명령이라 모델을 부르지 않는다 (한도를 쓰지 않는다). 리셋 칸이 비면 그 창은 아직 안 열렸다.
/// gemini.google.com/usage 의 한도와는 따로 센다 — 같은 시각에 웹은 0%, 이쪽은 26%였다.
public enum AntigravityReader {
    public static func windows(from output: String, now: Date = Date()) -> [UsageWindow] {
        var rows: [(scope: String, window: UsageWindow)] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let cols = raw.split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cols.count >= 3,
                  let left = Double(cols[2].replacingOccurrences(of: "%", with: "")) else { continue }
            let name = cols[1].lowercased()
            let inner: WindowKind = name.contains("five hour") || name.contains("5 hour") ? .session(hours: 5)
                : name.contains("week") ? .weekly : .other(cols[1])
            let scope = scopeName(cols[0])
            let resetsAt = cols.count > 3 ? ClaudeReader.parseDate(cols[3]) : nil
            let window = UsageWindow(kind: .scoped(scope, inner), usedPercent: 100 - left, resetsAt: resetsAt)
            rows.append((scope, window.current(at: now)))
        }
        // 다른 제공자처럼 묶음마다 5시간 창을 주간보다 위에 둔다. agy 는 주간을 먼저 찍는다.
        var scopes: [String] = []
        for row in rows where !scopes.contains(row.scope) { scopes.append(row.scope) }
        return scopes.flatMap { s in
            rows.filter { $0.scope == s && $0.window.kind.isSession }.map(\.window)
                + rows.filter { $0.scope == s && !$0.window.kind.isSession }.map(\.window)
        }
    }

    /// "Gemini Models" → "Gemini", "Claude and GPT models" → "Claude·GPT"
    static func scopeName(_ group: String) -> String {
        group.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
             .replacingOccurrences(of: " and ", with: "·")
    }

    /// agy 가 설치돼 있지 않으면 nil — 그 사람에게는 Antigravity 칸을 아예 띄우지 않는다.
    /// 메뉴바 앱은 셸의 PATH 를 물려받지 않으므로 흔한 설치 위치를 직접 본다.
    public static func findBinary() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + path
        return dirs.map { URL(fileURLWithPath: $0).appendingPathComponent("agy") }
                   .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// `agy -p /usage` 를 돌려 읽는다. 6초쯤 걸리므로 웹 갱신 주기에 맞춰 부른다.
    public static func read(now: Date = Date(), binary: URL? = findBinary()) -> ProviderUsage? {
        guard let binary else { return nil }
        // 작업 폴더를 비워둔 전용 폴더로 둔다. agy 는 작업 폴더를 들여다본다.
        let work = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TokenUsage/agy")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = binary
        process.arguments = ["-p", "/usage", "--sandbox"]
        process.currentDirectoryURL = work
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .unavailable(.antigravity, L10n.agyUnreadable) }
        // ponytail: 60초 넘게 안 끝나면 끊는다. agy 가 자식 프로세스에 출력을 물려주면 여기서 못 끊는다.
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
            if process.isRunning { process.terminate() }
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let ws = windows(from: String(decoding: data, as: UTF8.self), now: now)
        return ws.isEmpty ? .unavailable(.antigravity, L10n.agyUnreadable)
                          : ProviderUsage(provider: .antigravity, windows: ws, updatedAt: now)
    }
}
