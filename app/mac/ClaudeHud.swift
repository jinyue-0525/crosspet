import Cocoa
import WebKit

/// Claude 会话牌：她脚下那块牌子（画在她自己的网页里，index.html 的 setPlate）写着最要紧的会话和额度；
/// 鼠标停上去，从她身边冒出面板（web/claude-hud.html），一行一个会话，点一行跳回它的终端。
/// 这里取数据、交给她的网页，管面板的开合和位置。图钉（hudPinned）：钉住就一直开着
final class ClaudeHud: NSResponder, WKNavigationDelegate {
    /// 牌子在谁脚下：主桌宠；主桌宠不是 Claude、旁边站着显示额度的 Claude 时在那只脚下
    struct Host {
        let web: WKWebView, panel: NSPanel, character: String, zoom: CGFloat
    }
    static let margin: CGFloat = 14   // 四周留给尖角和影子的边（pet-card.css 里也是 14）
    private static let width: CGFloat = 340

    private unowned let app: App
    private var source: ClaudeSessions { app.claudeSessions }
    private let panel: NSPanel
    private let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width + 2 * margin, height: 480))
    private let mouse = CardMouse()
    private var loaded = false, busy = false, readAt = Date.distantPast
    private var list: [[String: Any]] = [], quota: [String: Any]?
    private weak var fedWeb: WKWebView?
    fileprivate var plate: CGRect?                   // 牌子在她画布上的位置
    private var height: CGFloat = 120
    private var hovering = false, enteredAt: Date?, leftAt = Date.distantPast
    private var hot: Int?, hotAt = Date.distantPast  // 鼠标停在哪个会话上、从什么时候起
    private var open: Bool { (hovering || defaults.bool(forKey: "hudPinned")) && app.claudeAsk?.isShowing != true && !hidden }
    private var hidden: Bool { app.userHidden || app.hiddenForFullscreen || app.screensAsleep }

    init(_ app: App) {
        self.app = app
        panel = PetPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 72), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = app.panel.collectionBehavior
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.loadFileURL(app.root.appendingPathComponent("web/claude-hud.html"), allowingReadAccessTo: app.root)
        // 上面盖一层收鼠标，点击、移动都由它转给网页（不激活的窗口里网页收不到第一下点击）
        mouse.onClick = { [weak self] p in self?.clicked(p) }
        mouse.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        let content = panel.contentView!
        web.frame = content.bounds
        mouse.frame = content.bounds
        for v in [web, mouse] { v.autoresizingMask = [.width, .height]; content.addSubview(v) }
        NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSWindow.didMoveNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    func close() {
        NotificationCenter.default.removeObserver(self)
        fedWeb?.evaluateJavaScript("setPlate(null); lookAside(0)", completionHandler: nil)
        web.stopLoading()
        panel.close()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true; readAt = .distantPast }

    private var host: Host { app.cardHost }
    /// 让牌子的主人做点什么
    func js(_ code: String) { host.web.evaluateJavaScript(code, completionHandler: nil) }

    // MARK: 刷新（跟着外壳 0.3 秒一次的轮询，数据一秒读一次）

    func tick() {
        if let hot, hovering, Date().timeIntervalSince(hotAt) > 0.6 { self.hot = nil; js("sessionPeek(\(hot))") }
        if hidden { hovering = false; show() }
        guard !hidden, loaded, !busy, Date().timeIntervalSince(readAt) >= 1 else { return }
        busy = true
        readAt = Date()
        app.claudeQuota.tick(app)
        source.queue.async { [weak self] in
            guard let source = self?.source else { return }
            let list = source.list(), quota = source.quota()
            DispatchQueue.main.async { self?.busy = false; self?.list = list; self?.quota = quota; self?.feed(); self?.draw() }
        }
    }

    /// 会话交给她的网页画在牌子上，拿回牌子的位置
    private func feed() {
        let h = host
        if let old = fedWeb, old !== h.web { old.evaluateJavaScript("setPlate(null); lookAside(0)", completionHandler: nil) }
        fedWeb = h.web
        // 停下的会话（按了 Esc、在桌面上点了拒绝）没有钩子报信：告诉每只桌宠，别还停在干活、等你的样子
        let idle = list.filter { $0["status"] as? String == "idle" }.map { ["id": $0["id"]!, "since": $0["since"]!] }
        if let json = Self.json(["idle": idle]) { app.js("settleSessions(\(json).idle)"); app.companionsJS("settleSessions(\(json).idle)") }
        guard let json = Self.json(["sessions": list, "quota": quota ?? NSNull()]) else { return }
        h.web.evaluateJavaScript("setPlate(\(json))") { [weak self] r, _ in
            self?.plate = (r as? [Double]).map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
            self?.lift(h)
        }
    }

    /// 牌子被程序坞挡住（或伸出屏幕底边）：她往上挪到刚好露出来
    private func lift(_ h: Host) {
        guard NSEvent.pressedMouseButtons == 0, let mark = app.plateFrame(h), let floor = h.panel.screen?.visibleFrame.minY, mark.minY < floor else { return }
        h.panel.setFrame(h.panel.frame.offsetBy(dx: 0, dy: (floor - mark.minY + 2).rounded(.up)), display: true, animate: true)
    }

    // MARK: 快捷键 ⌃⌥J：去下一个在等你、出错了、干完没看过的会话

    private var jumped: Int?
    func jumpNext() {
        let rank = { (s: [String: Any]) -> Int? in s["status"] as? String == "waiting" ? 0 : s["done"] as? String == "bad" ? 1 : s["done"] != nil ? 2 : nil }
        let due = list.filter { rank($0) != nil }.sorted { (rank($0)!, $0["since"] as? Double ?? 0) < (rank($1)!, $1["since"] as? Double ?? 0) }.compactMap { $0["pid"] as? Int }
        guard let pid = due.first(where: { $0 != jumped }) ?? due.first else { js("tell('none')"); return }
        jumped = pid
        app.jumpToClaude(pid)
    }
    func refresh() { readAt = .distantPast }

    private func draw() {
        let h = host, at = app.beside(size: NSSize(width: Self.width, height: height), host: h)
        let view: [String: Any] = ["sessions": list, "quota": quota ?? NSNull(), "pinned": defaults.bool(forKey: "hudPinned"), "open": open,
                                   "left": at.left, "tail": at.tail, "accent": app.accents[h.character] ?? "#e0b48a", "lang": Lang.current]
        guard loaded, let json = Self.json(view) else { return }
        web.evaluateJavaScript("render(\(json))") { [weak self] r, _ in
            guard let self, let height = r as? Double else { return }
            self.height = height
            self.show()
        }
    }

    private func show() {
        guard open else {
            if panel.isVisible { DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in if let self, !self.open { self.panel.orderOut(nil) } } }   // 等网页淡出
            return
        }
        let level = host.panel.level
        if panel.level != level { panel.level = level }
        place()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private static func json(_ o: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: o)).flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: 位置

    @objc private func place() {
        guard open else { return }
        let frame = app.beside(size: NSSize(width: Self.width, height: height), host: host).rect.insetBy(dx: -Self.margin, dy: -Self.margin)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    // MARK: 鼠标

    /// 每 0.05 秒看一次：停在牌子上打开面板；离开牌子和面板一小会儿再收，手抖一下不算
    func track() {
        let p = NSEvent.mouseLocation, now = Date()
        guard let mark = app.plateFrame(host), !hidden else { return }
        if mark.contains(p) || (hovering && panel.frame.contains(p)) {
            leftAt = now
            if hovering || NSEvent.pressedMouseButtons != 0 { enteredAt = nil; return }
            if let at = enteredAt { if now.timeIntervalSince(at) > 0.15 { setHovering(true) } } else { enteredAt = now }
        } else {
            enteredAt = nil
            if hovering, now.timeIntervalSince(leftAt) > 0.45 { setHovering(false) }
        }
    }
    private func setHovering(_ on: Bool) {
        hovering = on
        hot = nil
        draw()
        js("lookAside(\(on && open ? (app.beside(size: NSSize(width: Self.width, height: height), host: host).left ? -1 : 1) : 0))")
    }

    private func at(_ p: NSPoint) -> String { String(format: "%.1f, %.1f", p.x, mouse.bounds.height - p.y) }

    private var under: Int?
    override func mouseMoved(with event: NSEvent) {
        web.evaluateJavaScript("hover(\(at(mouse.convert(event.locationInWindow, from: nil))))") { [weak self] r, _ in
            guard let self, r as? Int != self.under else { return }
            self.under = r as? Int
            self.hot = self.under; self.hotAt = Date()
        }
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { under = nil; hot = nil; web.evaluateJavaScript("hover(-1, -1)", completionHandler: nil) }

    private func clicked(_ p: NSPoint) {
        web.evaluateJavaScript("hit(\(at(p)))") { [weak self] r, _ in
            guard let self else { return }
            switch r as? String {
            case "pin": defaults.set(!defaults.bool(forKey: "hudPinned"), forKey: "hudPinned"); self.draw()
            case "more": self.draw()
            case "seen": self.source.queue.async { self.source.markSeen(nil) }; self.refresh()
            default: break
            }
            if let pid = r as? Int { self.app.jumpToClaude(pid) }
        }
    }
}

/// 盖在卡片网页上收鼠标的一层（DragView 会拖窗口，这里不要）
final class CardMouse: NSView {
    var onClick: ((NSPoint) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClick?(convert(event.locationInWindow, from: nil)) }
}

extension App {
    var claudeHudOn: Bool { defaults.object(forKey: "claudeHud") as? Bool ?? true }

    func setClaudeHud(_ on: Bool) {
        defaults.set(on, forKey: "claudeHud")
        setSessionKey(.jump, on)
        updateClaudeHud()
        pushSettings()
    }

    var cardHost: ClaudeHud.Host {
        if currentId != "claude", let c = companions.values.first(where: { $0.character == "claude" && $0.quota && $0.ready }) {
            return ClaudeHud.Host(web: c.web, panel: c.panel, character: "claude", zoom: c.panel.frame.width / c.pageSize.width)
        }
        return ClaudeHud.Host(web: web, panel: panel, character: currentId ?? "claude", zoom: panel.frame.width / pageSize.width)
    }

    /// 牌子在屏幕上的位置
    func plateFrame(_ h: ClaudeHud.Host) -> NSRect? {
        claudeHud?.plate.map { NSRect(x: h.panel.frame.minX + $0.minX * h.zoom, y: h.panel.frame.maxY - $0.maxY * h.zoom, width: $0.width * h.zoom, height: $0.height * h.zoom) }
    }

    /// 面板、授权卡片放她左边，放不下放右边；底边和牌子对齐，往上长。返回看得见的那块在哪、尖角离底边多高（对着牌子）
    func beside(size: NSSize, host h: ClaudeHud.Host) -> (rect: NSRect, left: Bool, tail: CGFloat) {
        let pet = h.panel.frame, screen = (h.panel.screen ?? NSScreen.main)?.visibleFrame ?? pet
        let mark = plateFrame(h) ?? NSRect(x: pet.midX, y: pet.minY + 30 * h.zoom, width: 0, height: 20 * h.zoom)
        let left = pet.minX - size.width >= screen.minX + 6
        var o = NSPoint(x: left ? pet.minX - size.width : pet.maxX, y: mark.minY)
        o.x = min(max(o.x, screen.minX + 6), screen.maxX - size.width - 6)
        o.y = min(max(o.y, screen.minY + 6), screen.maxY - size.height - 6)
        return (NSRect(origin: o, size: size), left, min(max(mark.midY - o.y, 22), max(22, size.height - 22)))
    }

    func jumpToClaude(_ pid: Int) {
        claudeSessions.queue.async { [weak self] in
            guard let self else { return }
            let ok = self.claudeSessions.jump(pid_t(pid))
            if ok { self.claudeSessions.markSeen(pid) }
            DispatchQueue.main.async {
                self.claudeHud?.refresh()
                self.appLog("跳到 Claude 会话窗口\(ok ? "" : "，没找到")")
                self.petJS(ok ? "sessionJump()" : "say('没找到这个会话的窗口')")
            }
        }
    }

    /// 让牌子的主人做点什么；会话牌关着就是主桌宠
    func petJS(_ code: String) { if let hud = claudeHud { hud.js(code) } else { js(code) } }

    /// 每次轮询调一次
    func updateClaudeHud() {
        if claudeHudOn {
            if claudeHud == nil { claudeHud = ClaudeHud(self) }
            claudeHud?.tick()
        } else if let hud = claudeHud {
            hud.close()
            claudeHud = nil
        }
    }
}
