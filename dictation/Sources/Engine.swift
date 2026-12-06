// Распознавание речи на Mac.
//   «Быстро» — Apple (SpeechAnalyzer, встроено в macOS 26+): живой текст, пока говорите; языковые пакеты ставит macOS.
//   «Точно» — Whisper (whisper.cpp): движок и модель человек ставит в «Компонентах»; распознаёт после отпускания клавиши.
// Голос никуда не уходит: всё на этом Mac. Звук держим в памяти (16 кГц моно) и забываем сразу после распознавания.
// Основа — DictationCore.swift из Помощника DStudio (там русский и украинский; здесь — любые выбранные языки).
import AVFoundation
import Foundation
import Speech

enum AppleSpeech {
    static var available: Bool { if #available(macOS 26.0, *) { return true } else { return false } }

    /// Языковые пакеты Apple для выбранных языков (если их ещё нет — macOS докачает со своих серверов)
    static func prepare(_ langs: [String]) async -> String? {
        guard #available(macOS 26.0, *) else { return L("err.apple.macos") }
        var mods: [DictationTranscriber] = []
        for l in langs {
            guard let loc = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: SpeechLangs.appleLocale(l))) else { continue }
            mods.append(DictationTranscriber(locale: loc, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: []))
        }
        if mods.isEmpty { return L("err.apple.lang", langs.map(SpeechLangs.name).joined(separator: ", ")) }
        do {
            if let r = try await AssetInventory.assetInstallationRequest(supporting: mods) { try await r.downloadAndInstall() }
            return nil
        } catch { return L("err.apple.assets", error.localizedDescription) }
    }

    static func supports(_ lang: String) async -> Bool {
        guard #available(macOS 26.0, *) else { return false }
        return await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: SpeechLangs.appleLocale(lang))) != nil
    }
}

/// Один язык Apple: расшифровщик, его поток звука и накопленный текст
@available(macOS 26.0, *)
final class DictLane: @unchecked Sendable {
    let id: String
    let locale: Locale
    let tr: DictationTranscriber
    let analyzer: SpeechAnalyzer
    private let stream: AsyncStream<AnalyzerInput>
    private let feed: AsyncStream<AnalyzerInput>.Continuation
    private var reader: Task<Void, Never>?
    private let lock = NSLock()
    private var done = "", tail = "", sum = 0.0, chars = 0.0, tailSum = 0.0, tailChars = 0.0
    var onChange: () -> Void = {}

    init?(_ id: String) async {
        guard let loc = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: SpeechLangs.appleLocale(id))) else { return nil }
        self.id = id
        locale = loc
        tr = DictationTranscriber(locale: loc, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults, .frequentFinalization],
                                  attributeOptions: [.transcriptionConfidence])
        analyzer = SpeechAnalyzer(modules: [tr])
        (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
    }

    func start() async throws {
        reader = Task { [weak self] in
            guard let results = self?.tr.results else { return }
            do { for try await r in results { self?.take(r) } } catch {}
        }
        try await analyzer.start(inputSequence: stream)
    }

    private func take(_ r: DictationTranscriber.Result) {
        let s = String(r.text.characters)
        var a = 0.0, n = 0.0
        for run in r.text.runs {
            let len = Double(r.text[run.range].characters.count)
            if let c = run.transcriptionConfidence { a += c * len; n += len }
        }
        lock.lock()
        if r.isFinal { done += s; sum += a; chars += n; tail = ""; tailSum = 0; tailChars = 0 } else { tail = s; tailSum = a; tailChars = n }
        lock.unlock()
        onChange()
    }

    func push(_ b: AVAudioPCMBuffer) { feed.yield(AnalyzerInput(buffer: b)) }

    func finish() async {
        feed.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await reader?.value
    }

    func drop() { feed.finish(); reader?.cancel(); Task { await analyzer.cancelAndFinishNow() } }

    var text: String { lock.lock(); defer { lock.unlock() }; return (done + tail).trimmingCharacters(in: .whitespacesAndNewlines) }
    /// уверенность 0…1 по всему сказанному (не для всех языков Apple её сообщает — тогда 0)
    var score: Double { lock.lock(); defer { lock.unlock() }; let n = chars + tailChars; return n > 0 ? (sum + tailSum) / n : 0 }
}

/// Одна диктовка: микрофон (или файл) → звук 16 кГц для Whisper и, если нужно, живой текст Apple
final class RecSession: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let q = DispatchQueue(label: "ua.dstudio.dictation.rec")
    private let langs: [String]
    private let useApple: Bool
    private let prefer: String
    private var lanes: [AnyObject] = []
    private var appleFmt: AVAudioFormat?
    private var appleConv: AVAudioConverter?
    private var early: [AVAudioPCMBuffer] = []
    private var ready = false, closed = false
    private var pcmConv: AVAudioConverter?
    private let pcmFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    /// звук 16 кГц моно — только в памяти
    private(set) var pcm: [Float] = []
    var seconds: Double { q.sync { Double(pcm.count) / 16000 } }
    var onText: (String) -> Void = { _ in }
    var onLevel: (Float) -> Void = { _ in }

    /// langs — языки речи; useApple — запускать распознавание Apple (живой текст / быстрый режим)
    init(langs: [String], useApple: Bool, prefer: String) {
        self.langs = langs; self.useApple = useApple && AppleSpeech.available; self.prefer = prefer
        if !self.useApple { ready = true }
    }

    func start() throws {
        let input = engine.inputNode
        let f = input.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0 else { throw NSError(domain: "dictation", code: 1, userInfo: [NSLocalizedDescriptionKey: L("err.nomic")]) }
        input.installTap(onBus: 0, bufferSize: 1024, format: f) { [weak self] b, _ in self?.heard(b) }
        engine.prepare()
        try engine.start()
        if useApple { Task { await warm() } }
    }

    private func warm() async {
        guard #available(macOS 26.0, *) else { return }
        var made: [DictLane] = []
        // только языки, чьи пакеты Apple уже стоят: без пакета анализатор ждёт бесконечно (пакеты ставит warmUp)
        let have = Set(await DictationTranscriber.installedLocales.map { $0.identifier(.bcp47) })
        for l in langs { if let x = await DictLane(l), have.contains(x.locale.identifier(.bcp47)) { made.append(x) } }
        let best = made.isEmpty ? nil : await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: made.map { $0.tr })
        for x in made {
            x.onChange = { [weak self] in self?.changed() }
            try? await x.start()
        }
        let ls = made
        q.sync {
            if self.closed { ls.forEach { $0.drop() }; return }
            self.lanes = ls; self.appleFmt = best; self.ready = true
            let wait = self.early; self.early = []
            wait.forEach { self.toApple($0) }
        }
    }

    private func heard(_ b: AVAudioPCMBuffer) {
        if let p = b.floatChannelData?[0] {
            var s: Float = 0
            for i in 0..<Int(b.frameLength) { s += p[i] * p[i] }
            let rms = sqrt(s / Float(max(1, b.frameLength)))
            onLevel(min(1, max(0, (20 * log10(max(rms, 1e-6)) + 52) / 38)))
        }
        guard let c = b.copy() as? AVAudioPCMBuffer else { return }
        q.async { self.take(c) }
    }

    /// на очереди q
    private func take(_ b: AVAudioPCMBuffer) {
        guard !closed else { return }
        toPCM(b)
        guard useApple else { return }
        if ready { toApple(b) } else { early.append(b) }
    }

    private func convert(_ b: AVAudioPCMBuffer, to f: AVAudioFormat, using conv: inout AVAudioConverter?) -> AVAudioPCMBuffer? {
        if b.format == f { return b }
        if conv == nil || conv!.inputFormat != b.format { conv = AVAudioConverter(from: b.format, to: f); conv?.primeMethod = .none }
        let cap = AVAudioFrameCount(Double(b.frameLength) * f.sampleRate / b.format.sampleRate) + 32
        guard let c = conv, let o = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: cap) else { return nil }
        var given = false
        c.convert(to: o, error: nil) { _, st in
            if given { st.pointee = .noDataNow; return nil }
            given = true; st.pointee = .haveData; return b
        }
        return o.frameLength > 0 ? o : nil
    }

    private func toPCM(_ b: AVAudioPCMBuffer) {
        guard let o = convert(b, to: pcmFmt, using: &pcmConv), let p = o.floatChannelData?[0] else { return }
        pcm.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(o.frameLength)))
        if pcm.count > 16000 * 600 { pcm.removeFirst(pcm.count - 16000 * 600) }     // не больше 10 минут
    }

    private func toApple(_ b: AVAudioPCMBuffer) {
        guard #available(macOS 26.0, *), let f = appleFmt, let out = convert(b, to: f, using: &appleConv) else { return }
        for case let l as DictLane in lanes { l.push(out) }
    }

    /// проверка без микрофона: тот же путь, звук из файла
    func feedFile(_ url: URL) async throws {
        let file = try AVAudioFile(forReading: url)
        if useApple { await warm() }
        while file.framePosition < file.length, let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1600) {
            try file.read(into: b, frameCount: 1600)
            q.sync { self.take(b) }
        }
    }

    /// Какой язык Apple ведёт. Уверенность Apple сообщает не для всех языков (для украинского — 0, проверено в Помощнике 03.12.2026):
    /// своя речь даёт 0,85–0,98, чужая «на этом языке» — около 0,5. Поэтому язык с уверенностью ниже границы уступает языку
    /// без уверенности; граница 0,66 для основного языка и 0,74 для остальных. Если уверенность есть у всех — у кого выше.
    private func leader() -> (String, String)? {
        guard #available(macOS 26.0, *) else { return nil }
        let live = lanes.compactMap { $0 as? DictLane }.filter { !$0.text.isEmpty }
        if live.isEmpty { return nil }
        if live.count == 1 { return (live[0].text, live[0].id) }
        let sure = live.filter { $0.score > 0 }, blind = live.filter { $0.score == 0 }
        let pick: DictLane
        if let best = sure.max(by: { a, b in
            if abs(a.score - b.score) < 0.04 { return (a.id == prefer ? 1 : 0) < (b.id == prefer ? 1 : 0) }
            return a.score < b.score
        }) {
            let edge = best.id == prefer ? 0.66 : 0.74
            pick = blind.isEmpty || best.score >= edge ? best : (blind.first { $0.id == prefer } ?? blind[0])
        } else {
            pick = live.first { $0.id == prefer } ?? live[0]
        }
        return (pick.text, pick.id)
    }

    private func changed() { q.async { if !self.closed, let l = self.leader(), !l.0.isEmpty { self.onText(l.0) } } }

    private func stopMic() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
    }

    /// Договорили: досчитать Apple (если был) и вернуть (текст Apple, язык Apple, звук)
    func finish() async -> (String, String, [Float]) {
        stopMic()
        if useApple {
            for _ in 0..<60 { if q.sync(execute: { ready }) { break }; try? await Task.sleep(for: .milliseconds(50)) }
            if #available(macOS 26.0, *) {
                let ls = q.sync { lanes.compactMap { $0 as? DictLane } }
                // досчитать все языки, но не дольше 5 с: зависший анализатор не должен держать диктовку
                await withTaskGroup(of: Void.self) { g in
                    g.addTask { await withTaskGroup(of: Void.self) { gg in for l in ls { gg.addTask { await l.finish() } } } }
                    g.addTask { try? await Task.sleep(for: .seconds(5)) }
                    await g.next(); g.cancelAll()
                }
            }
        }
        return q.sync {
            closed = true
            let l = leader()
            let audio = pcm; pcm = []
            return (l?.0 ?? "", l?.1 ?? (langs.first ?? prefer), audio)
        }
    }

    func cancel() {
        stopMic()
        q.async {
            self.closed = true; self.early = []; self.pcm = []
            if #available(macOS 26.0, *) { self.lanes.compactMap { $0 as? DictLane }.forEach { $0.drop() } }
        }
    }
}

/// Whisper: движок (whisper.framework из «Компонентов») и выбранная модель, держим загруженными.
final class WhisperRuntime: @unchecked Sendable {
    static let shared = WhisperRuntime()
    private let q = DispatchQueue(label: "ua.dstudio.dictation.whisper", qos: .userInitiated)
    private var loadedModel = ""
    private(set) var version = ""
    private(set) var lastError: String?

    /// загрузить движок и модель (если ещё не загружены). nil — готово, иначе текст ошибки
    @discardableResult
    func ensure(engine: String, model: String) -> String? {
        q.sync {
            if ds_whisper_is_open() == 0 {
                var err = [CChar](repeating: 0, count: 512)
                let rc = ds_whisper_open(engine, &err, 512)
                if rc != 0 {
                    lastError = rc == -2 ? L("err.engine.version", String(cString: err)) : L("err.engine.open", String(cString: err))
                    return lastError
                }
                version = String(cString: ds_whisper_version())
            }
            if loadedModel != model {
                let gpu = ProcessInfo.processInfo.environment["DICT_NO_GPU"] != "1"
                if ds_whisper_load(model, gpu) != 0 { loadedModel = ""; lastError = L("err.model.load"); return lastError }
                loadedModel = model
            }
            lastError = nil
            return nil
        }
    }

    var isLoaded: Bool { q.sync { !loadedModel.isEmpty } }

    /// распознать; langs — среди каких языков (один — на нём), prompt — названия из словаря
    func transcribe(_ pcm: [Float], langs: [String], prompt: String) -> (String, String)? {
        q.sync {
            guard !loadedModel.isEmpty, !pcm.isEmpty else { return nil }
            var out = [CChar](repeating: 0, count: 65536), lang = [CChar](repeating: 0, count: 16)
            let threads = Int32(max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
            let rc = pcm.withUnsafeBufferPointer { p in
                ds_whisper_run(p.baseAddress, Int32(p.count), langs.joined(separator: ","), prompt, threads, &out, 65536, &lang, 16)
            }
            guard rc == 0 else { return nil }
            let t = String(cString: out).split(whereSeparator: { $0.isNewline }).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return (t, String(cString: lang))
        }
    }

    func abort() { ds_whisper_abort(1) }
    func unload() { q.sync { ds_whisper_unload(); loadedModel = "" } }
}

/// Что сейчас умеет распознавание: для панели и настроек
@MainActor
final class Recognizer: ObservableObject {
    static let shared = Recognizer()
    /// пакеты Apple для выбранных языков: nil — ещё не знаем, "" — готово, иначе ошибка
    @Published var appleProblem: String?
    @Published var whisperProblem: String?
    @Published var warming = false
    @Published var unpacking = false

    nonisolated static let engineID = "whisper-engine"
    static let modelIDs = ["whisper-tiny", "whisper-base", "whisper-small", "whisper-turbo-q5", "whisper-turbo"]

    var comps: ComponentManager { Kit.shared.components }

    /// путь к библиотеке движка (после распаковки) или nil
    var enginePath: String? {
        guard comps.state(Self.engineID) == .installed, let zip = comps.file(for: Self.engineID) else { return nil }
        let lib = zip.deletingLastPathComponent().appendingPathComponent("whisper.framework/Versions/A/whisper").path
        return FileManager.default.fileExists(atPath: lib) ? lib : nil
    }
    var engineInstalled: Bool { enginePath != nil }
    var installedModels: [String] { Self.modelIDs.filter { comps.state($0) == .installed } }
    /// выбранная модель, а если её нет — лучшая из установленных
    var activeModel: String? {
        let p = DictPrefs.shared.model
        if comps.state(p) == .installed { return p }
        return installedModels.last
    }
    var whisperReady: Bool { engineInstalled && activeModel != nil }

    /// Что будет распознавать на самом деле
    var effective: EngineMode? {
        let want = DictPrefs.shared.engine
        if want == .whisper && whisperReady { return .whisper }
        if want == .apple && AppleSpeech.available { return .apple }
        if whisperReady { return .whisper }
        if AppleSpeech.available { return .apple }
        return nil
    }

    /// Распаковать движок после скачивания: из официального архива берём только whisper.framework для macOS
    func unpackEngineIfNeeded() {
        guard comps.state(Self.engineID) == .installed, let zip = comps.file(for: Self.engineID) else { return }
        let dir = zip.deletingLastPathComponent()
        let fw = dir.appendingPathComponent("whisper.framework")
        if FileManager.default.fileExists(atPath: fw.appendingPathComponent("Versions/A/whisper").path) { return }
        if unpacking { return }          // вызывают и при старте, и по смене состояний компонентов — распаковка одна
        unpacking = true
        let z = zip.path
        DispatchQueue.global(qos: .userInitiated).async {
            let (_, list) = run("/usr/bin/unzip", ["-Z1", z], timeout: 60)
            guard let inner = list.split(separator: "\n").map(String.init).first(where: { $0.hasSuffix("macos-arm64_x86_64/whisper.framework/") }) else {
                DispatchQueue.main.async { self.unpacking = false; self.whisperProblem = L("err.engine.unpack") }; return
            }
            let tmp = dir.appendingPathComponent(".unpack")
            try? FileManager.default.removeItem(at: tmp)
            let (rc, _) = run("/usr/bin/unzip", ["-q", "-o", z, inner + "*", "-d", tmp.path], timeout: 120)
            let src = tmp.appendingPathComponent(inner)
            var ok = false
            if rc == 0, FileManager.default.fileExists(atPath: src.path) {
                try? FileManager.default.removeItem(at: fw)
                ok = (try? FileManager.default.moveItem(at: src, to: fw)) != nil
            }
            try? FileManager.default.removeItem(at: tmp)
            DispatchQueue.main.async {
                self.unpacking = false
                self.whisperProblem = ok ? nil : L("err.engine.unpack")
                self.objectWillChange.send()
                if ok { self.warmUp() }
            }
        }
    }

    /// Подготовить выбранное заранее, чтобы первая диктовка была быстрой
    func warmUp() {
        objectWillChange.send()
        let p = DictPrefs.shared
        let langs = [p.lang1] + (p.lang2.isEmpty ? [] : [p.lang2])
        if AppleSpeech.available && (p.engine == .apple || p.livePreview) && !Kit.shared.isTest {
            Task { let e = await AppleSpeech.prepare(langs); self.appleProblem = e ?? "" }
        }
        guard p.engine == .whisper, let lib = enginePath, let m = activeModel, let file = comps.file(for: m)?.path else { return }
        warming = true
        DispatchQueue.global(qos: .utility).async {
            let e = WhisperRuntime.shared.ensure(engine: lib, model: file)
            DispatchQueue.main.async { self.warming = false; self.whisperProblem = e }
        }
    }

    /// Распознать сказанное. appleText — то, что услышал Apple (если был). Возвращает (текст, язык).
    nonisolated static func recognize(pcm: [Float], apple: (String, String), langs: [String], mode: EngineMode,
                                      engine: String?, model: String?, words: [(term: String, wrong: [String])]) -> (String, String) {
        guard mode == .whisper, let lib = engine, let m = model, pcm.count > 16000 * 3 / 10 else { return apple }
        if WhisperRuntime.shared.ensure(engine: lib, model: m) != nil { return apple }
        guard let (t, l) = WhisperRuntime.shared.transcribe(pcm, langs: langs, prompt: DictWords.prompt(words)), !t.isEmpty else { return apple }
        // на тишине и шуме Whisper умеет «досочинять»: если Apple слышал, длина должна быть похожей
        let n = t.split(separator: " ").count, a = apple.0.split(separator: " ").count
        if a > 0, !(n <= a * 2 + 3 && n * 2 + 2 >= a) { return apple }
        if a == 0, Self.hallucination(t) { return ("", l) }
        return (t, l.isEmpty ? apple.1 : l)
    }

    /// Типичные «фразы из воздуха» Whisper на тишине (субтитры, благодарности)
    nonisolated static func hallucination(_ t: String) -> Bool {
        let s = t.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if s.isEmpty { return true }
        let junk = ["thank you", "thanks for watching", "you", "субтитры", "продолжение следует", "дякую за перегляд", "спасибо за просмотр", "редактор субтитров"]   // i18n-ignore
        return junk.contains { s == $0 || (s.hasPrefix($0) && s.count < $0.count + 12) }
    }
}
