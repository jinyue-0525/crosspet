import Cocoa

/// 会话牌（ClaudeHud）的数据：本机开着的 Claude Code 会话。只取名字、忙闲、时间和用量数字，不读对话内容。
/// 名字和忙闲来自 Claude Code 自己记的 ~/.claude/sessions/<进程号>.json（同目录的 .key 不碰），
/// 正在做什么来自钩子写的 <角色>-sessions.json，上下文用量来自会话记录末尾那条回复的 usage。
/// 只在 queue 上用
final class ClaudeSessions {
    let queue = DispatchQueue(label: "crosspet.claude-sessions", qos: .utility)
    private let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    private var transcripts: [String: String] = [:]                    // 会话 id → 记录文件
    private var usage: [String: (stamp: Date, tokens: Int)] = [:]
    private var working = Set<String>()                                // 上次看还在干活的
    private var unseen = defaults.dictionary(forKey: "hudUnseen") as? [String: String] ?? [:]   // 干完了你还没去看的：会话 id → done / bad
    private var ids: [Int: String] = [:]                               // 进程号 → 会话 id

    func list() -> [[String: Any]] {
        let dir = home.appendingPathComponent("sessions").path
        let doing = states(), before = unseen
        var out: [[String: Any]] = []
        ids = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".json") {
            guard let d = Self.object(dir + "/" + name), d["kind"] as? String == "interactive",
                  let pid = d["pid"] as? Int, kill(pid_t(pid), 0) == 0,   // 崩掉的会话会留下文件
                  let id = d["sessionId"] as? String else { continue }
            var s: [String: Any] = ["id": id, "pid": pid, "name": d["name"] ?? "", "status": d["status"] ?? "",
                                    "since": d["statusUpdatedAt"] ?? 0, "started": d["startedAt"] ?? 0, "prompted": d["promptedAt"] != nil]
            if let pose = doing[id]?["pose"] { s["pose"] = pose }
            ids[pid] = id
            if d["status"] as? String != "idle" { working.insert(id); unseen[id] = nil }
            else if working.contains(id) {
                // 一轮结束时钩子写 Stop；你按 Esc 停下的没有，不算干完。钩子可能晚一点点到，等 3 秒再下结论
                let last = doing[id], ended = last == nil || last?["child"] as? Bool == true || last?["event"] as? String == "Stop"
                if !ended, Date().timeIntervalSince1970 - (d["statusUpdatedAt"] as? Double ?? 0) / 1000 < 3 { s["status"] = "busy" } else {
                    working.remove(id)
                    if ended, last?["pose"] as? String != "surprised" { unseen[id] = last?["pose"] as? String == "oops" ? "bad" : "done" }
                }
            }
            if let how = unseen[id] { s["done"] = how }
            if let n = tokens(id) { s["tokens"] = n }
            out.append(s)
        }
        unseen = unseen.filter { ids.values.contains($0.key) }
        if unseen != before { defaults.set(unseen, forKey: "hudUnseen") }
        return out
    }

    /// 看过了（nil = 全部）：不再亮着「干完了」
    func markSeen(_ pid: Int?) {
        if let pid { if let id = ids[pid] { unseen[id] = nil } } else { unseen = [:] }
        defaults.set(unseen, forKey: "hudUnseen")
    }

    /// 5 小时、本周额度：外壳自己去问（ClaudeQuotaSource），装了增强版 mod 的会话也会写。
    /// 另外带上 at（什么时候的数据）、used（她最后一次干活是什么时候，at 落后太多就是一直没问到）和 trail（最近一个多小时每次变化 { 名字: [[时刻, 剩余]] }），网页据此估什么时候用完
    func quota() -> [String: Any]? {
        let path = stateDir.path + "/claude-quota.json"
        guard var q = Self.object(path), let at = stateModified(at: path)?.timeIntervalSince1970 else { return nil }
        if at != quotaAt {
            quotaAt = at
            for b in q["bars"] as? [[String: Any]] ?? [] {
                guard let label = b["label"] as? String, let left = b["left"] as? Double else { continue }
                var points = (trail[label] ?? []).filter { at - $0[0] < 4500 && $0[0] < at }
                if let last = points.last, left > last[1] + 0.005 { points = [] }   // 额度重置了：重新记
                trail[label] = points + [[at, left]]
            }
            defaults.set(trail, forKey: "quotaTrail")
        }
        q["at"] = at
        q["used"] = stateModified(at: stateDir.path + "/claude-state.json")?.timeIntervalSince1970 ?? 0
        q["trail"] = trail
        return q
    }
    private var quotaAt = 0.0
    private var trail = defaults.dictionary(forKey: "quotaTrail") as? [String: [[Double]]] ?? [:]

    /// 钩子给每个会话记的最后一件事。会话用别家模型时记在别的角色名下，所以每个角色的表都看
    private func states() -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: stateDir.path)) ?? [] where name.hasSuffix("-sessions.json") && !name.hasPrefix(".") {
            for (id, v) in Self.object(stateDir.path + "/" + name) ?? [:] {
                if let v = v as? [String: Any] { out[id] = v }
            }
        }
        return out
    }

    /// 上下文现在多大 = 最后一次回复送进去的全部输入（新的 + 写缓存 + 读缓存）
    private func tokens(_ id: String) -> Int? {
        if transcripts[id] == nil {
            let projects = home.appendingPathComponent("projects").path
            transcripts[id] = ((try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [])
                .map { "\(projects)/\($0)/\(id).jsonl" }.first { FileManager.default.fileExists(atPath: $0) }
        }
        guard let path = transcripts[id], let stamp = stateModified(at: path) else { return nil }
        if let known = usage[id], known.stamp == stamp { return known.tokens }
        guard let n = Self.lastUsage(path) else { return usage[id]?.tokens }
        usage[id] = (stamp, n)
        return n
    }

    /// 记录可能上百 MB，从末尾往前找；末尾正好是一大段工具结果时放宽到 4 MB
    static func lastUsage(_ path: String) -> Int? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = h.seekToEndOfFile()
        for span: UInt64 in [1 << 18, 1 << 22] {
            h.seek(toFileOffset: size > span ? size - span : 0)
            for line in h.readDataToEndOfFile().split(separator: 0x0A).reversed() where line.range(of: Data("\"usage\"".utf8)) != nil {
                guard let d = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                      d["type"] as? String == "assistant", d["isSidechain"] as? Bool != true,
                      let m = d["message"] as? [String: Any], m["model"] as? String != "<synthetic>",
                      let u = m["usage"] as? [String: Any] else { continue }
                return ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].reduce(0) { $0 + (u[$1] as? Int ?? 0) }
            }
            if size <= span { break }
        }
        return nil
    }

    static func object(_ path: String) -> [String: Any]? {
        FileManager.default.contents(atPath: path).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }

    // MARK: 跳到会话所在的窗口

    /// 顺着父进程往上找：遇到有界面的程序就把它拉到前面；Rex 的终端跑在后台服务里，找到服务后问它是哪个标签页
    func jump(_ pid: pid_t) -> Bool {
        var p = pid
        while p > 1 {
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular {
                return app.activate(options: [.activateAllWindows])
            }
            let path = Self.path(p)
            if path.hasSuffix("/rex") { return jumpInRex(pid, path) }
            p = Self.parent(p)
        }
        return false
    }

    private func jumpInRex(_ pid: pid_t, _ rex: String) -> Bool {
        for s in Self.run(rex, "ls", "--json")["sessions"] as? [[String: Any]] ?? [] {
            guard let session = s["session_id"] as? String else { continue }
            for b in Self.run(rex, "block", "ls", "-s", session, "--json")["blocks"] as? [[String: Any]] ?? [] {
                guard let block = b["block_id"] as? String, let window = b["window_id"] as? String,
                      let front = Self.run(rex, "block", "call", "-s", session, "-b", block, "process")["foreground"] as? [String: Any],
                      front["pid"] as? Int == Int(pid) else { continue }
                _ = Self.run(rex, "do", "session.select", "session_id=\(session)", "window_id=\(window)")
                _ = Self.run(rex, "block", "focus", block, "-s", session)
                return NSRunningApplication.runningApplications(withBundleIdentifier: "com.superlogical.rex").first?.activate(options: []) ?? false
            }
        }
        return false
    }

    private static func run(_ tool: String, _ args: String...) -> [String: Any] {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [:] }
        let data = out.fileHandleForReading.readDataToEndOfFile()   // 读到头就是它退出了，再 waitUntilExit 每次要多等 0.1 秒
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private static func parent(_ pid: pid_t) -> pid_t {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        return sysctl(&mib, 4, &info, &size, nil, 0) == 0 && size > 0 ? info.kp_eproc.e_ppid : 0
    }

    private static func path(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
    }
}
