// Самопроверка без микрофона, клавиатуры и экрана (хук `selftest <файл.json>`, круг function в bin/verify.sh):
// словарь и обучение, умная правка (запрос и ответ — через подменённую сеть, ключей не нужно), Связка ключей (своя
// тестовая запись), клавиша (события подаются в обработчик, в систему ничего не отправляется), капсула (кадр без
// экрана) и распознавание речи из файла: речь генерирует `say`, дальше — тот же путь, что у голоса с микрофона.
import AppKit
import AVFoundation

/// Подменённая сеть для проверки умной правки: отвечает как Claude / OpenAI и запоминает запрос
final class MockAI: URLProtocol {
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var lastBody: [String: Any] = [:]
    nonisolated(unsafe) static var reply = ""
    nonisolated(unsafe) static var status = 200
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        MockAI.lastRequest = request
        var data = request.httpBody
        if data == nil, let s = request.httpBodyStream {
            s.open(); var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: 4096); if n <= 0 { break }; d.append(buf, count: n) }
            s.close(); data = d
        }
        MockAI.lastBody = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        let path = request.url?.path ?? ""
        var json: [String: Any]
        if path.hasSuffix("/models") { json = ["data": [["id": "claude-haiku-5-5"], ["id": "gpt-5-mini"]]] }
        else if path.contains("chat/completions") { json = ["choices": [["message": ["role": "assistant", "content": MockAI.reply]]]] }
        else { json = ["content": [["type": "text", "text": MockAI.reply]], "stop_reason": "end_turn"] }
        if MockAI.status != 200 { json = ["error": ["message": "invalid x-api-key"]] }
        let body = try! JSONSerialization.data(withJSONObject: json)
        let resp = HTTPURLResponse(url: request.url!, statusCode: MockAI.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
enum SelfTest {
    /// речь из текста: say → aiff (голос языка), без звука на динамиках
    nonisolated static func speech(_ text: String, voice: String, to url: URL) -> Bool {
        let (rc, _) = DStudioDictation.run("/usr/bin/say", ["-v", voice, "-o", url.path, text], timeout: 30)
        return rc == 0 && FileManager.default.fileExists(atPath: url.path)
    }

    /// звук файла → 16 кГц моно (как с микрофона)
    nonisolated static func pcm16k(_ url: URL) -> [Float] {
        guard let f = try? AVAudioFile(forReading: url),
              let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: f.processingFormat, to: out),
              let src = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)) else { return [] }
        try? f.read(into: src)
        let cap = AVAudioFrameCount(Double(src.frameLength) * 16000 / f.processingFormat.sampleRate) + 1024
        guard let dst = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: cap) else { return [] }
        var given = false
        conv.convert(to: dst, error: nil) { _, st in
            if given { st.pointee = .endOfStream; return nil }
            given = true; st.pointee = .haveData; return src
        }
        guard let p = dst.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: p, count: Int(dst.frameLength)))
    }

    static func write(_ r: [String: Any], _ out: String) {
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: URL(fileURLWithPath: out), options: .atomic) }
    }

    nonisolated static func similar(_ got: String, _ want: [String]) -> Bool {
        let g = got.lowercased()
        return want.allSatisfy { g.contains($0) }
    }

    static func run(out: String, waited: Int = 0) {
        // движок только что скачан/положен — дождаться распаковки и загрузки модели (до 8 с)
        if waited < 40, Recognizer.shared.unpacking || Recognizer.shared.warming {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { run(out: out, waited: waited + 1) }
            return
        }
        var r: [String: Any] = [:]
        func check(_ name: String, _ ok: Bool, _ why: @autoclosure () -> String = "") { r[name] = ok ? "ok" : "FAIL " + why() }
        let t0 = Date()

        // 1. словарь: замена вариантов, длинные раньше коротких, целые слова
        let words = DictWords.load("# comment\nClaude Code = klod kod, cloud code\nClaude = klod\nGitHub = git hub\n")
        check("words_load", words.count == 3, "\(words.count)")
        let fixed = DictWords.fix("open cloud code and klod, then git-hub. klodik stays", words)
        check("words_fix_whole_longest_first", fixed == "open Claude Code and Claude, then GitHub. klodik stays", fixed)
        check("words_whisper_prompt", DictWords.prompt(words) == "Claude Code, Claude, GitHub.", DictWords.prompt(words))
        let tmp = NSTemporaryDirectory() + "dict-words-\(UUID().uuidString).txt"
        try? "# t\n".write(toFile: tmp, atomically: true, encoding: .utf8)
        let s1 = DictLearn.save("Divan Holl", "DivanHall", file: tmp), s2 = DictLearn.save("Divan Holl", "DivanHall", file: tmp)
        check("learn_save_no_duplicates", s1 && !s2 && DictWords.load(DictWords.read(tmp)).first?.term == "DivanHall")
        try? FileManager.default.removeItem(atPath: tmp)
        let pr = DictLearn.pair("we ordered from Divan Holl yesterday", "we ordered from DivanHall yesterday", langs: ["en"])
        check("learn_pair_detects_name", pr?.wrong == "Divan Holl" && pr?.right == "DivanHall", "\(String(describing: pr))")
        check("learn_ignores_common_words", DictLearn.pair("we have a meeting today", "we have a meeting tomorrow", langs: ["en"]) == nil)

        // 2. умная правка: место, «ответь», поправка, приём ответа
        check("smart_place_telegram_chat", DictPlace.detect(bundle: "ru.keepcoder.Telegram", title: "Max – Telegram").kind == .chat)
        check("smart_place_terminal", DictPlace.detect(bundle: "com.googlecode.iterm2", title: "zsh").kind == .terminal)
        check("smart_place_gmail_mail", DictPlace.detect(bundle: "com.google.Chrome", title: "Inbox - Gmail").kind == .mail)
        check("smart_compose_only_in_chat", DictSmart.wantsCompose("reply that we will come tomorrow", .chat) && !DictSmart.wantsCompose("reply that we will come", .ai))
        check("smart_detects_self_correction", DictSmart.hasRepair("at three, no, at four") && !DictSmart.hasRepair("see you at four"))
        let good = DictSmart.accept("lets meet at three no at four tomorrow", "Let's meet at four tomorrow.", compose: false, repair: true)
        let bad = DictSmart.accept("lets meet at four tomorrow", "Sure! I'd be happy to help you schedule a meeting. Here are some options for you to consider today.", compose: false, repair: false)
        check("smart_accepts_edit_rejects_answer", good != nil && bad == nil)

        // 3. обращение к ИИ — через подменённую сеть (ключ пользователя, ключей студии нет)
        URLProtocol.registerClass(MockAI.self)
        AIClient.testProtocols = [MockAI.self]
        MockAI.reply = "Let's meet at four tomorrow."
        let ca = AIClient(provider: "anthropic", key: "sk-ant-test-key-000000000000", model: "claude-haiku-5-5", base: nil)
        let ra = DictSmart.run("lets meet at three no at four tomorrow", DictPlace(kind: .chat), DictOptions(), ["DStudio"], client: ca)
        let hA = MockAI.lastRequest
        check("ai_claude_user_key_official_host", hA?.url?.host == "api.anthropic.com" && hA?.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test-key-000000000000"
              && hA?.value(forHTTPHeaderField: "anthropic-version") != nil, hA?.url?.absoluteString ?? "no request")
        check("ai_claude_model_text_only", (MockAI.lastBody["model"] as? String) == "claude-haiku-5-5" && "\(MockAI.lastBody["messages"] ?? "")".contains("<transcript>"))
        check("ai_claude_edit_applied", ra == "Let's meet at four tomorrow.", ra ?? "nil")
        let co = AIClient(provider: "openai", key: "sk-test-openai-000000000000", model: "gpt-5-mini", base: nil)
        let ro = DictSmart.run("lets meet at three no at four tomorrow", DictPlace(kind: .other), DictOptions(), [], client: co)
        check("ai_openai_bearer_user_key", MockAI.lastRequest?.url?.host == "api.openai.com" && MockAI.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-openai-000000000000" && ro != nil)
        MockAI.status = 401
        let bad401 = ca.complete(system: "x", user: "y", timeout: 5)
        check("ai_bad_key_human_error", bad401.text == nil && bad401.error == L("ai.err.key"), bad401.error ?? "")
        MockAI.status = 200
        let (ce, _) = ca.check()
        check("ai_key_check_models", ce == nil, ce ?? "")
        AIClient.testProtocols = nil
        URLProtocol.unregisterClass(MockAI.self)

        // 4. Связка ключей — своя тестовая запись (профиль проверки), настоящий ключ не трогаем
        let svc = KeyStore.service
        KeyStore.set("anthropic", "sk-ant-selftest")
        let got = KeyStore.get("anthropic")
        KeyStore.remove("anthropic")
        check("keychain_roundtrip_test_entry", svc.contains(".profile.") && got == "sk-ant-selftest" && KeyStore.get("anthropic") == nil, svc)

        // 5. клавиша: события подаются прямо в обработчик
        let ctl = DictController.shared, p = DictPrefs.shared
        let keep = p.key
        ctl.simulated = true
        p.key = .eitherOption
        ctl.simulate([(.flagsChanged, .maskAlternate, 58)])
        let armed = ctl.state == .armed
        ctl.simulate([(.keyDown, .maskAlternate, 0)])
        check("key_option_alone_arms_letter_cancels", armed && ctl.state == .idle, ctl.state.rawValue)
        ctl.simulate([(.flagsChanged, [.maskAlternate, .maskCommand], 58)])
        check("key_option_with_command_ignored", ctl.state == .idle, ctl.state.rawValue)
        p.key = .rightCommand
        ctl.simulate([(.flagsChanged, .maskCommand, 55)])
        let leftIgnored = ctl.state == .idle
        ctl.simulate([(.flagsChanged, .maskCommand, 54)])
        let rightArmed = ctl.state == .armed
        ctl.simulate([(.flagsChanged, [], 54)])
        check("key_right_command_only_right", leftIgnored && rightArmed && ctl.state == .idle)
        p.key = keep

        // 6. капсула: кадр без экрана, знак и текст нарисованы
        let img = DictScene.snapshot(kind: "listening", text: "check one two", dark: true)
        let rep = img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }
        var lime = 0
        if let rep { for x in stride(from: 0, to: rep.pixelsWide, by: 6) { for y in stride(from: 0, to: rep.pixelsHigh, by: 6) {
            if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.greenComponent > 0.8, c.redComponent > 0.6, c.blueComponent < 0.5 { lime += 1 }
        } } }
        check("hud_offscreen_lime_logo", lime > 10, "\(lime) px")

        // 7. распознавание речи из файла (say → тот же путь, что у микрофона)
        let rec = Recognizer.shared
        r["info_apple_speech"] = AppleSpeech.available ? "yes" : "no (needs macOS 26)"
        r["info_whisper"] = rec.whisperReady ? "\(rec.activeModel ?? "")" : "no engine or model: Whisper skipped"
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dict-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ru = dir.appendingPathComponent("ru.aiff"), uk = dir.appendingPathComponent("uk.aiff")
        let haveRU = speech("Привет, это проверка диктовки. Завтра в три часа встреча.", voice: "Milena", to: ru)   // i18n-ignore
        let haveUK = speech("Добрий день, сьогодні гарна погода.", voice: "Lesya", to: uk)   // i18n-ignore
        let engine = rec.enginePath, model = rec.activeModel.flatMap { Kit.shared.components.file(for: $0)?.path }
        let ready = rec.whisperReady

        // путь целиком: «нажали» → звук из файла → «отпустили» → распознано → словарь → доставка (в тесте — в список)
        let keepL1 = p.lang1, keepL2 = p.lang2, keepEngine = p.engine
        p.lang1 = "ru"; p.lang2 = "uk"
        if ready { p.engine = .whisper }      // путь целиком — через точное распознавание, если оно установлено
        let deliveredBefore = ctl.deliveredForTest.count
        if haveRU, rec.effective != nil {
            ctl.testAudio = ru
            ctl.forceArmForTest()
        }
        Task.detached {
            var found: [String: String] = [:]
            if haveUK, ready, let e = engine, let m = model {
                let t = Date()
                let pcm = SelfTest.pcm16k(uk)
                let (text, lang) = Recognizer.recognize(pcm: pcm, apple: ("", ""), langs: ["ru", "uk"], mode: .whisper, engine: e, model: m, words: [])
                found["whisper_file_uk_detected_among_ru_uk"] = SelfTest.similar(text, ["сьогодні", "погода"]) && lang == "uk" ? "ok" : "FAIL «\(text)» \(lang)"   // i18n-ignore
                found["info_whisper_time"] = String(format: "%.1f s, %@", Date().timeIntervalSince(t), text)
            }
            let foundNow = found
            await MainActor.run {
                for (k, v) in foundNow { r[k] = v }
                guard haveRU, rec.effective != nil else {
                    r["full_path"] = haveRU ? "no Apple and no Whisper: skipped" : "FAIL say produced no audio"
                    finishUp()
                    return
                }
                // «отпустили клавишу» через 0,6 с — звук из файла уже подан
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    ctl.finishForTest()
                    waitDelivered(0)
                }
            }
        }
        func waitDelivered(_ n: Int) {
            if ctl.deliveredForTest.count > deliveredBefore || n > 60 || ctl.state == .idle && n > 3 {
                let text = ctl.deliveredForTest.count > deliveredBefore ? ctl.deliveredForTest.last! : ""
                check("full_path_key_speech_ru_to_cursor_\(rec.effective?.rawValue ?? "none")", similar(text, ["провер", "встреч"]), "«\(text)» \(ctl.lastError ?? "")")   // i18n-ignore
                r["info_full_path_text"] = "«\(text)» [\(ctl.lastLang)]"
                finishUp(); return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waitDelivered(n + 1) }
        }
        func finishUp() {
            ctl.testAudio = nil; ctl.simulated = false
            p.lang1 = keepL1; p.lang2 = keepL2
            if p.engine != keepEngine { p.engine = keepEngine }
            try? FileManager.default.removeItem(at: dir)
            r["info_selftest_time"] = String(format: "%.1f s", Date().timeIntervalSince(t0))
            r["ALL"] = r.values.compactMap { $0 as? String }.contains { $0.hasPrefix("FAIL") } ? "FAIL" : "ok"
            write(r, out)
        }
    }

    /// Распознать файл (проверка разных языков и моделей): тот же путь, что у голоса — без микрофона
    static func recognizeFile(_ url: URL, out: String) {
        let rec = Recognizer.shared, p = DictPrefs.shared
        let mode = rec.effective ?? .apple
        let engine = rec.enginePath, model = rec.activeModel.flatMap { Kit.shared.components.file(for: $0)?.path }
        let langs = [p.lang1] + (p.lang2.isEmpty ? [] : [p.lang2])
        let useApple = mode == .apple
        Task.detached {
            let t = Date()
            var apple = ("", langs[0])
            if useApple {
                let s = RecSession(langs: langs, useApple: true, prefer: langs[0])
                try? await s.feedFile(url)
                let (a, l, _) = await s.finish()
                apple = (a, l)
            }
            let pcm = SelfTest.pcm16k(url)
            let (text, lang) = Recognizer.recognize(pcm: pcm, apple: apple, langs: langs, mode: mode, engine: engine, model: model, words: DictWords.load())
            let fixed = DictWords.fix(text, DictWords.load())
            let res: [String: Any] = ["text": fixed, "lang": lang, "engine": mode.rawValue, "model": model.map { ($0 as NSString).lastPathComponent } ?? "",
                                      "seconds": Date().timeIntervalSince(t), "audioSeconds": Double(pcm.count) / 16000]
            await MainActor.run { SelfTest.write(res, out) }
        }
    }
}

extension DictWords {
    static func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
}
