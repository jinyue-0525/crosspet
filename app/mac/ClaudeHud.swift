import Cocoa
import WebKit

/// Claude 会话条：跟在主桌宠旁边的黑胶囊，写着最要紧的那个 Claude Code 会话在做什么；鼠标移上去展开成面板，一行一个会话，点一行跳回它的终端。
/// 这里只管窗口、位置和取数据；显示哪些、怎么写在 web/claude-hud.html。
/// 图钉（hudPinned）：钉住就一直展开；没钉时只在有会话干活、等你、刚干完时出来
final class ClaudeHud: NSResponder, WKNavigationDelegate {
    private unowned let app: App
    private var source: ClaudeSessions { app.claudeSessions }
    private let panel: NSPanel
    private let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 340 + 2 * margin, height: 460))
    private let drag = DragView()
    private var loaded = false, busy = false, dragging = false
    private var rows = 0, readAt = Date.distantPast
    private var list: [[String: Any]] = [], quota: [String: Any]?
    private static let margin: CGFloat = 14   // 四周留给光圈的边（claude-hud.html 里也是 14）
    private var pill = NSSize(width: 200, height: 44), full = NSSize(width: 340, height: 44)
    private var hovering = false, leftAt = Date.distantPast
    private var open: Bool { hovering || defaults.bool(forKey: "hudPinned") }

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
        // 和桌宠一样：上面盖一层收鼠标，拖动、点击都由它转给网页（不激活的窗口里网页收不到第一下点击）
        drag.originKey = "hudOrigin"
        drag.onDragStart = { [weak self] in self?.dragging = true }
        drag.onClick = { [weak self] p, _ in self?.clicked(p) }
        drag.onMenu = { [weak self] e in self?.showMenu(e) }
        drag.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        // 网页一直是展开后的大小，窗口只露出其中一块：展开、收起时网页不用重排
        let content = panel.contentView!
        drag.frame = content.bounds
        drag.autoresizingMask = [.width, .height]
        for v in [web, drag] { content.addSubview(v) }
        NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSWindow.didMoveNotification, object: app.panel)
    }
    required init?(coder: NSCoder) { fatalError() }

    func close() {
        NotificationCenter.default.removeObserver(self)
        web.stopLoading()
        panel.close()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true; readAt = .distantPast }

    // MARK: 刷新（跟着外壳 0.3 秒一次的轮询，数据一秒读一次）

    func tick() {
        if dragging {
            if NSEvent.pressedMouseButtons & 1 != 0 { return }
            dragging = false
            defaults.set(Self.offset(hud: shape, pet: app.panel.frame), forKey: "hudOffset")
            place()
        }
        if hovering, !panel.frame.contains(NSEvent.mouseLocation) {   // 移开半秒再收，手抖一下不算
            if Date().timeIntervalSince(leftAt) > 0.5 { hovering = false; draw() }
        } else { leftAt = Date() }
        let hidden = app.userHidden || app.hiddenForFullscreen || app.screensAsleep
        if hidden { panel.orderOut(nil); return }
        show()
        guard loaded, !busy, Date().timeIntervalSince(readAt) >= 1 else { return }
        busy = true
        readAt = Date()
        source.queue.async { [weak self] in
            guard let source = self?.source else { return }
            let list = source.list(), quota = source.quota()
            DispatchQueue.main.async { self?.busy = false; self?.list = list; self?.quota = quota; self?.draw() }
        }
    }

    private func draw() {
        let spot = spot()
        let view: [String: Any] = ["sessions": list, "quota": quota ?? NSNull(), "pinned": defaults.bool(forKey: "hudPinned"), "open": open, "align": spot.align, "up": spot.up, "lang": Lang.current]
        guard loaded, let data = try? JSONSerialization.data(withJSONObject: view), let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("render(\(json))") { [weak self] r, _ in
            guard let self, let d = r as? [String: Any], let n = d["rows"] as? Int, let p = d["pill"] as? [Double], let f = d["panel"] as? [Double] else { return }
            self.rows = n
            self.pill = NSSize(width: p[0], height: p[1])
            self.full = NSSize(width: f[0], height: f[1])
            // 变大先撑开窗口，变小等网页收完再缩
            let now = self.shape.size, next = self.open ? self.full : self.pill
            if next.width >= now.width, next.height >= now.height { self.place() } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in self?.place() }
            }
            self.show()
        }
    }

    private func show() {
        guard rows > 0 || defaults.bool(forKey: "hudPinned"), !app.userHidden, !app.hiddenForFullscreen else { hovering = false; panel.orderOut(nil); return }
        if panel.level != app.panel.level { panel.level = app.panel.level }
        if !panel.isVisible { place(); panel.orderFrontRegardless() }
    }

    // MARK: 位置（记的是和桌宠的相对位置，拖她时一起走）

    /// 展开后该在哪，和收起时靠哪个角：在她左边就靠右、右边就靠左，上下看是往上长还是往下长
    private func spot() -> (full: NSRect, align: String, up: Bool) {
        let pet = app.panel.frame, offset = defaults.array(forKey: "hudOffset") as? [Double]
        guard let screen = (app.panel.screen ?? NSScreen.main)?.visibleFrame else { return (NSRect(origin: pet.origin, size: full), "center", true) }
        let r = NSRect(origin: Self.origin(size: full, pet: pet, offset: offset, screen: screen), size: full)
        let align = r.maxX <= pet.midX ? "right" : r.minX >= pet.midX ? "left" : "center"
        return (r, align, offset.map { $0[2] == 1 } ?? (r.midY > pet.minY))
    }

    @objc private func place() {
        guard !dragging else { return }
        let s = spot(), size = open ? full : pill
        let x = s.align == "right" ? s.full.maxX - size.width : s.align == "left" ? s.full.minX : s.full.midX - size.width / 2
        let frame = NSRect(x: x, y: s.up ? s.full.minY : s.full.maxY - size.height, width: size.width, height: size.height).insetBy(dx: -Self.margin, dy: -Self.margin)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        web.setFrameOrigin(NSPoint(x: s.align == "right" ? frame.width - web.frame.width : s.align == "left" ? 0 : (frame.width - web.frame.width) / 2,
                                   y: s.up ? 0 : frame.height - web.frame.height))
    }

    /// 看得见的那块（不算光圈的边）
    private var shape: NSRect { panel.frame.insetBy(dx: Self.margin, dy: Self.margin) }

    /// [横向：两者中线的距离, 纵向, 1 在她上半边 / 0 在下半边]。在上面时记下沿、在下面时记上沿，行数变了往外长，不盖住她
    static func offset(hud: NSRect, pet: NSRect) -> [Double] {
        let above = hud.midY > pet.midY
        return [hud.midX - pet.midX, (above ? hud.minY : hud.maxY) - pet.minY, above ? 1 : 0]
    }

    /// 没拖过：放在名牌下面；下面放不下就放她左边（左边也放不下放右边），底边对齐。最后夹进屏幕
    static func origin(size: NSSize, pet: NSRect, offset: [Double]?, screen: NSRect) -> NSPoint {
        var o: NSPoint
        if let v = offset, v.count == 3 {
            o = NSPoint(x: pet.midX + v[0] - size.width / 2, y: pet.minY + v[1] - (v[2] == 1 ? 0 : size.height))
        } else if pet.minY - 6 - size.height >= screen.minY {
            o = NSPoint(x: pet.midX - size.width / 2, y: pet.minY - 6 - size.height)
        } else {
            o = NSPoint(x: pet.minX - size.width >= screen.minX ? pet.minX - size.width : pet.maxX, y: pet.minY)
        }
        o.x = min(max(o.x, screen.minX + 6), screen.maxX - size.width - 6)
        o.y = min(max(o.y, screen.minY + 6), screen.maxY - size.height - 6)
        return o
    }

    // MARK: 鼠标

    private func at(_ p: NSPoint) -> String { String(format: "%.1f, %.1f", p.x - web.frame.minX, web.frame.maxY - p.y) }

    override func mouseMoved(with event: NSEvent) { web.evaluateJavaScript("hover(\(at(drag.convert(event.locationInWindow, from: nil))))", completionHandler: nil) }
    override func mouseEntered(with event: NSEvent) {
        if !hovering, app.claudeAsk?.isShowing != true { hovering = true; leftAt = Date(); draw() }   // 授权卡片就在它上面，这时不展开盖住
        mouseMoved(with: event)
    }
    override func mouseExited(with event: NSEvent) { web.evaluateJavaScript("hover(-1, -1)", completionHandler: nil) }

    private func clicked(_ p: NSPoint) {
        web.evaluateJavaScript("hit(\(at(p)))") { [weak self] r, _ in
            guard let self else { return }
            if r as? String == "pin" { self.togglePin() }
            if let pid = r as? Int { self.app.jumpToClaude(pid) }
        }
    }

    var frame: NSRect? { panel.isVisible ? shape : nil }

    @objc private func togglePin() {
        defaults.set(!defaults.bool(forKey: "hudPinned"), forKey: "hudPinned")
        draw()
    }
    @objc private func resetPlace() { defaults.removeObject(forKey: "hudOffset"); draw() }
    @objc private func turnOff() { app.setClaudeHud(false) }

    private func showMenu(_ event: NSEvent) {
        let menu = NSMenu()
        for (title, action) in [("一直展开", #selector(togglePin)), ("回到她旁边", #selector(resetPlace)), ("关掉会话条", #selector(turnOff))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        menu.items[0].state = defaults.bool(forKey: "hudPinned") ? .on : .off
        NSMenu.popUpContextMenu(menu.inLanguage(), with: event, for: drag)
    }
}

extension App {
    var claudeHudOn: Bool { defaults.object(forKey: "claudeHud") as? Bool ?? true }

    func setClaudeHud(_ on: Bool) {
        defaults.set(on, forKey: "claudeHud")
        updateClaudeHud()
        pushSettings()
    }

    func jumpToClaude(_ pid: Int) {
        claudeSessions.queue.async { [weak self] in
            guard let self else { return }
            let ok = self.claudeSessions.jump(pid_t(pid))
            DispatchQueue.main.async {
                self.appLog("跳到 Claude 会话窗口\(ok ? "" : "，没找到")")
                if !ok { self.js("say('没找到这个会话的窗口')") }
            }
        }
    }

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
