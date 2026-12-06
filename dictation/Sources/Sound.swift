// Сигнал диктовки — один мягкий приглушённый тон, как касание по дереву. Начало чуть вверх, конец чуть вниз, отмена ниже.
// Звук считаем сами, файлов нет (из Помощника DStudio, DictationSound.swift).
import AVFoundation

enum DictSound: String, CaseIterable {
    case start, end, cancel

    private static let rate = 48000.0
    private static var players: [DictSound: AVAudioPlayer] = [:]

    /// (частота, начало, длительность, громкость)
    private var notes: [(f: Double, at: Double, len: Double, v: Double)] {
        switch self {
        case .start: return [(246.94, 0, 0.15, 1)]
        case .end: return [(220.00, 0, 0.13, 1)]
        case .cancel: return [(164.81, 0, 0.13, 1)]
        }
    }

    func samples() -> [(Float, Float)] {
        let total = notes.map { $0.at + $0.len }.max()! + 0.02
        var out = [(Float, Float)](repeating: (0, 0), count: Int(total * Self.rate))
        // почти чистый низкий тон: ни звона, ни верха; высота чуть плывёт, чтобы не было «писка»
        let parts: [(k: Double, a: Double, d: Double)] = [(1, 1, 26), (2, 0.10, 45), (0.5, 0.35, 22)]
        let bend = self == .start ? 0.07 : -0.07
        for (n, note) in notes.enumerated() {
            let pan = notes.count == 1 ? 0 : (Double(n) / Double(notes.count - 1) - 0.5) * 0.5
            let l = cos((pan + 0.5) * .pi / 2) * 1.414, r = sin((pan + 0.5) * .pi / 2) * 1.414
            let from = Int(note.at * Self.rate), cnt = Int(note.len * Self.rate)
            for i in 0..<cnt where from + i < out.count {
                let t = Double(i) / Self.rate
                var s = 0.0
                for p in parts where note.f * p.k < 18000 { s += p.a * exp(-p.d * t) * sin(2 * .pi * note.f * p.k * (t + bend * t * t / (2 * note.len))) }
                let up = min(1, t / 0.014), attack = 0.5 - 0.5 * cos(.pi * up), tail = min(1, (note.len - t) / 0.05)      // мягкое начало, без щелчков
                s *= attack * tail * note.v
                out[from + i].0 += Float(s * l); out[from + i].1 += Float(s * r)
            }
        }
        let peak = out.reduce(Float(0)) { max($0, abs($1.0), abs($1.1)) }
        let g = peak > 0 ? 0.5 / peak : 0
        return out.map { ($0.0 * g, $0.1 * g) }
    }

    func wav() -> Data {
        let s = samples()
        var d = Data()
        func u32(_ x: Int) { withUnsafeBytes(of: UInt32(x).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ x: Int) { withUnsafeBytes(of: UInt16(x).littleEndian) { d.append(contentsOf: $0) } }
        let bytes = s.count * 4
        d.append(Data("RIFF".utf8)); u32(36 + bytes); d.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(2); u32(Int(Self.rate)); u32(Int(Self.rate) * 4); u16(4); u16(16)
        d.append(Data("data".utf8)); u32(bytes)
        for (l, r) in s { for v in [l, r] { withUnsafeBytes(of: Int16(max(-1, min(1, v)) * 32767).littleEndian) { d.append(contentsOf: $0) } } }
        return d
    }

    static func prepare() {
        for k in allCases where players[k] == nil {
            if let p = try? AVAudioPlayer(data: k.wav()) { p.volume = k == .start ? 0.30 : 0.20; p.prepareToPlay(); players[k] = p }
        }
    }
    func play() { Self.prepare(); guard let p = Self.players[self] else { return }; p.currentTime = 0; p.play() }
}
