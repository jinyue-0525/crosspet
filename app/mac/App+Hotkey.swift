import Carbon
import Cocoa
import ServiceManagement
import WebKit

extension App {
    // MARK: 快捷键隐藏
    // 全局快捷键（默认 ⌃⌥P）：按一下藏起来，再按一下出来；点菜单栏爪印也能叫出来。藏着时 AI 干活也不出来，重开 App 恢复显示。
    // 用 Carbon 的 RegisterEventHotKey：系统级快捷键，不需要「辅助功能」权限
    static let hotkeyChoices: [(id: String, label: String, key: UInt32)] = [("p", "⌃⌥P", UInt32(kVK_ANSI_P)), ("h", "⌃⌥H", UInt32(kVK_ANSI_H))]
    var hideHotkey: String { defaults.string(forKey: "hideHotkey") ?? "p" }
    var hotkeyLabel: String? { Self.hotkeyChoices.first { $0.id == hideHotkey }?.label }

    func registerHotKey() {
        if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
        hotkeyFailed = false
        guard let choice = Self.hotkeyChoices.first(where: { $0.id == hideHotkey }) else { return }
        installHotKeyHandler()
        hotKeyRef = register(1, choice.key)
        hotkeyFailed = hotKeyRef == nil   // 被别的程序占了
    }

    // 会话快捷键：⌃⌥J 跳到在等你的会话，一直占着；⌃⌥Y 允许、⌃⌥N 拒绝，只在授权卡片出来时占着
    enum SessionKey: UInt32 { case jump = 2, allow, deny }
    var sessionKeysOn: Bool { defaults.object(forKey: "sessionKeys") as? Bool ?? true }

    func setSessionKey(_ key: SessionKey, _ on: Bool) {
        let on = on && sessionKeysOn
        if !on, let r = sessionKeyRefs.removeValue(forKey: key.rawValue) { UnregisterEventHotKey(r) }
        guard on, sessionKeyRefs[key.rawValue] == nil else { return }
        installHotKeyHandler()
        let code = [SessionKey.jump: kVK_ANSI_J, .allow: kVK_ANSI_Y, .deny: kVK_ANSI_N][key]!
        sessionKeyRefs[key.rawValue] = register(key.rawValue, UInt32(code))
        if sessionKeyRefs[key.rawValue] == nil { appLog("会话快捷键 \(key) 被别的程序占了") }
    }

    private func pressed(_ id: UInt32) {
        switch SessionKey(rawValue: id) {
        case .jump: claudeHud?.jumpNext()
        case .allow: claudeAsk?.press("allow")
        case .deny: claudeAsk?.press("deny")
        case nil: toggleHidden()
        }
    }

    private func register(_ id: UInt32, _ key: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        RegisterEventHotKey(key, UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x43505431), id: id), GetApplicationEventTarget(), 0, &ref)   // 'CPT1'
        return ref
    }

    private func installHotKeyHandler() {
        if !hotKeyHandlerInstalled {
            hotKeyHandlerInstalled = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
                guard let data else { return noErr }
                let app = Unmanaged<App>.fromOpaque(data).takeUnretainedValue()
                var key = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
                DispatchQueue.main.async { app.pressed(key.id) }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        }
    }

    /// 快捷键、菜单「暂时隐藏 / 取消隐藏」：只要她现在藏着（不管是你藏的还是因为全屏自动收的）就叫出来，不然藏起来。
    /// 以前只看是不是你藏的：全屏时她已经自动收着，这时按快捷键想叫她，反而记成「你要藏」，退出全屏也不出来（1.4.1 用户反馈）
    @objc func toggleHidden() { setUserHidden(!(userHidden || hiddenForFullscreen)) }
    func setUserHidden(_ hidden: Bool) {
        petVisibility = hidden ? .manual : .visible
        if hidden { closeNotebook() }   // 藏起来：小本子也收起
        if !hidden {
            fullscreenOverride = true; hiddenForFullscreen = false   // 你主动叫她：全屏时也先出来
            if layerMode == "ai" { panel.level = .floating }
            panel.orderFrontRegardless()
            if layerMode == "normal" { orderBelowFrontWindow() }
        }
        syncCompanionWindows()   // 一次全藏 / 全叫出来（主桌宠先排好前后，额外那几只排在她后面）
        updatePageHidden()
    }

}
