import Cocoa
import WebKit

/// Claude 会话条：跟在主桌宠旁边的小窗，一行一个 Claude Code 会话（在做什么、上下文多大、多久了），点一行跳回它的终端。
/// 这里只管窗口、位置和取数据；显示哪些、怎么写在 web/claude-hud.html。
/// 图钉（hudPinned）：钉住就一直显示全部会话；没钉时只在有会话干活、等你、刚干完时出来
final class ClaudeHud: NSResponder, WKNavigationDelegate {
    private unowned let app: App
    private var source: ClaudeSessions { app.claudeSessions }
    private let panel: NSPanel
    private let glass = NSVisualEffectView()
    private let web = WKWebView()
    private let drag = DragView()
    private var loaded = false, busy = false, dragging = false
    private var rows = 0, readAt = Date.distantPast

    init(_ app: App) {
        self.app = app
        panel = PetPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 40), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = app.panel.collectionBehavior
        glass.material = .popover
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 12
        glass.layer?.masksToBounds = true
        panel.contentView = glass
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.loadFileURL(app.root.appendingPathComponent("web/claude-hud.html"), allowingReadAccessTo: app.root)
        // 和桌宠一样：上面盖一层收鼠标，拖动、点击都由它转给网页（不激活的窗口里网页收不到第一下点击）
        drag.originKey = "hudOrigin"
        drag.onDragStart = { [weak self] in self?.dragging = true }
        drag.onClick = { [weak self] p, _ in self?.clicked(p) }
        drag.onMenu = { [weak self] e in self?.showMenu(e) }
        drag.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        for v in [web, drag] { v.frame = glass.bounds; v.autoresizingMask = [.width, .height]; glass.addSubview(v) }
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
            defaults.set(Self.offset(hud: panel.frame, pet: app.panel.frame), forKey: "hudOffset")
        }
        let hidden = app.userHidden || app.hiddenForFullscreen || app.screensAsleep
        if hidden { panel.orderOut(nil); return }
        show()
        guard loaded, !busy, Date().timeIntervalSince(readAt) >= 1 else { return }
        busy = true
        readAt = Date()
        source.queue.async { [weak self] in
            guard let list = self?.source.list() else { return }
            DispatchQueue.main.async { self?.render(list) }
        }
    }

    private func render(_ list: [[String: Any]]) {
        let view: [String: Any] = ["sessions": list, "pinned": defaults.bool(forKey: "hudPinned"), "lang": Lang.current]
        guard let data = try? JSONSerialization.data(withJSONObject: view), let json = String(data: data, encoding: .utf8) else { busy = false; return }
        web.evaluateJavaScript("render(\(json))") { [weak self] r, _ in
            guard let self else { return }
            self.busy = false
            guard let size = r as? [String: Double], let h = size["h"], let n = size["rows"] else { return }
            self.rows = Int(n)
            if self.panel.frame.height != CGFloat(h), !self.dragging {
                self.panel.setContentSize(NSSize(width: 340, height: h))
                self.panel.invalidateShadow()
                self.place()
            }
            self.show()
        }
    }

    private func show() {
        guard rows > 0, !app.userHidden, !app.hiddenForFullscreen else { panel.orderOut(nil); return }
        if panel.level != app.panel.level { panel.level = app.panel.level }
        if !panel.isVisible { place(); panel.orderFrontRegardless() }
    }

    // MARK: 位置（记的是和桌宠的相对位置，拖她时一起走）

    @objc private func place() {
        guard !dragging, let screen = app.panel.screen ?? NSScreen.main else { return }
        panel.setFrameOrigin(Self.origin(size: panel.frame.size, pet: app.panel.frame, offset: defaults.array(forKey: "hudOffset") as? [Double], screen: screen.visibleFrame))
    }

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

    private func at(_ p: NSPoint) -> String { String(format: "%.1f, %.1f", p.x, drag.bounds.height - p.y) }

    override func mouseMoved(with event: NSEvent) { web.evaluateJavaScript("hover(\(at(drag.convert(event.locationInWindow, from: nil))))", completionHandler: nil) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { web.evaluateJavaScript("hover(-1, -1)", completionHandler: nil) }

    private func clicked(_ p: NSPoint) {
        web.evaluateJavaScript("hit(\(at(p)))") { [weak self] r, _ in
            guard let self else { return }
            if r as? String == "pin" { self.togglePin() }
            if let pid = r as? Int { self.app.jumpToClaude(pid) }
        }
    }

    var frame: NSRect? { panel.isVisible ? panel.frame : nil }

    @objc private func togglePin() {
        defaults.set(!defaults.bool(forKey: "hudPinned"), forKey: "hudPinned")
        readAt = .distantPast
    }
    @objc private func resetPlace() { defaults.removeObject(forKey: "hudOffset"); place() }
    @objc private func turnOff() { app.setClaudeHud(false) }

    private func showMenu(_ event: NSEvent) {
        let menu = NSMenu()
        for (title, action) in [("一直显示全部会话", #selector(togglePin)), ("回到她旁边", #selector(resetPlace)), ("关掉会话条", #selector(turnOff))] {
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
