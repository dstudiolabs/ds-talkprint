// Свой словарь: названия, имена, термины. Помогает Whisper слышать их (подсказка), а варианты после «=» исправляются
// на Mac мгновенно, после любого распознавания. Плюс обучение: человек поправил слово в поле — запоминаем замену.
// Основа — DictationWords.swift и DictLearn из Помощника DStudio (без личного словаря владельца: у каждого свой).
import AppKit

enum DictWords {
    /// файл словаря в папке данных программы (при проверке — в профиле)
    nonisolated(unsafe) static var file = NSHomeDirectory() + "/Library/Application Support/ua.dstudio.dictation/words.txt"

    /// Файла нет — создать с подсказкой. Есть, но в нём только строки-комментарии (человек ещё ничего не вписал) —
    /// переписать подсказку на текущем языке программы.
    static func ensure() {
        if FileManager.default.fileExists(atPath: file) {
            let words = read().split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }
            guard words.isEmpty, read() != L("words.template") + "\n" else { return }
        }
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? (L("words.template") + "\n").write(toFile: file, atomically: true, encoding: .utf8)
    }

    static func read() -> String { (try? String(contentsOfFile: file, encoding: .utf8)) ?? "" }
    static func write(_ s: String) { try? s.write(toFile: file, atomically: true, encoding: .utf8) }

    /// название → ошибочные варианты, порядок как в файле
    static func load(_ text: String? = nil) -> [(term: String, wrong: [String])] {
        let s = text ?? read()
        return s.split(separator: "\n").compactMap { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty, !l.hasPrefix("#") else { return nil }
            let p = l.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let t = p.first, !t.isEmpty else { return nil }
            return (t, p.count > 1 ? p[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count > 2 } : [])
        }
    }

    /// замена целых слов без учёта регистра; длинные варианты раньше коротких
    static func fix(_ s: String, _ words: [(term: String, wrong: [String])]) -> String {
        var out = s
        let all = words.flatMap { w in w.wrong.map { (w.term, $0) } }.sorted { $0.1.count > $1.1.count }
        for (term, bad) in all {
            let body = NSRegularExpression.escapedPattern(for: bad).replacingOccurrences(of: " ", with: "[ \\-]+")
            guard let re = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + body + "(?![\\p{L}\\p{N}])", options: [.caseInsensitive]) else { continue }
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: NSRegularExpression.escapedTemplate(for: term))
        }
        return out
    }

    /// подсказка для Whisper: первые ~60 названий (Whisper берёт примерно 224 токена)
    static func prompt(_ words: [(term: String, wrong: [String])]) -> String {
        let list = words.prefix(60).map { $0.term }
        return list.isEmpty ? "" : list.joined(separator: ", ") + "."
    }
}

enum DictLearn {
    /// Что человек исправил: одно слово (или пара слов) внутри вставленного текста заменено на похожее «имя».
    static func pair(_ was: String, _ now: String, langs: [String]) -> (wrong: String, right: String)? {
        let a = tokens(was), b = tokens(now)
        guard !a.isEmpty, !b.isEmpty, abs(a.count - b.count) <= 2 else { return nil }
        var i = 0, j = 0
        while i < min(a.count, b.count), a[i] == b[i] { i += 1 }
        while j < min(a.count, b.count) - i, a[a.count - 1 - j] == b[b.count - 1 - j] { j += 1 }
        let x = a[i..<(a.count - j)], y = b[i..<(b.count - j)]
        guard (1...3).contains(x.count), (1...2).contains(y.count) else { return nil }
        let wrong = x.joined(separator: " "), right = y.joined(separator: " ")
        return worth(wrong, right, langs: langs) ? (wrong, right) : nil
    }
    static func tokens(_ s: String) -> [String] {
        s.split(whereSeparator: { $0.isWhitespace }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",.!?;:«»\"()…")) }.filter { !$0.isEmpty }
    }
    /// Запоминаем только названия: латиница, заглавные внутри или с заглавной; похоже по звучанию; заменяемое — не обычное слово
    static func worth(_ wrong: String, _ right: String, langs: [String]) -> Bool {
        guard wrong.count >= 4, right.count >= 3, wrong != right else { return false }
        let latin = right.range(of: "[A-Za-z]", options: .regularExpression) != nil
        let camel = right.dropFirst().contains { $0.isUppercase }
        guard latin || camel || right.first?.isUppercase == true else { return false }
        guard !right.contains("@"), right.range(of: #"\d{4,}"#, options: .regularExpression) == nil, right.count <= 40 else { return false }
        if !wrong.contains(" "), common(wrong, langs: langs) { return false }
        return likeness(wrong, right) >= 0.5
    }
    /// обычное слово выбранных языков (проверка орфографии macOS)
    static func common(_ w: String, langs: [String]) -> Bool {
        let c = NSSpellChecker.shared
        for l in langs where c.availableLanguages.contains(where: { $0.hasPrefix(l) }) {
            let r = c.checkSpelling(of: w.lowercased(), startingAt: 0, language: l, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
            if r.location == NSNotFound || r.length == 0 { return true }
        }
        return false
    }
    static func sound(_ s: String) -> [Character] {
        let t = s.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? s
        return Array(t.lowercased().replacingOccurrences(of: "c", with: "k").replacingOccurrences(of: "w", with: "v").replacingOccurrences(of: "y", with: "i").filter { $0.isLetter || $0.isNumber })
    }
    static func likeness(_ a: String, _ b: String) -> Double {
        let x = sound(a), y = sound(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var d = Array(0...y.count)
        for i in 1...x.count {
            var prev = d[0]; d[0] = i
            for j in 1...y.count { let t = d[j]; d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1)); prev = t }
        }
        return 1 - Double(d[y.count]) / Double(max(x.count, y.count))
    }

    /// дописать в словарь. false — уже было или пусто
    @discardableResult
    static func save(_ wrong: String, _ right: String, file: String = DictWords.file) -> Bool {
        let w = wrong.trimmingCharacters(in: .whitespaces), r = right.trimmingCharacters(in: .whitespaces)
        guard w.count > 2, r.count > 1, w != r, !(w + r).contains(where: { $0.isNewline || $0 == "=" || $0 == "," || $0 == "#" }) else { return false }
        let s = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        let known = DictWords.load(s)
        if known.contains(where: { $0.term == w || $0.wrong.contains { $0.lowercased() == w.lowercased() } }) { return false }
        var lines = s.components(separatedBy: "\n"), done = false
        for i in lines.indices where !lines[i].hasPrefix("#") {
            let term = lines[i].components(separatedBy: "=")[0].trimmingCharacters(in: .whitespaces)
            if term.lowercased() == r.lowercased(), !term.isEmpty {
                lines[i] = lines[i].contains("=") ? lines[i].trimmingCharacters(in: .whitespaces) + ", " + w : term + " = " + w
                done = true; break
            }
        }
        if !done {
            while lines.last?.isEmpty == true { lines.removeLast() }
            lines.append("\(r) = \(w)")
            lines.append("")
        }
        return (try? lines.joined(separator: "\n").write(toFile: file, atomically: true, encoding: .utf8)) != nil
    }
}
