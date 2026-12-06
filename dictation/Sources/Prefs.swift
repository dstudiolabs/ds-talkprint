// Настройки диктовки: клавиша, языки речи, распознавание, звук, умная правка. Хранятся в настройках программы
// (Kit.shared.defaults — при проверке это свой домен профиля), файлы словаря и стиля — в папке данных программы.
import AppKit
import SwiftUI

/// Клавиша, которую держат во время диктовки
enum HoldKey: String, CaseIterable, Identifiable {
    case eitherOption, rightOption, leftOption, rightCommand, rightControl, fn
    var id: String { rawValue }

    /// флаг модификатора в CGEventFlags
    var flag: CGEventFlags {
        switch self {
        case .eitherOption, .rightOption, .leftOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        case .rightControl: return .maskControl
        case .fn: return .maskSecondaryFn
        }
    }
    /// коды клавиш, нажатие которых начинает диктовку
    var codes: [Int64] {
        switch self {
        case .eitherOption: return [58, 61]
        case .rightOption: return [61]
        case .leftOption: return [58]
        case .rightCommand: return [54]
        case .rightControl: return [62]
        case .fn: return [63, 179]
        }
    }
    /// левая и правая — две клавиши: можно разделить языки по сторонам
    var hasSides: Bool { self == .eitherOption }
    var title: String {
        switch self {
        case .eitherOption: return L("key.either.option")
        case .rightOption: return L("key.right.option")
        case .leftOption: return L("key.left.option")
        case .rightCommand: return L("key.right.command")
        case .rightControl: return L("key.right.control")
        case .fn: return L("key.fn")
        }
    }
    /// коротко для подсказок: «⌥», «правый ⌥»
    var short: String {
        switch self {
        case .eitherOption: return "⌥"
        case .rightOption: return L("key.short.right", "⌥")
        case .leftOption: return L("key.short.left", "⌥")
        case .rightCommand: return L("key.short.right", "⌘")
        case .rightControl: return L("key.short.right", "⌃")
        case .fn: return "fn 🌐"
        }
    }
    var caps: String {
        switch self {
        case .eitherOption, .rightOption, .leftOption: return "⌥"
        case .rightCommand: return "⌘"
        case .rightControl: return "⌃"
        case .fn: return "🌐"
        }
    }
}

/// Языки речи: коды Whisper (ISO 639-1). Названия — от macOS на языке интерфейса программы.
enum SpeechLangs {
    static let all = ["uk", "en", "pl", "de", "it", "es", "pt", "fr", "ru", "kk", "tr", "zh", "ja", "ko", "nl", "id", "vi",
                      "cs", "sk", "ro", "hu", "sv", "no", "da", "fi", "el", "he", "ar", "hi", "be", "lt", "lv", "et", "bg", "sr", "hr", "sl", "ca", "th", "ms", "fa"]
    static func name(_ code: String) -> String {
        let loc = currentLanguage.locale
        let n = loc.localizedString(forLanguageCode: code) ?? code
        return n.prefix(1).uppercased() + n.dropFirst()
    }
    /// для распознавания Apple: код → локаль с регионом
    static func appleLocale(_ code: String) -> String {
        let m = ["uk": "uk-UA", "en": "en-US", "pl": "pl-PL", "de": "de-DE", "it": "it-IT", "es": "es-ES", "pt": "pt-BR", "fr": "fr-FR",
                 "ru": "ru-RU", "kk": "kk-KZ", "tr": "tr-TR", "zh": "zh-CN", "ja": "ja-JP", "ko": "ko-KR", "nl": "nl-NL", "id": "id-ID",
                 "vi": "vi-VN", "cs": "cs-CZ", "sk": "sk-SK", "ro": "ro-RO", "hu": "hu-HU", "sv": "sv-SE", "no": "nb-NO", "da": "da-DK",
                 "fi": "fi-FI", "el": "el-GR", "he": "he-IL", "ar": "ar-SA", "hi": "hi-IN", "be": "be-BY", "lt": "lt-LT", "lv": "lv-LV",
                 "et": "et-EE", "bg": "bg-BG", "sr": "sr-RS", "hr": "hr-HR", "sl": "sl-SI", "ca": "ca-ES", "th": "th-TH", "ms": "ms-MY", "fa": "fa-IR"]
        return m[code] ?? code
    }
    /// по умолчанию — язык системы, если он в списке, иначе английский
    static var systemDefault: String {
        for p in Locale.preferredLanguages {
            let c = String(p.split(separator: "-").first ?? "")
            if all.contains(c) { return c }
        }
        return "en"
    }
}

/// Распознавание: быстро (Apple, встроено в macOS 26+) или точно (Whisper, ставится в «Компонентах»)
enum EngineMode: String { case apple, whisper }

@MainActor
final class DictPrefs: ObservableObject {
    static let shared = DictPrefs()
    private var d: UserDefaults { Kit.shared.defaults }

    private func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }

    @Published var on: Bool = true { didSet { save("dict.on", on); DictController.shared.onToggle() } }
    @Published var key: HoldKey = .eitherOption { didSet { save("dict.key", key.rawValue) } }
    @Published var lang1: String = "en" { didSet { save("dict.lang1", lang1); if lang2 == lang1 { lang2 = "" } } }
    /// второй язык ("" — нет)
    @Published var lang2: String = "" { didSet { save("dict.lang2", lang2) } }
    /// два языка: "auto" — определять самому, "sides" — левая клавиша первый, правая второй
    @Published var langMode: String = "auto" { didSet { save("dict.langMode", langMode) } }
    @Published var engine: EngineMode = .whisper { didSet { save("dict.engine", engine.rawValue); Recognizer.shared.warmUp() } }
    @Published var model: String = "whisper-turbo-q5" { didSet { save("dict.model", model); Recognizer.shared.warmUp() } }
    /// показывать живой текст Apple, пока говорите (в режиме «Точно» на macOS 26+)
    @Published var livePreview: Bool = true { didSet { save("dict.live", livePreview) } }
    @Published var sounds: Bool = true { didSet { save("dict.sounds", sounds); if sounds && !loading { DictSound.start.play() } } }
    @Published var learn: Bool = true { didSet { save("dict.learn", learn) } }
    // умная правка
    @Published var smart: Bool = false { didSet { save("dict.smart", smart) } }
    @Published var provider: String = "anthropic" { didSet { save("dict.provider", provider) } }
    @Published var anthropicModel: String = "claude-haiku-5-5" { didSet { save("dict.model.anthropic", anthropicModel) } }
    @Published var openaiModel: String = "gpt-5-mini" { didSet { save("dict.model.openai", openaiModel) } }
    @Published var partPlace = true { didSet { save("dict.smart.place", partPlace) } }
    @Published var partStyle = true { didSet { save("dict.smart.style", partStyle) } }
    @Published var partRepair = true { didSet { save("dict.smart.repair", partRepair) } }
    @Published var partCompose = true { didSet { save("dict.smart.compose", partCompose) } }

    private var loading = true

    func load() {
        loading = true
        on = bool("dict.on", true)
        key = HoldKey(rawValue: d.string(forKey: "dict.key") ?? "") ?? .eitherOption
        lang1 = d.string(forKey: "dict.lang1") ?? SpeechLangs.systemDefault
        lang2 = d.string(forKey: "dict.lang2") ?? ""
        langMode = d.string(forKey: "dict.langMode") ?? "auto"
        engine = EngineMode(rawValue: d.string(forKey: "dict.engine") ?? "") ?? (AppleSpeech.available ? .apple : .whisper)
        model = d.string(forKey: "dict.model") ?? "whisper-turbo-q5"
        livePreview = bool("dict.live", true)
        sounds = bool("dict.sounds", true)
        learn = bool("dict.learn", true)
        smart = bool("dict.smart", false)
        provider = d.string(forKey: "dict.provider") ?? "anthropic"
        anthropicModel = d.string(forKey: "dict.model.anthropic") ?? "claude-haiku-5-5"
        openaiModel = d.string(forKey: "dict.model.openai") ?? "gpt-5-mini"
        partPlace = bool("dict.smart.place", true); partStyle = bool("dict.smart.style", true)
        partRepair = bool("dict.smart.repair", true); partCompose = bool("dict.smart.compose", true)
        loading = false
    }

    private func save(_ k: String, _ v: Any) {
        guard !loading, Kit.shared?.uninstalling == false else { return }
        d.set(v, forKey: k)
    }

    /// языки, среди которых распознаём сейчас (с учётом стороны клавиши)
    func languages(rightSide: Bool) -> [String] {
        if lang2.isEmpty { return [lang1] }
        if key.hasSides && langMode == "sides" { return [rightSide ? lang2 : lang1] }
        return [lang1, lang2]
    }

    var hint: String {
        if !lang2.isEmpty && key.hasSides && langMode == "sides" {
            return L("hint.sides", SpeechLangs.name(lang1), SpeechLangs.name(lang2))
        }
        return L("hint.hold", key.short)
    }
}
