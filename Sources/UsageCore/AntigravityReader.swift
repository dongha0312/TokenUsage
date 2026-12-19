import Foundation

/// Antigravity(Google) 의 Gemini 한도. 웹 페이지가 없고, CLI 가 `/usage` 로 보여준다.
///
///     $ agy -p /usage --sandbox
///     Gemini Models	Weekly Limit Remaining	74%	2026-12-21T01:08:13Z
///     Gemini Models	Five Hour Limit Remaining	100%	2026-12-19T06:42:29Z
///     Claude and GPT models	Weekly Limit Remaining	100%
///     Claude and GPT models	Five Hour Limit Remaining	100%
///
/// gemini.google.com/usage 와 따로 센다 — 같은 시각에 웹은 0%, 이쪽은 26%였다. 그래서 Gemini 칸에
/// "Antigravity · …" 줄로 붙인다. "Claude and GPT models" 는 Antigravity 안에서 고르는 Claude·GPT 모델에
/// Google 이 주는 한도라 Claude·ChatGPT 구독과 상관없다. 읽지 않는다.
/// 슬래시 명령이라 모델을 부르지 않는다 (한도를 쓰지 않는다). 리셋 칸이 비면 그 창은 아직 안 열렸다.
public enum AntigravityReader {
    public static func windows(from output: String, now: Date = Date()) -> [UsageWindow] {
        var ws: [UsageWindow] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let cols = raw.split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cols.count >= 3, cols[0].lowercased().hasPrefix("gemini"),
                  let left = Double(cols[2].replacingOccurrences(of: "%", with: "")) else { continue }
            let name = cols[1].lowercased()
            let inner: WindowKind = name.contains("five hour") || name.contains("5 hour") ? .session(hours: 5)
                : name.contains("week") ? .weekly : .other(cols[1])
            let resetsAt = cols.count > 3 ? ClaudeReader.parseDate(cols[3]) : nil
            ws.append(UsageWindow(kind: .scoped("Antigravity", inner), usedPercent: 100 - left,
                                  resetsAt: resetsAt).current(at: now))
        }
        // 다른 줄처럼 5시간 창을 주간보다 위에 둔다. agy 는 주간을 먼저 찍는다.
        return ws.filter(\.kind.isSession) + ws.filter { !$0.kind.isSession }
    }

    /// 메뉴바 앱은 셸의 PATH 를 물려받지 않으므로 흔한 설치 위치를 직접 본다.
    public static func findBinary() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + path
        return dirs.map { URL(fileURLWithPath: $0).appendingPathComponent("agy") }
                   .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// `agy -p /usage` 를 돌려 읽는다. 6초쯤 걸리므로 웹 갱신 주기에 맞춰 부른다.
    /// agy 가 없으면 nil, 돌렸는데 못 읽으면(로그아웃 등) 빈 배열.
    public static func read(now: Date = Date(), binary: URL? = findBinary()) -> [UsageWindow]? {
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
        do { try process.run() } catch { return [] }
        // ponytail: 60초 넘게 안 끝나면 끊는다. agy 가 자식 프로세스에 출력을 물려주면 여기서 못 끊는다.
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
            if process.isRunning { process.terminate() }
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return windows(from: String(decoding: data, as: UTF8.self), now: now)
    }
}
