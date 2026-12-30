import Foundation

// MARK: Claude 额度来源
// 起一次 `claude -p /usage`：Claude Code 用它自己的登录状态去查，和在 Claude 里打 /usage 一样，不对话、不耗额度，CrossPet 不碰凭据。
// --safe-mode 不加载钩子、插件和 MCP，所以她不会跟着演，约 2 秒问完。
// 增强版 mod 只在 Claude 启动时加载，早就开着的会话不报额度，所以由外壳来问；写进同一个 claude-quota.json，格式和 mod 一样
final class ClaudeQuotaSource {
    private var asking = false, askedAt = Date.distantPast, binary: String?
    private let file = stateDir.path + "/claude-quota.json"

    /// 会话牌每秒来看一次该不该问：上次之后她又干过活，3 分钟问一次；没有就 10 分钟一次（别的电脑上也可能在用）；过了重置时间马上问
    func tick(_ app: App) {
        guard !asking else { return }
        let written = stateModified(at: file) ?? .distantPast, used = stateModified(at: stateDir.path + "/claude-state.json") ?? .distantPast
        let since = Date().timeIntervalSince(max(askedAt, written))
        let bars = ClaudeSessions.object(file)?["bars"] as? [[String: Any]] ?? []
        let reset = bars.contains { ($0["reset"] as? Double).map { $0 > written.timeIntervalSince1970 && $0 < Date().timeIntervalSince1970 } ?? false }
        guard since >= (reset ? 55 : used > written ? 175 : 595) else { return }
        asking = true
        askedAt = Date()
        DispatchQueue.global(qos: .utility).async {
            let q = self.ask()
            if let q, let d = try? JSONSerialization.data(withJSONObject: q) { try? d.write(to: URL(fileURLWithPath: self.file), options: .atomic) }
            DispatchQueue.main.async {
                self.asking = false
                if q == nil { app.appLog("Claude 额度没问到") }
            }
        }
    }

    private func ask() -> [String: Any]? {
        let fm = FileManager.default
        if binary.map(fm.isExecutableFile) != true {
            binary = [fm.homeDirectoryForCurrentUser.path + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"].first(where: fm.isExecutableFile)
                ?? CodexQuotaSource.loginShellWhich("claude")
        }
        guard let binary else { return nil }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["-p", "/usage", "--safe-mode", "--output-format", "json", "--no-session-persistence"]
        p.currentDirectoryURL = stateDir
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if p.isRunning { p.terminate() } }
        let d = try? JSONSerialization.jsonObject(with: out.fileHandleForReading.readDataToEndOfFile()) as? [String: Any]
        return (d?["result"] as? String).flatMap(Self.parse)
    }

    /// 「Current session: 11% used · … · resets Dec 30 at 2:30pm (Asia/Shanghai)」「Current week (all models): 25% used · …」
    static func parse(_ text: String) -> [String: Any]? {
        let bars = [("5小时", "Current session"), ("本周", "Current week (all models)")].compactMap { label, head -> [String: Any]? in
            guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix(head + ":") }),
                  let m = line.firstMatch(of: #/: (\d+)% used(?:.*resets (.+) \((.+)\))?/#), let used = Double(m.1) else { return nil }
            var bar: [String: Any] = ["label": label, "left": max(0, 100 - used) / 100]
            if let when = m.2, let zone = m.3, let at = resetTime(String(when), zone: String(zone)) { bar["reset"] = at }
            return bar
        }
        guard !bars.isEmpty else { return nil }
        let left = { (b: [String: Any]) in b["left"] as! Double }, least = bars.map(left).min()!
        let show = DateFormatter(); show.locale = Locale(identifier: "en_US_POSIX")
        // 文字和 mod 的 quotaOf 一样：只给剩得最少的那个标重置时间
        let parts = bars.map { b -> String in
            let piece = "\(b["label"]!) 剩余 \(Int((left(b) * 100).rounded()))%"
            guard left(b) == least, let reset = b["reset"] as? Double else { return piece }
            let d = Date(timeIntervalSince1970: reset)
            show.dateFormat = d.timeIntervalSinceNow < 86400 ? "HH:mm" : "M/d"
            return piece + " · \(show.string(from: d)) 重置"
        }
        return ["text": parts.joined(separator: " ｜ "), "low": least <= 0.1, "bars": bars]
    }

    /// 「Dec 30 at 2:30pm」「Jan 2, 2027 at 4pm」：今年的不写年份，整点不写分钟
    private static func resetTime(_ s: String, zone: String) -> Double? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: zone)
        f.amSymbol = "am"; f.pmSymbol = "pm"
        let full = s.contains(",") ? s : s.replacingOccurrences(of: " at ", with: ", \(Calendar.current.component(.year, from: Date())) at ")
        for format in ["MMM d, yyyy 'at' h:mma", "MMM d, yyyy 'at' ha"] {
            f.dateFormat = format
            if let d = f.date(from: full) { return d.timeIntervalSince1970 }
        }
        return nil
    }
}
