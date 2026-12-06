// «Диктовка» — отдельная программа DStudio на основе DStudioKit (из модуля «Диктовка» Помощника DStudio).
// Зажали клавишу — говорите — отпустили: текст у курсора. Значок в строке меню, панель с состоянием и последним текстом.
// Распознавание — на Mac (Apple и/или Whisper из «Компонентов»), умная правка — только с ключом самого человека.
import AppKit
import Combine
import SwiftUI

let SYMBOL = "mic.fill"
let TAGLINE = "app.tagline"
let FEED = "https://dstudio.com.ua/soft/ds-talkprint/latest.json"

/// Компоненты: движок Whisper (официальный выпуск ggml-org/whisper.cpp на GitHub) и модели (Hugging Face, ggerganov/whisper.cpp)
enum DictComponents {
    static let gh = "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/"
    static let hf = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/"
    static var specs: [ComponentSpec] {
        var list = [
            ComponentSpec(id: Recognizer.engineID, title: "comp.engine", detail: "comp.engine.detail", symbol: "cpu",
                          url: URL(string: gh + "whisper-b5907-xcframework.zip")!,
                          sha256: "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c", size: 67_242_929, fileName: "whisper-b5907-xcframework.zip", recommended: true),
            ComponentSpec(id: "whisper-tiny", title: "comp.tiny", detail: "comp.tiny.detail", symbol: "hare",
                          url: URL(string: hf + "ggml-tiny.bin")!,
                          sha256: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21", size: 77_691_713, fileName: "ggml-tiny.bin"),
            ComponentSpec(id: "whisper-base", title: "comp.base", detail: "comp.base.detail", symbol: "bolt",
                          url: URL(string: hf + "ggml-base.bin")!,
                          sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe", size: 147_951_465, fileName: "ggml-base.bin"),
            ComponentSpec(id: "whisper-small", title: "comp.small", detail: "comp.small.detail", symbol: "dial.medium",
                          url: URL(string: hf + "ggml-small.bin")!,
                          sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b", size: 487_601_967, fileName: "ggml-small.bin"),
            ComponentSpec(id: "whisper-turbo-q5", title: "comp.turbo5", detail: "comp.turbo5.detail", symbol: "scope",
                          url: URL(string: hf + "ggml-large-v3-turbo-q5_0.bin")!,
                          sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2", size: 574_041_195, fileName: "ggml-large-v3-turbo-q5_0.bin", recommended: true),
            ComponentSpec(id: "whisper-turbo", title: "comp.turbo", detail: "comp.turbo.detail", symbol: "target",
                          url: URL(string: hf + "ggml-large-v3-turbo.bin")!,
                          sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69", size: 1_624_555_275, fileName: "ggml-large-v3-turbo.bin"),
        ]
        // для проверки ошибок: подменить адрес компонентов (локальный сервер)
        if let base = ProcessInfo.processInfo.environment["DEMO_COMPONENT_BASE"] {
            list = list.map { c in
                ComponentSpec(id: c.id, title: c.title, detail: c.detail, symbol: c.symbol, url: URL(string: base + c.fileName)!,
                              sha256: c.sha256, size: c.size, fileName: c.fileName, recommended: c.recommended)
            }
        }
        return list
    }

    /// Проверка: уже скачанные движок и модель кладём в профиль копией-клоном APFS (без места на диске и без сети).
    /// Только при DSKIT_TEST=1 и DICT_SEED=<папка с Components>.
    static func seedForTest() {
        let env = ProcessInfo.processInfo.environment
        guard env["DSKIT_TEST"] == "1", let raw = env["DICT_SEED"], let prof = env["DSKIT_PROFILE"] else { return }
        let seed = (raw as NSString).expandingTildeInPath
        let dest = URL(fileURLWithPath: prof).appendingPathComponent("Support/Components")
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        for id in (env["DICT_SEED_IDS"] ?? "whisper-engine whisper-base").split(separator: " ").map(String.init) {
            let src = URL(fileURLWithPath: seed).appendingPathComponent(id)
            let to = dest.appendingPathComponent(id)
            guard FileManager.default.fileExists(atPath: src.path), !FileManager.default.fileExists(atPath: to.path) else { continue }
            run("/bin/cp", ["-cR", src.path, to.path], timeout: 60)
        }
    }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate, KitMenuBarOwner {
    var menuBar: MenuBarController?
    private var bag: Set<AnyCancellable> = []

    static func main() {
        let app = NSApplication.shared
        if MainActor.assumeIsolated({ kitHandleCLI(symbol: SYMBOL, name: Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String ?? L("app.name"), tagline: TAGLINE) }) { return }
        let d = AppDelegate()
        app.delegate = d
        app.run()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        DictComponents.seedForTest()
        var cfg = KitConfig(tagline: TAGLINE, symbol: SYMBOL, updateFeed: FEED)
        cfg.features = [("keyboard", "feat.hold"),
                        ("lock.shield", "feat.local"),
                        ("sparkles", "feat.smart")]
        cfg.permissions = [.microphone(why: "perm.mic.why"),
                           .accessibility(why: "perm.ax.why")]
        cfg.components = DictComponents.specs
        cfg.generalPane = { AnyView(DictGeneral()) }
        cfg.extraPanes = [
            SettingsPane(id: "recognition", title: "pane.recognition", symbol: "waveform") { AnyView(RecognitionPane()) },
            SettingsPane(id: "words", title: "pane.words", symbol: "character.book.closed") { AnyView(WordsPane()) },
            SettingsPane(id: "smart", title: "pane.smart", symbol: "sparkles") { AnyView(SmartPane()) },
        ]
        cfg.onboardingFinish = { AnyView(OnboardingFinish()) }
        cfg.onUninstall = { KeyStore.removeAll(); WhisperRuntime.shared.unload(); return true }
        cfg.stateDump = { MainActor.assumeIsolated { AppDelegate.stateDump() } }
        Kit.start(cfg)

        DictWords.file = Kit.shared.supportDir.appendingPathComponent("words.txt").path
        DictStyle.file = Kit.shared.supportDir.appendingPathComponent("style.txt").path
        DictWords.ensure()
        DictPrefs.shared.load()

        menuBar = MenuBarController(icon: LogoArt.menuIcon(), tooltip: DictPrefs.shared.hint) { DictPanel() }
        let ctl = DictController.shared
        ctl.onState = { [weak self] st in
            MainActor.assumeIsolated {
                self?.menuBar?.setIcon(st == .listening || st == .finishing ? LogoArt.menuIcon(symbol: "mic.fill") : LogoArt.menuIcon())
            }
        }
        ctl.start()
        // движок скачали — распаковать и подготовить; модель скачали — загрузить заранее
        Kit.shared.components.$states.receive(on: RunLoop.main).sink { _ in
            MainActor.assumeIsolated {
                Recognizer.shared.unpackEngineIfNeeded()
                Recognizer.shared.objectWillChange.send()
            }
        }.store(in: &bag)
        Recognizer.shared.unpackEngineIfNeeded()
        Recognizer.shared.warmUp()
        installHooks()
    }

    func applicationWillTerminate(_ n: Notification) {
        WhisperRuntime.shared.unload()      // иначе Metal ругается при выходе
        if ProcessInfo.processInfo.environment["DSKIT_TEST"] == "1" { KeyStore.removeAll() }   // тестовые ключи не оставляем
    }

    static func stateDump() -> [String: Any] {
        let p = DictPrefs.shared, r = Recognizer.shared, c = DictController.shared
        return ["dict": [
            "on": p.on, "key": p.key.rawValue, "lang1": p.lang1, "lang2": p.lang2, "langMode": p.langMode,
            "engine": p.engine.rawValue, "effective": r.effective?.rawValue ?? "none", "model": p.model,
            "activeModel": r.activeModel ?? "", "engineInstalled": r.engineInstalled, "appleAvailable": AppleSpeech.available,
            "smart": p.smart, "provider": p.provider, "hasKey": KeyStore.get(p.provider) != nil,
            "state": c.state.rawValue, "lastText": c.lastText, "lastLang": c.lastLang, "lastError": c.lastError ?? "",
            "wordsFile": DictWords.file, "whisperProblem": r.whisperProblem ?? "", "tapActive": c.tapActive, "sounds": p.sounds, "learn": p.learn,
        ] as [String: Any]]
    }

    // MARK: тестовые хуки программы

    private func installHooks() {
        let h = Kit.shared.hooks
        // hud <listening|working|message> — окно-снимок капсулы (для снимков экрана; на экран поверх ничего не выходит)
        h.on("hud") { args in
            let kind = args.first ?? "listening"
            let text = kind == "message" ? L("hud.copied") : L("hud.sample")
            let img = DictScene.snapshot(kind: kind, text: text, dark: Kit.shared.theme.isDark)
            Kit.shared.close("hud")
            Kit.shared.window("hud", title: Kit.shared.name, size: NSSize(width: 880, height: 190)) { Image(nsImage: img).resizable().frame(width: 880, height: 190) }
        }
        // set <ключ> <значение> — настройки для снимков
        h.on("set") { args in
            guard args.count >= 2 else { return }
            let p = DictPrefs.shared, v = args[1]
            switch args[0] {
            case "key": if let k = HoldKey(rawValue: v) { p.key = k }
            case "lang1": p.lang1 = v
            case "lang2": p.lang2 = v == "-" ? "" : v
            case "langMode": p.langMode = v
            case "engine": if let e = EngineMode(rawValue: v) { p.engine = e }
            case "model": p.model = v
            case "smart": p.smart = v == "1"
            case "provider": p.provider = v
            case "on": p.on = v == "1"
            case "last":
                let t = args.dropFirst().joined(separator: " ")
                DictController.shared.setLastForTest(t == "sample" ? L("hud.sample") : t)
            case "aikey":    // set aikey <anthropic|openai> <ключ> — только в проверке (служба Связки ключей — тестовая, удаляется при выходе)
                if args.count >= 3, ProcessInfo.processInfo.environment["DSKIT_TEST"] == "1" { _ = KeyStore.set(v, args[2]); p.objectWillChange.send() }
            default: break
            }
        }
        h.on("selftest") { args in SelfTest.run(out: args.first ?? NSTemporaryDirectory() + "dictation-selftest.json") }
        // recognize <wav> <out.json> — распознать файл тем же путём, что и голос (проверка без микрофона)
        h.on("recognize") { args in
            guard args.count >= 2 else { return }
            SelfTest.recognizeFile(URL(fileURLWithPath: args[0]), out: args[1])
        }
        h.on("demo") { _ in DictController.shared.demo(L("hud.sample")) }
    }
}

extension DictController {
    func setLastForTest(_ s: String) { setLast(s) }
}
