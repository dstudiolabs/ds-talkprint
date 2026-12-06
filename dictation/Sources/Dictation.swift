// Диктовка: зажали клавишу — говорите, отпустили — слова вылетают из капсулы и ложатся у курсора.
//
// Клавиша с другой клавишей (⌥+стрелка, ⌥+буква) диктовку не запускает. Esc или любая клавиша во время записи — отмена.
// В поля паролей не пишем. Печатаем по слову, если видим текстовое поле; иначе вставляем целиком ⌘V и возвращаем
// буфер обмена (все типы содержимого). Ушли в другую программу — остаток текста в буфер, чужое поле не трогаем.
// Основа — DictationModule.swift из Помощника DStudio (клавиша выбирается, языки любые, без меню Помощника).
import AppKit
import ApplicationServices
import AVFoundation
import Carbon

let DICT_TAG: Int64 = 0xD57D1C

@MainActor
final class DictController: NSObject, ObservableObject {
    static let shared = DictController()
    enum State: String { case idle, armed, listening, finishing }

    @Published private(set) var state: State = .idle { didSet { if state != oldValue { stateSince = Date(); onState?(state) } } }
    @Published private(set) var lastText = ""
    @Published private(set) var lastLang = ""
    @Published private(set) var lastError: String?
    @Published private(set) var tapActive = false
    var onState: ((State) -> Void)?

    private var stateSince = Date()
    private let overlay = DictOverlay()
    private var tap: CFMachPort?
    private var arm: Timer?
    private var session: RecSession?
    private var guardTimer: Timer?
    private var retry: Timer?
    private var caretPoint = CGPoint.zero
    private var caretTimer: Timer?
    private var target: pid_t = 0
    private let ax = DispatchQueue(label: "ua.dstudio.dictation.ax")
    private var token = 0
    private var rightSide = false
    /// тестовый режим: события клавиш подаются хуком, ничего не вставляем в чужие программы
    var simulated = false
    /// тестовый режим: вместо микрофона — звук из файла
    var testAudio: URL?
    private(set) var deliveredForTest: [String] = []

    var prefs: DictPrefs { DictPrefs.shared }
    var trusted: Bool { Kit.shared.permissions.isGranted("accessibility") }
    var micOK: Bool { Kit.shared.permissions.isGranted("microphone") }

    func start() {
        DictSound.prepare()
        startGuard()
        if prefs.on { enable() }
    }

    func onToggle() { prefs.on ? enable() : disable() }

    // MARK: включение

    private func enable() {
        guard !Kit.shared.isTest || ProcessInfo.processInfo.environment["DICT_REAL_TAP"] == "1" else { return }   // при проверке клавиатуру не слушаем
        installTap()
        if tap == nil { watchAccess() }
    }

    /// разрешение дали в настройках — подхватываем сами, без перезапуска
    private func watchAccess() {
        retry?.invalidate()
        retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.prefs.on else { t.invalidate(); return }
                if AXIsProcessTrusted() { self.installTap() }
                if self.tap != nil { t.invalidate() }
            }
        }
    }

    private func installTap() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.leftMouseDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, type, e, ref in
            if let ref {
                let c = Unmanaged<DictController>.fromOpaque(ref).takeUnretainedValue()
                let flags = e.flags, key = e.getIntegerValueField(.keyboardEventKeycode), tag = e.getIntegerValueField(.eventSourceUserData)
                MainActor.assumeIsolated { c.event(type, flags: flags, key: key, tag: tag) }
            }
            return Unmanaged.passUnretained(e)
        }, userInfo: me) else { return }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tapActive = true
    }

    private func disable() {
        cancel()
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t); tap = nil }
        tapActive = false
        retry?.invalidate()
    }

    // MARK: клавиша

    /// Событие клавиатуры (из перехвата или из проверки)
    func event(_ type: CGEventType, flags f: CGEventFlags, key: Int64, tag: Int64 = 0) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }; return }
        if tag == DICT_TAG { return }
        let k = prefs.key
        switch type {
        case .flagsChanged:
            let all: CGEventFlags = [.maskCommand, .maskControl, .maskShift, .maskAlternate, .maskSecondaryFn]
            let others = all.subtracting(k.flag)
            let alone = f.contains(k.flag) && f.intersection(others).isEmpty
            if alone, k.codes.contains(key), state == .idle { rightSide = [61, 54, 62].contains(key); armNow() }
            else if state == .armed, !alone { disarm() }
            else if state == .listening, !f.contains(k.flag) { finish() }
            else if state == .listening, !alone { cancel() }
        case .keyDown:
            if state == .armed { disarm() } else if state == .listening { cancel() }
        case .leftMouseDown:
            if state == .armed { disarm() }
        default: break
        }
    }

    /// Сторож от зависания: игра или полноэкранная программа может «съесть» отпускание клавиши
    private func startGuard() {
        guardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.simulated else { return }
                let held = CGEventSource.flagsState(.combinedSessionState).contains(self.prefs.key.flag)
                let age = Date().timeIntervalSince(self.stateSince)
                switch self.state {
                case .armed where !held || age > 3: self.disarm()
                case .listening where !held && age > 0.5: self.finish()
                case .finishing where age > 60:
                    self.token += 1; self.session = nil; self.state = .idle; self.stopCaret()
                    WhisperRuntime.shared.abort()
                    self.overlay.scene?.message(L("hud.failed"), self.overlay.now)
                default: break
                }
            }
        }
    }

    private func armNow() {
        state = .armed
        arm = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.listen() } }
    }
    private func disarm() { arm?.invalidate(); arm = nil; if state == .armed { state = .idle } }

    // MARK: ход диктовки

    private func screenNow() -> NSScreen {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private var showHUD: Bool { !Kit.shared.isTest || ProcessInfo.processInfo.environment["DICT_SHOW_HUD"] == "1" }

    private func listen() {
        guard state == .armed else { return }
        arm = nil
        let sc: DictScene? = showHUD ? overlay.prepare(on: screenNow()) : nil
        if !simulated, IsSecureEventInputEnabled() { state = .idle; sc?.message(L("hud.password"), overlay.now); return }
        guard let mode = Recognizer.shared.effective else {
            state = .idle; sc?.message(L("hud.noengine"), overlay.now); lastError = L("hud.noengine")
            if !Kit.shared.isTest { Kit.shared.showSettings("recognition") }
            return
        }
        if !simulated, !micOK, testAudio == nil { state = .idle; sc?.message(L("hud.nomic"), overlay.now); return }
        let langs = prefs.languages(rightSide: rightSide)
        let useApple = mode == .apple || prefs.livePreview
        let s = RecSession(langs: langs, useApple: useApple, prefer: lastLang.isEmpty ? langs[0] : lastLang)
        s.onText = { [weak self] t in DispatchQueue.main.async { MainActor.assumeIsolated { guard let self, self.state == .listening else { return }; self.overlay.scene?.setText(t, self.overlay.now) } } }
        s.onLevel = { [weak self] v in DispatchQueue.main.async { MainActor.assumeIsolated { self?.overlay.scene?.setLevel(CGFloat(v)) } } }
        if let f = testAudio {
            Task.detached { try? await s.feedFile(f) }
        } else {
            do { try s.start() } catch { state = .idle; sc?.message(L("hud.micfail"), overlay.now); lastError = L("hud.micfail"); return }
        }
        session = s
        state = .listening
        token += 1
        target = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let hint = langs.count == 1 && !prefs.lang2.isEmpty ? L("hud.listening.lang", langs[0].uppercased()) : L("hud.listening")
        sc?.begin(overlay.now, hint: hint)
        sound(.start)
    }

    private func sound(_ s: DictSound) { if prefs.sounds && !Kit.shared.isTest { s.play() } }

    func cancel() {
        disarm()
        guard state == .listening || state == .finishing else { return }
        token += 1
        session?.cancel()
        session = nil; state = .idle
        stopCaret()
        sound(.cancel)
        overlay.scene?.cancel(overlay.now)
    }

    private func finish() {
        guard state == .listening, let s = session else { return }
        state = .finishing
        sound(.end)
        let my = token
        overlay.scene?.setLevel(0)
        overlay.scene?.working(L("hud.working"), overlay.now)
        let rec = Recognizer.shared
        let mode = rec.effective ?? .apple
        let engine = rec.enginePath, model = rec.activeModel.flatMap { Kit.shared.components.file(for: $0)?.path }
        let langs = prefs.languages(rightSide: rightSide)
        let pid = target
        let client = AIClient.current()
        let opts = DictOptions(place: prefs.partPlace, style: prefs.partStyle, repair: prefs.partRepair, compose: prefs.partCompose)
        let wait = testAudio != nil
        Task.detached { [weak self] in
            if wait { try? await Task.sleep(for: .milliseconds(300)) }
            let (appleText, appleLang, pcm) = await s.finish()
            var (text, lang) = Recognizer.recognize(pcm: pcm, apple: (appleText, appleLang), langs: langs, mode: mode, engine: engine, model: model, words: DictWords.load())
            if !text.isEmpty {
                let words = DictWords.load()
                text = DictWords.fix(text, words)
                if let c = client, let better = DictSmart.run(text, DictPlace.now(pid), opts, words.map { $0.term }, client: c) { text = DictWords.fix(better, words) }
            }
            let out = text, l = lang
            await MainActor.run { self?.deliver(out, l, my) }
        }
    }

    private func deliver(_ text: String, _ lang: String, _ my: Int) {
        guard my == token, state == .finishing else { return }
        session = nil
        guard !text.isEmpty else { state = .idle; overlay.scene?.message(L("hud.nothing"), overlay.now); lastError = L("hud.nothing"); return }
        lastLang = lang; lastText = text; lastError = nil
        if simulated { deliveredForTest.append(text); state = .idle; overlay.scene?.cancel(overlay.now); return }
        guard let sc = overlay.scene else { copy(text); state = .idle; return }
        let pid = target
        ax.async { [weak self] in
            let f = DictField.focused(pid)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.land(text, f, sc, my) } }
        }
    }

    private func land(_ text: String, _ f: DictField, _ sc: DictScene, _ my: Int) {
        guard my == token, state == .finishing else { return }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target, !IsSecureEventInputEnabled() else {
            copy(text); state = .idle; sc.message(L("hud.copied"), overlay.now); return
        }
        caretPoint = overlay.local(f.caret ?? NSEvent.mouseLocation)
        sc.caret = { [weak self] in MainActor.assumeIsolated { self?.caretPoint ?? .zero } }
        if f.kind == .notText { copy(text); state = .idle; sc.message(L("hud.nofield"), overlay.now); return }
        let parts = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let lead = f.needsSpace ? " " : ""
        var broken = false, landed = 0
        // в письме бывают абзацы: вставляем целиком, чтобы не печатать Enter
        let byWord = f.kind == .text && !text.contains(where: { $0.isNewline })
        sc.onLand = { [weak self] i in
            MainActor.assumeIsolated {
                guard let self, my == self.token else { return }
                landed += 1
                if !broken, NSWorkspace.shared.frontmostApplication?.processIdentifier != self.target || IsSecureEventInputEnabled() {
                    broken = true
                    self.copy(byWord ? parts[i...].joined(separator: " ") : text)
                    notify(Kit.shared.name, L("note.switched"))
                }
                if !broken {
                    if byWord { self.type((i == 0 ? lead : " ") + parts[i]) } else if i == 0 { self.paste(lead + text) }
                }
                if landed == parts.count {
                    self.state = .idle; self.stopCaret()
                    if !broken { self.ax.asyncAfter(deadline: .now() + 0.4) { DispatchQueue.main.async { MainActor.assumeIsolated { self.watchEdits(text) } } } }
                }
            }
        }
        sc.fly(text, overlay.now)
        followCaret(my)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in MainActor.assumeIsolated { if let self, my == self.token, self.state == .finishing { self.state = .idle; self.stopCaret() } } }
    }

    /// пока слова садятся, курсор едет: спрашиваем его место в фоне, чтобы не тормозить картинку
    private func followCaret(_ my: Int) {
        stopCaret()
        let pid = target
        var busy = false
        caretTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !busy else { return }
                busy = true
                self.ax.async {
                    let c = DictField.caretOnly(pid)
                    DispatchQueue.main.async { MainActor.assumeIsolated { busy = false; if let c, my == self.token { self.caretPoint = self.overlay.local(c) } } }
                }
            }
        }
    }
    private func stopCaret() { caretTimer?.invalidate(); caretTimer = nil }

    // MARK: обучение на исправлениях

    /// После вставки следим за этим же полем: заменили слово на название — запоминаем. Чужие поля и программы не смотрим.
    private func watchEdits(_ inserted: String) {
        guard prefs.learn, inserted.count >= 6 else { return }
        let pid = target
        let langs = [prefs.lang1] + (prefs.lang2.isEmpty ? [] : [prefs.lang2])
        ax.async {
            guard let e = DictField.element(pid), let start = DictField.value(e), start.contains(inserted) else { return }
            let at = start.range(of: inserted, options: .backwards)!
            let head = String(start[..<at.lowerBound].suffix(60)), tail = String(start[at.upperBound...].prefix(60))
            var left = 20, last = inserted
            func step() {
                guard left > 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, let now = DictField.element(pid), CFEqual(now, e), let v = DictField.value(e) else { done(); return }
                left -= 1
                if let h = head.isEmpty ? v.startIndex..<v.startIndex : v.range(of: head, options: .backwards) {
                    let rest = v[h.upperBound...]
                    if tail.isEmpty { last = String(rest) } else if let t = rest.range(of: tail) { last = String(rest[..<t.lowerBound]) }
                }
                self.ax.asyncAfter(deadline: .now() + 1.5, execute: step)
            }
            func done() {
                guard last != inserted, last.count < inserted.count * 2 + 40 else { return }
                DispatchQueue.main.async {
                    guard let p = DictLearn.pair(inserted, last, langs: langs), DictLearn.save(p.wrong, p.right) else { return }
                    notify(Kit.shared.name, L("note.learned", p.wrong, p.right))
                }
            }
            self.ax.asyncAfter(deadline: .now() + 1.5, execute: step)
        }
    }

    /// Исправить слово из последней диктовки вручную (там, где программа не показывает своё поле)
    func teach() {
        let words = Array(NSOrderedSet(array: DictLearn.tokens(lastText))) as? [String] ?? []
        guard !words.isEmpty else { return }
        let a = NSAlert()
        a.messageText = L("teach.title")
        a.informativeText = L("teach.text")
        let pick = NSPopUpButton(frame: NSRect(x: 0, y: 34, width: 300, height: 26)); pick.addItems(withTitles: words)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24)); field.placeholderString = L("teach.placeholder")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 62)); box.addSubview(pick); box.addSubview(field)
        a.accessoryView = box
        a.addButton(withTitle: L("teach.save")); a.addButton(withTitle: L("common.cancel"))
        a.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn, let w = pick.titleOfSelectedItem else { return }
        let r = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        notify(Kit.shared.name, DictLearn.save(w, r) ? L("note.learned", w, r) : L("note.notlearned"))
    }

    // MARK: вставка

    private func type(_ s: String) {
        let u = Array(s.utf16)
        var i = 0
        while i < u.count {
            var n = min(18, u.count - i)
            if i + n < u.count, UTF16.isLeadSurrogate(u[i + n - 1]) { n -= 1 }
            let part = Array(u[i..<i + n])
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                part.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                e.setIntegerValueField(.eventSourceUserData, value: DICT_TAG)
                e.post(tap: .cghidEventTap)
            }
            i += n
        }
    }

    func copy(_ s: String) { let p = NSPasteboard.general; p.clearContents(); p.setString(s, forType: .string) }

    private func paste(_ s: String) {
        let p = NSPasteboard.general
        let old: [NSPasteboardItem] = (p.pasteboardItems ?? []).map { it in
            let c = NSPasteboardItem()
            for t in it.types { if let x = it.data(forType: t) { c.setData(x, forType: t) } }
            return c
        }
        copy(s)
        let mine = p.changeCount
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down) else { continue }
            e.flags = .maskCommand
            e.setIntegerValueField(.eventSourceUserData, value: DICT_TAG)
            e.post(tap: .cghidEventTap)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard p.changeCount == mine, !old.isEmpty else { return }   // человек успел скопировать своё — не трогаем
            p.clearContents(); p.writeObjects(old)
        }
    }

    /// Показ эффекта без микрофона и без вставки текста
    func demo(_ text: String) {
        guard state == .idle else { return }
        let sc = overlay.prepare(on: screenNow())
        sc.begin(overlay.now)
        let ws = text.split(separator: " ").map(String.init)
        sc.caret = { [weak self] in MainActor.assumeIsolated { self.map { $0.overlay.local(NSEvent.mouseLocation) } ?? .zero } }
        for i in 1...max(1, ws.count) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + Double(i) * 0.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    sc.setLevel(CGFloat.random(in: 0.2...0.9)); sc.setText(ws.prefix(i).joined(separator: " "), self.overlay.now)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1 + Double(ws.count) * 0.2) { [weak self] in MainActor.assumeIsolated { if let self { sc.setLevel(0); sc.fly(text, self.overlay.now) } } }
    }

    /// для проверки: события клавиш без настоящей клавиатуры
    func simulate(_ steps: [(CGEventType, CGEventFlags, Int64)]) { for (t, f, k) in steps { event(t, flags: f, key: k) } }
    func forceArmForTest(right: Bool = false) { rightSide = right; state = .armed; listen() }
    func finishForTest() { finish() }
    func setLast(_ s: String) { lastText = s }
}

/// Что под курсором: текстовое поле или нет, где сам курсор, нужен ли пробел перед текстом
struct DictField {
    enum Kind { case text, notText, unknown }
    var kind: Kind = .unknown
    var caret: CGPoint?
    var needsSpace = false

    private static func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
    static func value(_ e: AXUIElement) -> String? {
        guard attr(e, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole, let s = attr(e, kAXValueAttribute) as? String, s.count < 60000 else { return nil }
        return s
    }
    static func element(_ pid: pid_t) -> AXUIElement? {
        guard pid > 0 else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let f = attr(app, kAXFocusedUIElementAttribute), CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
        let e = f as! AXUIElement
        AXUIElementSetMessagingTimeout(e, 0.25)
        return e
    }

    /// AX считает сверху вниз от главного экрана, AppKit — снизу вверх
    private static func flip(_ r: CGRect) -> CGPoint {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: r.maxX, y: h - r.midY)
    }
    private static func range(_ e: AXUIElement) -> CFRange? {
        guard let v = attr(e, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }
    private static func bounds(_ e: AXUIElement, _ r: CFRange) -> CGRect? {
        var rr = r, v: CFTypeRef?, out = CGRect.zero
        guard let p = AXValueCreate(.cfRange, &rr), AXUIElementCopyParameterizedAttributeValue(e, kAXBoundsForRangeParameterizedAttribute as CFString, p, &v) == .success,
              let x = v, CFGetTypeID(x) == AXValueGetTypeID(), AXValueGetValue(x as! AXValue, .cgRect, &out), out.height > 2, out.height < 400, out.origin != .zero else { return nil }
        return out
    }
    private static func spot(_ e: AXUIElement) -> CGPoint? {
        if let r = range(e) {
            let at = r.location + r.length
            if at > 0, let b = bounds(e, CFRange(location: at - 1, length: 1)) { return flip(b) }
            if let b = bounds(e, CFRange(location: at, length: 0)) ?? bounds(e, CFRange(location: at, length: 1)) { return flip(CGRect(x: b.minX, y: b.minY, width: 0, height: b.height)) }
        }
        if let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) {
            var o = CGPoint.zero, z = CGSize.zero
            if AXValueGetValue(p as! AXValue, .cgPoint, &o), AXValueGetValue(s as! AXValue, .cgSize, &z), z.width > 0, z.height > 0, z.height < 260 {
                return flip(CGRect(x: o.x, y: o.y, width: min(40, z.width), height: z.height))
            }
        }
        return nil
    }
    static func caretOnly(_ pid: pid_t) -> CGPoint? { element(pid).flatMap(spot) }

    static func focused(_ pid: pid_t) -> DictField {
        var f = DictField()
        guard let e = element(pid) else { return f }
        let role = attr(e, kAXRoleAttribute) as? String ?? ""
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(e, kAXSelectedTextRangeAttribute as CFString, &settable)
        let textRoles = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
        let plain = [kAXButtonRole, kAXListRole, kAXOutlineRole, kAXTableRole, kAXRowRole, kAXImageRole, kAXMenuItemRole, kAXCheckBoxRole, "AXCell", kAXScrollAreaRole, kAXGroupRole]
        if textRoles.contains(role) || settable.boolValue { f.kind = .text }
        else if plain.contains(role), attr(e, kAXSelectedTextRangeAttribute) == nil, role != kAXGroupRole, role != kAXScrollAreaRole { f.kind = .notText }
        f.caret = spot(e)
        if f.kind == .text, let r = range(e), r.length == 0, r.location > 0 {
            var one = CFRange(location: r.location - 1, length: 1), v: CFTypeRef?
            if let p = AXValueCreate(.cfRange, &one), AXUIElementCopyParameterizedAttributeValue(e, kAXStringForRangeParameterizedAttribute as CFString, p, &v) == .success,
               let c = (v as? String)?.first { f.needsSpace = !c.isWhitespace && !"([{«\"'/".contains(c) }
        }
        return f
    }
}
