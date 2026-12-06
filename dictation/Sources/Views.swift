// Экраны «Диктовки»: панель строки меню, «Основное» (клавиша, языки, звук), «Распознавание» (быстро/точно, модель),
// «Словарь», «Умная правка» и последний шаг мастера. Правило: выбирать, а не вводить; недоступное — с причиной.
import AppKit
import SwiftUI

// MARK: панель строки меню

struct DictPanel: View {
    @EnvironmentObject var kit: Kit
    @ObservedObject var p = DictPrefs.shared
    @ObservedObject var ctl = DictController.shared
    @ObservedObject var rec = Recognizer.shared
    @ObservedObject var perms = Kit.shared.permissions
    @ObservedObject var comps = Kit.shared.components

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            status
            if p.on {
                if !perms.isGranted("microphone") || !perms.isGranted("accessibility") {
                    PanelActionButton(title: L("panel.perms"), subtitle: L("panel.perms.sub"), symbol: "lock.open") { kit.showSettings("permissions") }
                } else if rec.effective == nil {
                    PanelActionButton(title: L("panel.install"), subtitle: L("panel.install.sub"), symbol: "arrow.down.circle") { kit.showSettings("recognition") }
                }
            }
            if !ctl.lastText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("panel.last")).font(.system(size: 10, weight: .semibold)).tracking(0.5).foregroundStyle(DS.faint)
                    Text(ctl.lastText).font(.system(size: 12)).lineLimit(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    HStack(spacing: 6) {
                        SecondaryButton(title: L("panel.copy"), symbol: "doc.on.doc") { ctl.copy(ctl.lastText) }
                        SecondaryButton(title: L("panel.fix"), symbol: "pencil") { (NSApp.delegate as? AppDelegate)?.menuBar?.hide(); ctl.teach() }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: DS.rSmall).fill(DS.text.opacity(0.04)))
            }
            HStack(alignment: .top, spacing: 6) {
                PanelChip(title: L("pane.recognition"), symbol: "waveform") { kit.showSettings("recognition") }
                PanelChip(title: L("pane.words"), symbol: "character.book.closed") { kit.showSettings("words") }
                PanelChip(title: L("pane.smart"), symbol: "sparkles") { kit.showSettings("smart") }
            }
            .fixedSize(horizontal: false, vertical: true)    // одинаковая высота плашек, даже если подпись в две строки
        }
    }

    var status: some View {
        HStack(spacing: 12) {
            // логотип программы уже в заголовке панели; здесь — состояние (во время диктовки — живая «D», как в капсуле)
            if ctl.state == .listening || ctl.state == .finishing {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: DSN.graphite)).frame(width: 44, height: 44)
                    DLogo(size: 30, animated: true, color: DS.lime, energy: 0.9)
                }
            } else {
                IconTile(symbol: statusSymbol, size: 44, color: statusColor)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(headline).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Text(subline).font(DS.small).foregroundStyle(DS.dim).fixedSize(horizontal: false, vertical: true)
                if p.on, let m = modeLine { Text(m).font(.system(size: 11)).foregroundStyle(DS.faint) }
            }
            Spacer(minLength: 4)
            KitToggle(isOn: $p.on)
        }
    }

    var needPerms: Bool { !perms.isGranted("microphone") || !perms.isGranted("accessibility") }
    var statusSymbol: String { !p.on ? "mic.slash" : needPerms ? "lock" : rec.effective == nil ? "arrow.down.circle" : "mic.fill" }
    var statusColor: Color { !p.on ? DS.faint : needPerms || rec.effective == nil ? DS.orange : DS.green }

    var headline: String {
        if !p.on { return L("panel.off") }
        switch ctl.state {
        case .listening: return L("hud.listening")
        case .finishing: return L("hud.working")
        default: break
        }
        if !perms.isGranted("microphone") || !perms.isGranted("accessibility") { return L("panel.needperms") }
        if rec.effective == nil { return L("panel.noengine") }
        return L("panel.ready")
    }
    var subline: String {
        if !p.on { return L("panel.off.sub") }
        guard rec.effective != nil else { return L("panel.noengine.sub") }
        return p.hint
    }
    /// чем распознаёт: «Быстро · Apple» или «Точно · Whisper Base»
    var modeLine: String? {
        guard let e = rec.effective else { return nil }
        return e == .apple ? L("rec.fast") + " · Apple" : L("rec.exact") + " · Whisper " + (rec.activeModel.map { L(modelKey($0)) } ?? "")
    }
}

struct PanelChip: View {
    var title: String, symbol: String, action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.accentInk)
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: DS.rSmall).fill(hover ? DS.cardHover : DS.card))
            .overlay(RoundedRectangle(cornerRadius: DS.rSmall).strokeBorder(DS.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: «Основное» — сверху своё

struct DictGeneral: View {
    @ObservedObject var p = DictPrefs.shared
    var body: some View {
        VStack(alignment: .leading, spacing: DS.s6) {
            // порядок мысли: включить → на каком языке говорю → какой клавишей → звук
            SettingsGroup(L("gen.dict"), footer: L("gen.langs.footer")) {
                SettingsRow("mic.fill", L("gen.on"), detail: p.on ? p.hint : L("gen.on.detail")) { KitToggle(isOn: $p.on) }
                SettingsRow("text.bubble", L("gen.lang1"), detail: L("gen.lang1.detail")) {
                    LangMenu(selection: $p.lang1, allowNone: false, exclude: "")
                }
                SettingsRow("text.bubble.fill", L("gen.lang2"), detail: L("gen.lang2.detail"), divider: !p.lang2.isEmpty && p.key.hasSides) {
                    LangMenu(selection: $p.lang2, allowNone: true, exclude: p.lang1)
                }
                if !p.lang2.isEmpty && p.key.hasSides {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("gen.langmode")).font(.system(size: 13, weight: .semibold))
                        ChoiceButtons(options: [("auto", L("gen.langmode.auto"), "wand.and.stars"),
                                                ("sides", L("gen.langmode.sides", p.lang1.uppercased(), p.lang2.uppercased()), "arrow.left.and.right")],
                                      selection: $p.langMode)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12).padding(.leading, 42)
                }
            }
            SettingsGroup(L("gen.key")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        IconTile(symbol: "keyboard")
                        Text(L("gen.key.detail")).font(DS.small).foregroundStyle(DS.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                        ForEach(HoldKey.allCases) { k in KeyCard(key: k, selected: p.key == k) { p.key = k } }
                    }
                    .padding(.leading, 42)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                Rectangle().fill(DS.line).frame(height: 1).padding(.leading, 56)
                SettingsRow("speaker.wave.2", L("gen.sounds"), detail: L("gen.sounds.detail"), divider: false) { KitToggle(isOn: $p.sounds) }
            }
        }
    }
}

struct KeyCard: View {
    let key: HoldKey
    let selected: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(key.caps).font(.system(size: 15, weight: .semibold, design: .rounded))
                    .frame(width: 30, height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(selected ? DS.accent : DS.text.opacity(0.07)))
                    .foregroundStyle(selected ? DS.onAccent : DS.text)
                Text(key.title).font(.system(size: 12, weight: selected ? .semibold : .regular)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.accentInk) }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: DS.rSmall).fill(selected ? DS.accentSoft : (hover ? DS.cardHover : .clear)))
            .overlay(RoundedRectangle(cornerRadius: DS.rSmall).strokeBorder(selected ? DS.accentInk : DS.line, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct LangMenu: View {
    @Binding var selection: String
    var allowNone: Bool
    var exclude: String
    var body: some View {
        Picker("", selection: $selection) {
            if allowNone { Text(L("gen.lang2.none")).tag(""); Divider() }
            ForEach(SpeechLangs.all.filter { $0 != exclude }.sorted { SpeechLangs.name($0) < SpeechLangs.name($1) }, id: \.self) { c in
                Text(SpeechLangs.name(c)).tag(c)
            }
        }
        .pickerStyle(.menu).labelsHidden().fixedSize()
    }
}

// MARK: «Распознавание»

struct RecognitionPane: View {
    @EnvironmentObject var kit: Kit
    @ObservedObject var p = DictPrefs.shared
    @ObservedObject var rec = Recognizer.shared
    @ObservedObject var comps = Kit.shared.components

    var body: some View {
        VStack(alignment: .leading, spacing: DS.s5) {
            PaneHeader(title: L("pane.recognition"), subtitle: L("rec.subtitle"))
            HStack(alignment: .top, spacing: 10) {
                ModeCard(symbol: "hare.fill", title: L("rec.fast"), text: L("rec.fast.text"),
                         note: AppleSpeech.available ? nil : L("rec.fast.unavailable"),
                         selected: p.engine == .apple, enabled: AppleSpeech.available) { p.engine = .apple }
                ModeCard(symbol: "scope", title: L("rec.exact"), text: L("rec.exact.text"),
                         note: rec.whisperReady || p.engine != .whisper ? nil : L("rec.exact.needs"),   // «ниже» — только когда раздел Whisper открыт
                         selected: p.engine == .whisper, enabled: true) { p.engine = .whisper }
            }
            if let e = rec.effective, e != p.engine {
                Notice(text: e == .apple ? L("rec.fallback.apple") : L("rec.fallback.whisper"), symbol: "info.circle.fill", color: DS.orange)
            }
            if p.engine == .whisper {
                engineCard
                Text(L("rec.models").uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(DS.faint)
                VStack(spacing: 8) {
                    ForEach(Recognizer.modelIDs, id: \.self) { id in ModelRow(id: id, mgr: comps, selected: rec.activeModel == id) { p.model = id } }
                }
                if AppleSpeech.available {
                    SettingsGroup(L("rec.extra")) {
                        SettingsRow("text.cursor", L("rec.live"), detail: L("rec.live.detail"), divider: false) { KitToggle(isOn: $p.livePreview) }
                    }
                }
            }
            if let e = rec.whisperProblem, p.engine == .whisper { Notice(text: e, symbol: "exclamationmark.triangle.fill", color: DS.red) }
            if let e = rec.appleProblem, !e.isEmpty, p.engine == .apple { Notice(text: e, symbol: "exclamationmark.triangle.fill", color: DS.orange) }
            HStack(spacing: 6) {
                Image(systemName: "lock.shield").foregroundStyle(DS.faint)
                Text(L("rec.private")).font(DS.small).foregroundStyle(DS.faint).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var engineCard: some View {
        let st = comps.state(Recognizer.engineID)
        return HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: "cpu", size: 36, color: rec.engineInstalled ? DS.green : DS.accentInk)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("comp.engine")).font(.system(size: 14, weight: .semibold))
                Text(rec.engineInstalled ? L("rec.engine.ok", WhisperRuntime.shared.version.isEmpty ? "b5907" : WhisperRuntime.shared.version) : L("comp.engine.detail"))
                    .font(DS.small).foregroundStyle(DS.dim).fixedSize(horizontal: false, vertical: true)
                if case .downloading(let pr, _) = st { KitProgress(value: pr).padding(.top, 4) }
                if case .failed(let m) = st { Notice(text: m, symbol: "exclamationmark.triangle.fill", color: DS.red).padding(.top, 4) }
            }
            Spacer(minLength: 8)
            switch st {
            case .installed: StatusPill(text: rec.engineInstalled ? L("comp.st.installed") : L("rec.unpacking"), symbol: rec.engineInstalled ? "checkmark" : "shippingbox", kind: rec.engineInstalled ? .ok : .info)
            case .downloading(let pr, _):
                VStack(alignment: .trailing, spacing: 6) {
                    StatusPill(text: "\(Int(pr * 100))%", symbol: "arrow.down", kind: .info)
                    SecondaryButton(title: L("comp.cancel"), symbol: "xmark") { comps.cancel(Recognizer.engineID) }
                }
            case .verifying: StatusPill(text: L("comp.st.verifying"), symbol: "checkmark.shield", kind: .info)
            case .failed: PrimaryButton(title: L("comp.retry"), symbol: "arrow.clockwise") { comps.install(Recognizer.engineID) }
            case .absent: PrimaryButton(title: L("rec.install", fmtBytes(67_242_929)), symbol: "arrow.down.circle.fill") { comps.install(Recognizer.engineID) }
            }
        }
        .card(padding: 14)
    }
}

struct ModeCard: View {
    var symbol: String, title: String, text: String, note: String?
    var selected: Bool, enabled: Bool
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    IconTile(symbol: symbol, size: 32, color: enabled ? DS.accentInk : DS.faint)
                    Spacer()
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle").font(.system(size: 16)).foregroundStyle(selected ? DS.accentInk : DS.faint)
                }
                Text(title).font(.system(size: 14, weight: .bold))
                Text(text).font(DS.small).foregroundStyle(DS.dim).fixedSize(horizontal: false, vertical: true)
                if let n = note {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: enabled ? "info.circle" : "nosign").font(.system(size: 11, weight: .semibold))
                        Text(n).font(DS.caption).fixedSize(horizontal: false, vertical: true)
                    }.foregroundStyle(enabled ? DS.orange : DS.faint)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: DS.r).fill(selected ? DS.accentSoft : (hover && enabled ? DS.cardHover : DS.card)))
            .overlay(RoundedRectangle(cornerRadius: DS.r).strokeBorder(selected ? DS.accentInk : DS.line, lineWidth: selected ? 1.5 : 1))
            .opacity(enabled ? 1 : 0.6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hover = $0 }
    }
}

/// Модель Whisper: выбрать (если установлена), установить с прогрессом, удалить
struct ModelRow: View {
    let id: String
    @ObservedObject var mgr: ComponentManager
    let selected: Bool
    let choose: () -> Void
    @State private var confirmRemove = false
    var spec: ComponentSpec? { mgr.spec(id) }

    var body: some View {
        let st = mgr.state(id)
        let installed = st == .installed
        HStack(alignment: .center, spacing: 12) {
            Button { if installed { choose() } } label: {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle").font(.system(size: 18))
                    .foregroundStyle(selected ? DS.accentInk : (installed ? DS.dim : DS.faint.opacity(0.5)))
            }
            .buttonStyle(.plain).disabled(!installed)
            .help(installed ? "" : L("rec.model.install.first"))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(L(modelKey(id))).font(.system(size: 13, weight: .semibold))
                    if spec?.recommended == true { StatusPill(text: L("comp.recommended"), symbol: "star.fill", kind: .info) }
                }
                Text(L(spec?.detail ?? "")).font(DS.small).foregroundStyle(DS.dim).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Meter(label: L("rec.speed"), value: Self.speed[id] ?? 3)
                    Meter(label: L("rec.quality"), value: Self.quality[id] ?? 3)
                    Text(fmtBytes(spec?.size ?? 0)).font(DS.caption).foregroundStyle(DS.faint)
                }
                if case .downloading(let p, let got) = st {
                    KitProgress(value: p).padding(.top, 2)
                    Text(L("comp.progress", fmtBytes(got), fmtBytes(spec?.size ?? 0), "\(Int(p * 100))")).font(DS.caption).foregroundStyle(DS.dim).monospacedDigit()
                }
                if case .failed(let m) = st { Text(m).font(DS.caption).foregroundStyle(DS.red).fixedSize(horizontal: false, vertical: true) }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            actions(st)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: DS.r).fill(selected ? DS.accentSoft : DS.card))
        .overlay(RoundedRectangle(cornerRadius: DS.r).strokeBorder(selected ? DS.accentInk : DS.line, lineWidth: selected ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture { if installed { choose() } }
        .animation(.easeOut(duration: 0.2), value: st.key)
    }

    @ViewBuilder func actions(_ st: ComponentState) -> some View {
        switch st {
        case .installed:
            if confirmRemove {
                HStack(spacing: 6) {
                    SecondaryButton(title: L("common.cancel")) { confirmRemove = false }
                    SecondaryButton(title: L("common.remove"), symbol: "trash", destructive: true) { confirmRemove = false; mgr.remove(id) }
                }
            } else {
                Button { confirmRemove = true } label: { Image(systemName: "trash").foregroundStyle(DS.faint) }.buttonStyle(.plain).help(L("common.remove"))
            }
        case .downloading: SecondaryButton(title: L("comp.cancel"), symbol: "xmark") { mgr.cancel(id) }
        case .verifying: ProgressView().controlSize(.small)
        case .failed: SecondaryButton(title: L("comp.retry"), symbol: "arrow.clockwise") { mgr.install(id) }
        case .absent: SecondaryButton(title: L("comp.install"), symbol: "arrow.down.circle") { mgr.install(id) }
        }
    }

    static let speed = ["whisper-tiny": 5, "whisper-base": 5, "whisper-small": 4, "whisper-turbo-q5": 3, "whisper-turbo": 3]
    static let quality = ["whisper-tiny": 1, "whisper-base": 2, "whisper-small": 3, "whisper-turbo-q5": 4, "whisper-turbo": 5]
}

/// Пять точек: скорость/точность
struct Meter: View {
    var label: String, value: Int
    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(DS.caption).foregroundStyle(DS.faint)
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { i in Capsule().fill(i < value ? DS.accentInk : DS.text.opacity(0.12)).frame(width: 8, height: 4) }
            }
        }
    }
}

// MARK: «Словарь»

struct WordsPane: View {
    @ObservedObject var p = DictPrefs.shared
    @State private var text: String = { DictWords.ensure(); return DictWords.read() }()
    @State private var saved = true
    var count: Int { DictWords.load(text).count }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.s5) {
            PaneHeader(title: L("pane.words"), subtitle: L("words.subtitle"))
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    StatusPill(text: L("words.count", "\(count)"), symbol: "character.book.closed", kind: .neutral)
                    Spacer()
                    if saved { StatusPill(text: L("words.saved"), symbol: "checkmark", kind: .ok) }
                    else { PrimaryButton(title: L("words.save"), symbol: "square.and.arrow.down") { save() }.keyboardShortcut("s", modifiers: .command) }
                }
                TextEditor(text: $text)
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 220)
                    .background(RoundedRectangle(cornerRadius: DS.rSmall).fill(DS.card))
                    .overlay(RoundedRectangle(cornerRadius: DS.rSmall).strokeBorder(DS.line, lineWidth: 1))
                    .onChange(of: text) { _, _ in saved = false }
                Text(L("words.example")).font(.system(size: 12, design: .monospaced)).foregroundStyle(DS.dim)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: DS.rSmall).fill(DS.text.opacity(0.04)))
            }
            SettingsGroup(L("words.learn.group")) {
                SettingsRow("graduationcap", L("words.learn"), detail: L("words.learn.detail"), divider: false) { KitToggle(isOn: $p.learn) }
            }
        }
        .onDisappear { if !saved { save() } }
    }

    func save() { DictWords.write(text); saved = true }
}

// MARK: «Умная правка»

struct SmartPane: View {
    @EnvironmentObject var kit: Kit
    @ObservedObject var p = DictPrefs.shared
    @State private var keyInput = ""
    @State private var hasKey = false
    @State private var checking = false
    @State private var checkResult: (ok: Bool, text: String)?
    @State private var style = DictStyle.read()
    @State private var styleSaved = true

    var body: some View {
        VStack(alignment: .leading, spacing: DS.s5) {
            PaneHeader(title: L("pane.smart"), subtitle: L("smart.subtitle"))
            SettingsGroup(L("smart.group")) {
                SettingsRow("sparkles", L("smart.on"), detail: hasKey ? L("smart.on.detail") : L("smart.on.needkey"), divider: false) {
                    KitToggle(isOn: Binding(get: { p.smart && hasKey }, set: { p.smart = $0 && hasKey })).disabled(!hasKey)
                }
            }
            SettingsGroup(L("smart.key.group"), footer: L("smart.key.footer")) {
                VStack(alignment: .leading, spacing: 12) {
                    ChoiceButtons(options: [("anthropic", "Claude (Anthropic)", "a.circle"), ("openai", "OpenAI", "o.circle")], selection: $p.provider)
                        .onChange(of: p.provider) { _, _ in refresh() }
                    if hasKey {
                        HStack(spacing: 10) {
                            StatusPill(text: L("smart.key.saved"), symbol: "key.fill", kind: .ok)
                            Text(L("smart.key.where")).font(DS.small).foregroundStyle(DS.dim)
                            Spacer()
                            SecondaryButton(title: L("smart.key.check"), symbol: "checkmark.shield") { check() }.disabled(checking)
                            SecondaryButton(title: L("common.remove"), symbol: "trash", destructive: true) { KeyStore.remove(p.provider); p.smart = false; refresh() }
                        }
                    } else {
                        HStack(spacing: 8) {
                            SecureField(p.provider == "openai" ? "sk-…" : "sk-ant-…", text: $keyInput)
                                .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
                            PrimaryButton(title: L("smart.key.save"), symbol: "key.fill") { saveKey() }
                                .disabled(keyInput.trimmingCharacters(in: .whitespaces).count < 20)
                        }
                        LinkText(title: p.provider == "openai" ? L("smart.key.get.openai") : L("smart.key.get.anthropic"), symbol: "arrow.up.right") {
                            if !kit.isTest { NSWorkspace.shared.open(URL(string: p.provider == "openai" ? "https://platform.openai.com/api-keys" : "https://console.anthropic.com/settings/keys")!) }
                        }
                    }
                    if checking { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L("smart.key.checking")).font(DS.small).foregroundStyle(DS.dim) } }
                    if let r = checkResult { Notice(text: r.text, symbol: r.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill", color: r.ok ? DS.green : DS.red) }
                    HStack(spacing: 8) {
                        Text(L("smart.model")).font(DS.small).foregroundStyle(DS.dim)
                        TextField("", text: p.provider == "openai" ? $p.openaiModel : $p.anthropicModel)
                            .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced)).frame(maxWidth: 220)
                        Text(L("smart.model.hint")).font(DS.caption).foregroundStyle(DS.faint)
                    }
                }
                .padding(14)
            }
            SettingsGroup(L("smart.parts")) {
                SettingsRow("macwindow", L("smart.place"), detail: L("smart.place.detail")) { KitToggle(isOn: $p.partPlace) }
                SettingsRow("arrow.uturn.backward", L("smart.repair"), detail: L("smart.repair.detail")) { KitToggle(isOn: $p.partRepair) }
                SettingsRow("arrowshape.turn.up.left", L("smart.compose"), detail: L("smart.compose.detail")) { KitToggle(isOn: $p.partCompose) }
                SettingsRow("person.text.rectangle", L("smart.style"), detail: L("smart.style.detail"), divider: false) { KitToggle(isOn: $p.partStyle) }
            }
            .disabled(!(p.smart && hasKey)).opacity(p.smart && hasKey ? 1 : 0.55)
            if p.partStyle {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L("smart.style.title").uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(DS.faint)
                        Spacer()
                        if !styleSaved { PrimaryButton(title: L("words.save"), symbol: "square.and.arrow.down") { DictStyle.write(style); styleSaved = true } }
                    }
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $style).font(.system(size: 13)).scrollContentBackground(.hidden).padding(8).frame(minHeight: 110)
                            .onChange(of: style) { _, _ in styleSaved = false }
                        if style.isEmpty { Text(L("smart.style.placeholder")).font(.system(size: 13)).foregroundStyle(DS.faint).padding(13).allowsHitTesting(false) }
                    }
                    .background(RoundedRectangle(cornerRadius: DS.rSmall).fill(DS.card))
                    .overlay(RoundedRectangle(cornerRadius: DS.rSmall).strokeBorder(DS.line, lineWidth: 1))
                }
            }
            Notice(text: L("smart.privacy"), symbol: "lock.shield.fill", color: DS.blue)
        }
        .onAppear { refresh() }
        .onDisappear { if !styleSaved { DictStyle.write(style) } }
    }

    func refresh() { hasKey = KeyStore.get(p.provider) != nil; checkResult = nil; keyInput = "" }

    func saveKey() {
        let k = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard KeyStore.set(p.provider, k) else { checkResult = (false, L("smart.key.savefail")); return }
        refresh(); p.smart = true; check()
    }

    func check() {
        guard let k = KeyStore.get(p.provider) else { return }
        checking = true; checkResult = nil
        let c = AIClient(provider: p.provider, key: k, model: p.provider == "openai" ? p.openaiModel : p.anthropicModel)
        DispatchQueue.global().async {
            let (err, pick) = c.check()
            DispatchQueue.main.async {
                checking = false
                if let e = err { checkResult = (false, e); return }
                if let m = pick { if p.provider == "openai" { p.openaiModel = m } else { p.anthropicModel = m } }
                checkResult = (true, L("smart.key.ok", p.provider == "openai" ? p.openaiModel : p.anthropicModel))
            }
        }
    }
}

// MARK: мастер — последний шаг

struct OnboardingFinish: View {
    @EnvironmentObject var kit: Kit
    @ObservedObject var p = DictPrefs.shared
    @ObservedObject var rec = Recognizer.shared
    @ObservedObject var comps = Kit.shared.components
    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                KeyCaps(text: p.key.caps)
                Image(systemName: "arrow.right").foregroundStyle(DS.faint)
                Image(systemName: "waveform").foregroundStyle(DS.accentInk)
                Image(systemName: "arrow.right").foregroundStyle(DS.faint)
                Image(systemName: "text.cursor").foregroundStyle(DS.accentInk)
            }
            .font(.system(size: 16, weight: .semibold))
            Text(L("finish.hint", p.key.short)).font(.system(size: 14)).foregroundStyle(DS.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if rec.effective == nil || (p.engine == .whisper && !rec.whisperReady) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("finish.model")).font(.system(size: 13, weight: .semibold))
                    Text(L("finish.model.text")).font(DS.small).foregroundStyle(DS.dim).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        PrimaryButton(title: L("finish.model.button", fmtBytes(67_242_929 + 574_041_195)), symbol: "arrow.down.circle.fill") {
                            comps.install(Recognizer.engineID); comps.install("whisper-turbo-q5"); p.model = "whisper-turbo-q5"; p.engine = .whisper
                            kit.showSettings("recognition")
                        }
                    }
                }
                .card(padding: 14)
            }
        }
    }
}

/// ключ словаря с коротким названием модели
func modelKey(_ id: String) -> String { "comp.short." + id }
