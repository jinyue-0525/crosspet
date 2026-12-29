import Cocoa
import WebKit

/// 不激活的窗口里，第一下点击也交给网页
final class FirstClickWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 在桌面上点允许 / 拒绝、答 Claude 的选择题。钩子（crosspet-hook.py 的 ask_on_desktop）连上数据目录里的 ask.sock，
/// 发一行请求后等在那里；这里弹卡片（web/claude-ask.html），把你点的决定写回同一条连接。
/// 连接断了 = 在终端里点过了，收起卡片；这边不写就断开 = 不替你决定，照常在终端里点。
/// 窗口从不拿键盘焦点：你正打着字时弹出来，回车、空格不会误点
final class ClaudeAsk: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private final class Request {
        let id = UUID().uuidString, fd: Int32
        var watch: DispatchSourceRead!
        var buffer = Data(), body: [String: Any]?
        var name = "", pid: Int?
        init(_ fd: Int32) { self.fd = fd }
    }
    static let width: CGFloat = 380

    private unowned let app: App
    private let path: String
    private let panel: NSPanel
    private let web: FirstClickWebView
    private var listener: DispatchSourceRead?
    private var requests: [Request] = []
    private var loaded = false
    private var waiting: [Request] { requests.filter { $0.body != nil } }

    init(_ app: App) {
        self.app = app
        path = app.root.appendingPathComponent("ask.sock").path
        panel = PetPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 160), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let config = WKWebViewConfiguration()
        web = FirstClickWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "ask")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = app.panel.collectionBehavior
        let back = NSView()
        back.wantsLayer = true
        back.layer?.backgroundColor = .black
        back.layer?.cornerRadius = 20
        back.layer?.masksToBounds = true
        panel.contentView = back
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.frame = back.bounds
        web.autoresizingMask = [.width, .height]
        back.addSubview(web)
        web.loadFileURL(app.root.appendingPathComponent("web/claude-ask.html"), allowingReadAccessTo: app.root)
        listen()
    }

    func close() {
        listener?.cancel()
        unlink(path)
        requests.forEach { $0.watch.cancel() }
        requests = []
        web.configuration.userContentController.removeScriptMessageHandler(forName: "ask")
        panel.close()
    }

    // MARK: 收请求

    private func listen() {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
        unlink(path)   // 上次退出时留下的
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0 && chmod(path, 0o600) == 0 && Darwin.listen(fd, 16) == 0
        guard ok else { app.appLog("桌面授权：开不了通道（\(String(cString: strerror(errno)))）"); Darwin.close(fd); return }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.accept(fd) }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        listener = source
    }

    private func accept(_ listening: Int32) {
        let fd = Darwin.accept(listening, nil, nil)
        guard fd >= 0 else { return }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let r = Request(fd)
        r.watch = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        r.watch.setEventHandler { [weak self, unowned r] in self?.read(r) }
        r.watch.setCancelHandler { Darwin.close(fd) }
        requests.append(r)
        r.watch.resume()
    }

    private func read(_ r: Request) {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let n = Darwin.read(r.fd, &chunk, chunk.count)
        guard n > 0 else { drop(r); return }   // 断了：在终端里点过了，或者会话关了
        r.buffer.append(contentsOf: chunk[0..<n])
        guard r.body == nil, r.buffer.last == 0x0A else { return }
        guard let body = (try? JSONSerialization.jsonObject(with: r.buffer)) as? [String: Any] else { drop(r); return }
        r.body = body
        let sessions = app.claudeSessions
        sessions.queue.async { [weak self] in
            let s = sessions.list().first { $0["id"] as? String == body["session_id"] as? String }
            DispatchQueue.main.async {
                r.name = s?["name"] as? String ?? ""
                r.pid = s?["pid"] as? Int
                self?.render()
            }
        }
    }

    private func drop(_ r: Request) {
        guard requests.contains(where: { $0 === r }) else { return }
        requests.removeAll { $0 === r }
        r.watch.cancel()
        render()
    }

    // MARK: 卡片

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true; render() }

    private func render() {
        guard loaded else { return }
        guard let r = waiting.first, let body = r.body else { panel.orderOut(nil); web.evaluateJavaScript("render(null)", completionHandler: nil); return }
        let view: [String: Any] = ["id": r.id, "name": r.name, "tool": body["tool_name"] ?? "", "input": body["tool_input"] ?? [:],
                                   "count": waiting.count, "canJump": r.pid != nil, "lang": Lang.current]
        guard let data = try? JSONSerialization.data(withJSONObject: view), let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("render(\(json))") { [weak self] h, _ in
            guard let self, let h = h as? Double, self.waiting.first === r else { return }
            self.panel.setContentSize(NSSize(width: Self.width, height: h))
            self.panel.invalidateShadow()
            self.show()
        }
    }

    var isShowing: Bool { panel.isVisible }

    /// 每次轮询也调一次：跟着桌宠走，她藏起来时一起藏（请求留着，终端里照常能点）
    func show() {
        guard !waiting.isEmpty, panel.frame.height > 1, !app.userHidden, !app.hiddenForFullscreen else { panel.orderOut(nil); return }
        guard let screen = (app.panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let o = Self.origin(size: panel.frame.size, pet: app.panel.frame, hud: app.claudeHud?.frame, screen: screen)
        if panel.frame.origin != o { panel.setFrameOrigin(o) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// 放她左边（放不下放右边），底边对齐，往上长；会话条正好在那儿就放到会话条上面。最后夹进屏幕
    static func origin(size: NSSize, pet: NSRect, hud: NSRect?, screen: NSRect) -> NSPoint {
        let x = pet.minX - size.width >= screen.minX + 6 ? pet.minX - size.width : pet.maxX
        var o = NSPoint(x: min(max(x, screen.minX + 6), screen.maxX - size.width - 6), y: pet.minY)
        if let hud, hud.intersects(NSRect(origin: o, size: size)) { o.y = hud.maxY + 6 }
        o.y = min(max(o.y, screen.minY + 6), screen.maxY - size.height - 6)
        return o
    }

    /// 网页发来 { id, act: allow / deny / terminal, input? }。id 对不上（刚换了下一张）就不算
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any], let r = waiting.first, d["id"] as? String == r.id, let act = d["act"] as? String else { return }
        app.appLog("桌面授权：\(r.body?["tool_name"] as? String ?? "") \(act)")   // 不记命令内容
        switch act {
        case "allow":
            var decision: [String: Any] = ["behavior": "allow"]
            if let input = d["input"] { decision["updatedInput"] = input }   // 选择题：原题加上答案
            reply(r, decision)
        case "deny":   // 和终端里选「No」一样：停下来等你说话
            reply(r, ["behavior": "deny", "message": "The user denied this from the desktop. Wait for their instructions.", "interrupt": true])
        default:
            if let pid = r.pid { app.jumpToClaude(pid) }
        }
        drop(r)
    }

    private func reply(_ r: Request, _ decision: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: decision) else { return }
        _ = data.withUnsafeBytes { write(r.fd, $0.baseAddress, $0.count) }
    }
}

extension App {
    var claudeAskOn: Bool { defaults.object(forKey: "claudeAsk") as? Bool ?? true }

    /// 每次轮询调一次
    func updateClaudeAsk() {
        if claudeAskOn {
            if claudeAsk == nil { claudeAsk = ClaudeAsk(self) }
            claudeAsk?.show()
        } else if let ask = claudeAsk {
            ask.close()
            claudeAsk = nil
        }
    }
}
