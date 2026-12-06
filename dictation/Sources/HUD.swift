// Капсула диктовки: слова собираются в капсуле вверху, затем по одному вылетают по дуге и ложатся у курсора.
// Слева — живой знак DStudio: контур дорисовывается, полоски двигаются в такт голосу (из Помощника DStudio, DictationHUD.swift).
//
// Всё движение считает DictScene.update(t) из времени — без анимаций Core Animation: так кадры можно снять без экрана
// (DictScene.snapshot — для снимков и проверки) и увидеть глазами. Окно прозрачное, клики пропускает, фокус не забирает.
import AppKit
import QuartzCore

private func lerp(_ a: CGFloat, _ b: CGFloat, _ k: CGFloat) -> CGFloat { a + (b - a) * k }
private func clamp01(_ x: CGFloat) -> CGFloat { min(1, max(0, x)) }
private func easeInOut(_ x: CGFloat) -> CGFloat { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
private func easeOut(_ x: CGFloat) -> CGFloat { 1 - pow(1 - x, 3) }
private func backOut(_ x: CGFloat) -> CGFloat { let c: CGFloat = 1.9; return 1 + (c + 1) * pow(x - 1, 3) + c * pow(x - 1, 2) }

let DICT_LIME = NSColor(srgbRed: 0.902, green: 1, blue: 0.231, alpha: 1)
let DICT_BLACK = NSColor(srgbRed: 0.043, green: 0.043, blue: 0.043, alpha: 1)

/// Знак DStudio: «D» с тремя полосками (поле 64×64, линия 4). Полоски — отдельно: их длина показывает голос.
private enum HudMark {
    static let outline: CGPath = {
        let p = CGMutablePath(), k: CGFloat = 13.255
        p.move(to: CGPoint(x: 12, y: 8)); p.addLine(to: CGPoint(x: 32, y: 8))
        p.addCurve(to: CGPoint(x: 56, y: 32), control1: CGPoint(x: 32 + k, y: 8), control2: CGPoint(x: 56, y: 32 - k))
        p.addCurve(to: CGPoint(x: 32, y: 56), control1: CGPoint(x: 56, y: 32 + k), control2: CGPoint(x: 32 + k, y: 56))
        p.addLine(to: CGPoint(x: 12, y: 56)); p.closeSubpath()
        return p
    }()
    /// высота полоски, обычный и самый длинный конец
    static let bars: [(y: CGFloat, end: CGFloat, max: CGFloat)] = [(42, 32, 43), (32, 38, 48), (22, 32, 43)]
    static func scaled(_ p: CGPath, _ side: CGFloat) -> CGPath { var t = CGAffineTransform(scaleX: side / 64, y: side / 64); return p.copy(using: &t) ?? p }
}

/// Одно слово на экране
private final class FlyWord {
    var text: String
    let layer = CALayer()
    let pill = CALayer(), face = CALayer(), glow = CALayer()
    var size: CGSize = .zero
    var pos = CGPoint.zero, target = CGPoint.zero
    var born: CFTimeInterval
    var placed = false
    var line = 0
    // полёт
    var launch: CFTimeInterval = -1
    var from = CGPoint.zero, to = CGPoint.zero, ctrl = CGPoint.zero
    var landed = false
    var lastSpark: CFTimeInterval = 0
    var changed: CFTimeInterval
    init(_ t: String, _ now: CFTimeInterval) { text = t; born = now; changed = now }
}

private final class Spark {
    let layer = CALayer()
    var born: CFTimeInterval = 0, life: CFTimeInterval = 0.5
    var pos = CGPoint.zero, vel = CGPoint.zero, size: CGFloat = 4
}

private final class Ripple {
    let layer = CAShapeLayer()
    var born: CFTimeInterval = 0
    var pos = CGPoint.zero
}

/// Сцена целиком. Размер — как у экрана, начало координат внизу слева.
final class DictScene {
    enum Phase { case hidden, listening, working, flying, message, cancelling, closing }
    let root = CALayer()
    let scale: CGFloat
    private(set) var size: CGSize
    private(set) var phase: Phase = .hidden
    private let capsule = CALayer(), fill = CAGradientLayer(), rim = CAGradientLayer(), rimMask = CAShapeLayer(), halo = CALayer()
    private let clip = CALayer(), fx = CALayer()
    private let mark = CALayer(), markGlow = CALayer(), outline = CAShapeLayer()
    private var bars: [CAShapeLayer] = []
    private var barLen: [CGFloat] = [0, 0, 0]
    private var kick: CGFloat = 0
    private var stamps: [Ripple] = []
    private let side: CGFloat = 54
    private let hint = CALayer()
    private var hintText = ""
    private var words: [FlyWord] = []
    private var sparks: [Spark] = []
    private var ripples: [Ripple] = []
    private var level: CGFloat = 0, levelTarget: CGFloat = 0
    private var rect = CGRect.zero, rectTarget = CGRect.zero
    private var phaseAt: CFTimeInterval = 0, last: CFTimeInterval = 0
    private var seed: UInt64 = 7
    private let font: NSFont
    private let reduce: Bool
    private let lineH: CGFloat = 30, padX: CGFloat = 20, padY: CGFloat = 17, barsW: CGFloat = 70, maxText: CGFloat = 560, topGap: CGFloat = 46
    /// где сейчас курсор (координаты сцены)
    var caret: () -> CGPoint = { .zero }
    /// слово долетело: номер
    var onLand: (Int) -> Void = { _ in }
    /// всё закончилось, окно можно убрать
    var onDone: () -> Void = {}

    init(size: CGSize, scale: CGFloat, reduceMotion: Bool = false) {
        self.size = size; self.scale = scale; reduce = reduceMotion
        let base = NSFont.systemFont(ofSize: 20, weight: .semibold)
        font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 20) } ?? base
        root.frame = CGRect(origin: .zero, size: size)
        halo.contentsScale = scale
        capsule.masksToBounds = false
        fill.colors = [NSColor(white: 0.095, alpha: 1).cgColor, DICT_BLACK.cgColor]
        fill.startPoint = CGPoint(x: 0.5, y: 1); fill.endPoint = CGPoint(x: 0.5, y: 0.35)
        capsule.shadowColor = NSColor.black.cgColor; capsule.shadowOpacity = 0.45; capsule.shadowRadius = 22; capsule.shadowOffset = CGSize(width: 0, height: -10)
        fill.masksToBounds = true
        rimMask.fillColor = nil; rimMask.strokeColor = NSColor.black.cgColor; rimMask.lineWidth = 1.6
        rim.mask = rimMask
        clip.masksToBounds = true
        root.addSublayer(halo)
        root.addSublayer(capsule)
        capsule.addSublayer(fill); capsule.addSublayer(rim)
        markGlow.contents = DictScene.softDot(DICT_LIME)
        fill.addSublayer(markGlow)
        capsule.addSublayer(mark)
        mark.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        for l in [outline] + (0..<3).map({ _ in CAShapeLayer() }) {
            l.fillColor = nil; l.strokeColor = DICT_LIME.cgColor; l.lineWidth = 4.4 * side / 64; l.lineCap = .round; l.lineJoin = .round
            l.frame = mark.bounds; mark.addSublayer(l)
            if l !== outline { bars.append(l) }
        }
        outline.path = HudMark.scaled(HudMark.outline, side)
        capsule.addSublayer(hint)
        root.addSublayer(clip)
        root.addSublayer(fx)
        root.isHidden = true
        halo.contents = DictScene.softDot(DICT_LIME)
    }

    func resize(_ s: CGSize) { size = s; root.frame = CGRect(origin: .zero, size: s) }

    // MARK: управление

    func begin(_ t: CFTimeInterval, hint: String? = nil) {
        let hint = hint ?? L("hud.listening")
        words.forEach { $0.layer.removeFromSuperlayer() }; words = []
        sparks.forEach { $0.layer.removeFromSuperlayer() }; sparks = []
        (ripples + stamps).forEach { $0.layer.removeFromSuperlayer() }; ripples = []; stamps = []
        root.isHidden = false
        barLen = [0, 0, 0]; kick = 0
        level = 0; levelTarget = 0
        set(.listening, t)
        setHint(hint)
        relayout()
        let c = rectTarget
        rect = badge(c, 0.5)
        last = t
    }

    func setLevel(_ v: CGFloat) { levelTarget = clamp01(v) }

    /// Живой текст: слова сравниваем по месту, изменившееся слово мягко подменяем
    func setText(_ s: String, _ t: CFTimeInterval) {
        guard phase == .listening || phase == .working else { return }
        let parts = s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for (i, p) in parts.enumerated() {
            if i < words.count {
                if words[i].text != p { words[i].text = p; words[i].changed = t; render(words[i]) }
            } else {
                let w = FlyWord(p, t + Double(i - words.count) * 0.02)
                render(w); words.append(w); clip.addSublayer(w.layer)
            }
        }
        while words.count > parts.count { words.removeLast().layer.removeFromSuperlayer() }
        if !words.isEmpty { setHint("") }
        relayout()
    }

    func working(_ text: String, _ t: CFTimeInterval) { set(.working, t); if words.isEmpty { setHint(text); relayout() } }

    /// Отпустили клавишу: слова вылетают к курсору. Возвращает, сколько их.
    @discardableResult
    func fly(_ s: String, _ t: CFTimeInterval) -> Int {
        if phase == .listening { set(.working, t) }
        setText(s, t)
        set(.flying, t)
        // слова выходят из капсулы: больше не обрезаем
        for w in words { let p = w.layer.position; w.layer.removeFromSuperlayer(); fx.addSublayer(w.layer); w.layer.position = p }
        let n = words.count
        let step = reduce ? 0.012 : min(0.075, 1.5 / Double(max(1, n)))
        for (i, w) in words.enumerated() { w.launch = t + 0.08 + Double(i) * step }
        return n
    }

    func message(_ s: String, _ t: CFTimeInterval) {
        words.forEach { $0.layer.removeFromSuperlayer() }; words = []
        root.isHidden = false
        if phase == .hidden { rect = .zero }
        set(.message, t); setHint(s); relayout()
        if rect == .zero { rect = rectTarget.insetBy(dx: rectTarget.width * 0.3, dy: 10) }
        if last == 0 { last = t }
    }

    func cancel(_ t: CFTimeInterval) { if phase != .hidden { set(.cancelling, t) } }
    private func set(_ p: Phase, _ t: CFTimeInterval) { phase = p; phaseAt = t }

    /// круглый значок с логотипом на месте капсулы
    private func badge(_ c: CGRect, _ k: CGFloat = 1) -> CGRect {
        let d = (side + padY * 2 - 4) * k
        return CGRect(x: size.width / 2 - d / 2, y: size.height - topGap - (side + padY * 2 - 4) / 2 - d / 2, width: d, height: d)
    }

    // MARK: раскладка

    private func relayout() {
        var x: CGFloat = 0, line = 0, widest: CGFloat = 0
        let space: CGFloat = 7
        var spots: [(CGFloat, Int)] = []
        for w in words {
            if x > 0, x + w.size.width > maxText { line += 1; x = 0 }
            spots.append((x + w.size.width / 2, line))
            x += w.size.width + space
            widest = max(widest, x - space)
        }
        let lines = words.isEmpty ? 1 : line + 1, shown = min(lines, 3)
        let textW = words.isEmpty ? hint.bounds.width : widest
        let wd = padX * 2 + barsW + max(textW, 60), ht = padY * 2 + max(side - 8, CGFloat(shown) * lineH)
        rectTarget = CGRect(x: (size.width - wd) / 2, y: size.height - topGap - ht, width: wd, height: ht)
        let left = rectTarget.minX + padX + barsW
        let hidden = lines - shown
        for (i, w) in words.enumerated() {
            w.line = spots[i].1 - hidden
            w.target = CGPoint(x: left + spots[i].0, y: rectTarget.midY + lineH * (CGFloat(shown) / 2 - CGFloat(w.line) - 0.5))
        }
    }

    // MARK: кадр

    func update(_ t: CFTimeInterval) {
        guard phase != .hidden else { return }
        let dt = CGFloat(min(0.05, max(0.001, t - last))); last = t
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let age = CGFloat(t - phaseAt)
        level += (levelTarget - level) * min(1, dt * 14)

        // капсула тянется за целью
        let k = 1 - exp(-dt * 16)
        rect = CGRect(x: lerp(rect.minX, rectTarget.minX, k), y: lerp(rect.minY, rectTarget.minY, k),
                      width: lerp(rect.width, rectTarget.width, k), height: lerp(rect.height, rectTarget.height, k))
        var alpha: CGFloat = 1, squash: CGFloat = 1
        let left = words.filter { !$0.landed }.count
        switch phase {
        case .flying:
            if left == 0 { stamp(caret(), t); set(.closing, t) }
            else if left <= max(1, words.count / 3) { rectTarget = badge(rectTarget) }
        case .closing:
            rectTarget = badge(rectTarget)
            let out = clamp01((age - 0.34) / 0.26)
            alpha = 1 - out; squash = 1 - 0.35 * out
        case .cancelling: alpha = 1 - clamp01(age / 0.25); squash = 1 - 0.3 * clamp01(age / 0.25)
        case .message: alpha = age > 2.0 ? 1 - clamp01((age - 2.0) / 0.35) : 1
        default: break
        }
        let r = CGRect(x: rect.midX - rect.width * squash / 2, y: rect.maxY - rect.height * squash, width: rect.width * squash, height: rect.height * squash)
        capsule.frame = r
        capsule.opacity = Float(alpha)
        let rad = min(r.height / 2, 40)
        fill.frame = capsule.bounds; fill.cornerRadius = rad
        capsule.shadowPath = CGPath(roundedRect: capsule.bounds, cornerWidth: rad, cornerHeight: rad, transform: nil)
        rim.frame = capsule.bounds
        rimMask.path = CGPath(roundedRect: capsule.bounds.insetBy(dx: 0.8, dy: 0.8), cornerWidth: max(0, rad - 0.8), cornerHeight: max(0, rad - 0.8), transform: nil)
        // блик бежит по ободку
        let sp = CGFloat((t * 0.45).truncatingRemainder(dividingBy: 1))
        let a = sp * 2 * .pi
        rim.startPoint = CGPoint(x: 0.5 + cos(a) * 0.5, y: 0.5 + sin(a) * 0.5)
        rim.endPoint = CGPoint(x: 0.5 - cos(a) * 0.5, y: 0.5 - sin(a) * 0.5)
        let hot = 0.35 + 0.65 * level
        rim.colors = [DICT_LIME.withAlphaComponent(hot).cgColor, DICT_LIME.withAlphaComponent(0.10).cgColor, DICT_LIME.withAlphaComponent(0.10 + 0.5 * level).cgColor]
        let g: CGFloat = 60 + 50 * level
        halo.frame = r.insetBy(dx: -g, dy: -g)
        halo.opacity = Float(alpha * (0.16 + 0.34 * level))
        clip.frame = root.bounds
        clip.opacity = Float(phase == .cancelling ? alpha : 1)

        // знак: контур дорисовывается, полоски тянутся за голосом, на вылет слова — толчок
        kick *= exp(-dt * 9)
        let slim = r.width < padX * 2 + barsW + 30
        let mx = slim ? capsule.bounds.midX : padX - 4 + side / 2
        let open = phase == .listening ? clamp01(age / 0.42) : 1
        let ms = (slim ? min(1, min(r.width, r.height) / (side + 14)) : 1) * (1 + 0.16 * kick + 0.05 * level)
        mark.position = CGPoint(x: mx, y: capsule.bounds.midY)
        mark.transform = CATransform3DMakeScale(ms, ms, 1)
        outline.strokeEnd = easeInOut(open)
        let gs: CGFloat = 120 + 90 * level + 60 * kick
        markGlow.frame = CGRect(x: mx - gs / 2, y: capsule.bounds.midY - gs / 2, width: gs, height: gs)
        markGlow.opacity = Float(0.16 + 0.30 * level + 0.35 * kick)
        for (i, b) in bars.enumerated() {
            let m = HudMark.bars[i]
            var want: CGFloat
            switch phase {
            case .listening:
                let wave = 0.5 + 0.5 * sin(CGFloat(t) * (8.5 + CGFloat(i) * 2.3) + CGFloat(i) * 1.9)
                want = lerp(m.end, lerp(23, m.max, wave), min(1, level * 1.6))
            case .working: want = lerp(16, m.max, 0.5 + 0.5 * sin(CGFloat(t) * 10 - CGFloat(i) * 1.1))
            default: want = m.end + (m.max - m.end) * kick
            }
            if phase == .listening, age < 0.24 + CGFloat(i) * 0.07 { want = 12 }
            if barLen[i] == 0 { barLen[i] = 12 }
            barLen[i] = lerp(barLen[i], want, 1 - exp(-dt * 20))
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 12, y: m.y)); p.addLine(to: CGPoint(x: max(12.1, barLen[i]), y: m.y))
            b.path = HudMark.scaled(p, side)
            b.opacity = barLen[i] > 13 ? 1 : 0
        }
        hint.position = CGPoint(x: padX + barsW - 12 + hint.bounds.width / 2, y: capsule.bounds.midY)
        hint.opacity = slim ? 0 : phase == .listening ? Float((0.6 + 0.2 * sin(t * 3)) * Double(clamp01((age - 0.2) / 0.2))) : 0.95

        for (i, w) in words.enumerated() { step(w, i, t, dt) }
        stepFX(t, dt)
        let since = CGFloat(t - phaseAt)   // фаза могла смениться в этом кадре
        if (phase == .closing && since > 0.62) || (phase == .cancelling && since > 0.3) || (phase == .message && since > 2.4) {
            phase = .hidden; root.isHidden = true; onDone()
        }
    }

    private func step(_ w: FlyWord, _ i: Int, _ t: CFTimeInterval, _ dt: CGFloat) {
        let spring = 1 - exp(-dt * 15)
        if !w.placed {
            w.placed = true
            w.pos = CGPoint(x: w.target.x, y: w.target.y - 16)
        }
        guard w.launch >= 0, t >= w.launch else {
            w.pos = CGPoint(x: lerp(w.pos.x, w.target.x, spring), y: lerp(w.pos.y, w.target.y, spring))
            let born = clamp01(CGFloat((t - w.born) / 0.28))
            let fresh = 1 - clamp01(CGFloat((t - max(w.born, w.changed)) / 0.55))
            let sc = t < w.born ? 0.6 : lerp(0.6, 1, backOut(born))
            var op: CGFloat = t < w.born ? 0 : born
            if w.line < 0 { op *= max(0, 1 - CGFloat(-w.line) * 1.2) }
            w.layer.position = w.pos
            w.layer.transform = CATransform3DMakeScale(sc, sc, 1)
            w.layer.opacity = Float(op)
            w.glow.opacity = Float(fresh)
            return
        }
        if w.landed { w.layer.opacity = 0; return }
        let dur: CGFloat = reduce ? 0.12 : 0.46
        let age = CGFloat(t - w.launch)
        if w.from == .zero {
            kick = min(1, kick + 0.55)
            w.from = w.pos
            w.to = caret()
            let dx = w.to.x - w.from.x, dy = w.to.y - w.from.y
            let side: CGFloat = i % 2 == 0 ? 1 : -1
            let bow = min(220, 60 + hypot(dx, dy) * 0.22)
            let len = max(1, hypot(dx, dy))
            w.ctrl = CGPoint(x: w.from.x + dx * 0.35 - dy / len * bow * side, y: w.from.y + dy * 0.2 + abs(dx) / len * bow * 0.6 + 26)
        }
        let p = clamp01(age / dur), e = easeInOut(p)
        // курсор уезжает вправо, пока садятся предыдущие слова: прицел догоняет его
        let c = caret(), aim = min(1, dt * 18)
        w.to = CGPoint(x: lerp(w.to.x, c.x, aim), y: lerp(w.to.y, c.y, aim))
        let q = 1 - e
        let pos = CGPoint(x: q * q * w.from.x + 2 * q * e * w.ctrl.x + e * e * w.to.x,
                          y: q * q * w.from.y + 2 * q * e * w.ctrl.y + e * e * w.to.y)
        let vx = pos.x - w.layer.position.x, vy = pos.y - w.layer.position.y
        w.layer.position = pos
        let pop = p < 0.18 ? 1 + 0.12 * sin(p / 0.18 * .pi) : 1
        let sc = lerp(1, 0.55, easeInOut(clamp01((p - 0.25) / 0.75))) * pop
        let tilt = p > 0.02 && p < 0.98 ? max(-0.28, min(0.28, atan2(vy, abs(vx) + 8) * 0.22 * (vx >= 0 ? 1 : -1))) : 0
        w.layer.transform = CATransform3DRotate(CATransform3DMakeScale(sc, sc, 1), tilt, 0, 0, 1)
        w.layer.opacity = Float(p < 0.88 ? 1 : 1 - (p - 0.88) / 0.12)
        w.glow.opacity = Float(sin(p * .pi))
        w.pill.opacity = Float(min(1, p / 0.16))
        if !reduce, p > 0.06, t - w.lastSpark > 0.011 {
            w.lastSpark = t
            spark(CGPoint(x: pos.x + (rnd() - 0.5) * w.size.width * sc * 0.7, y: pos.y + (rnd() - 0.5) * 8), CGPoint(x: -vx * 4 + (rnd() - 0.5) * 34, y: -vy * 4 + (rnd() - 0.5) * 34), t, rnd() > 0.45)
            spark(pos, CGPoint(x: -vx * 2, y: -vy * 2), t, rnd() > 0.45)
        }
        if p >= 1 {
            w.landed = true
            w.layer.opacity = 0
            if !reduce { ripple(w.to, t); for _ in 0..<5 { spark(w.to, CGPoint(x: (rnd() - 0.5) * 190, y: (rnd() - 0.2) * 120), t, rnd() > 0.3) } }
            onLand(i)
        }
    }

    // MARK: искры и круги

    private func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((seed >> 33) & 0xFFFFFF) / CGFloat(0xFFFFFF) }

    private func spark(_ p: CGPoint, _ v: CGPoint, _ t: CFTimeInterval, _ lime: Bool) {
        guard sparks.count < 320 else { return }
        let s = Spark()
        s.pos = p; s.vel = v; s.born = t; s.life = 0.3 + Double(rnd()) * 0.38; s.size = 9 + rnd() * 12
        s.layer.contents = lime ? DictScene.dotLime : DictScene.dotWhite
        s.layer.bounds = CGRect(x: 0, y: 0, width: s.size, height: s.size)
        fx.insertSublayer(s.layer, at: 0)
        sparks.append(s)
    }

    private func ripple(_ p: CGPoint, _ t: CFTimeInterval) {
        let r = Ripple()
        r.born = t; r.pos = p
        r.layer.fillColor = nil; r.layer.strokeColor = DICT_LIME.cgColor
        fx.insertSublayer(r.layer, at: 0)
        ripples.append(r)
    }

    /// подпись в конце: у курсора на миг вспыхивает знак
    private func stamp(_ p: CGPoint, _ t: CFTimeInterval) {
        guard !reduce else { return }
        let s = Ripple()
        s.born = t; s.pos = p
        s.layer.bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        let path = CGMutablePath(); path.addPath(HudMark.outline)
        for m in HudMark.bars { path.move(to: CGPoint(x: 12, y: m.y)); path.addLine(to: CGPoint(x: m.end, y: m.y)) }
        s.layer.path = path
        s.layer.fillColor = nil; s.layer.strokeColor = DICT_LIME.cgColor; s.layer.lineWidth = 4; s.layer.lineCap = .round; s.layer.lineJoin = .round
        let bg = CAShapeLayer()
        bg.path = CGPath(ellipseIn: CGRect(x: -14, y: -14, width: 92, height: 92), transform: nil); bg.fillColor = DICT_BLACK.cgColor
        let holder = CAShapeLayer(); holder.bounds = s.layer.bounds
        holder.addSublayer(bg); s.layer.position = CGPoint(x: 32, y: 32); holder.addSublayer(s.layer)
        let h = Ripple(); h.born = t; h.pos = p
        // слой-держатель двигаем как одно целое
        let outer = h.layer; outer.bounds = holder.bounds; holder.position = CGPoint(x: 32, y: 32); outer.addSublayer(holder)
        fx.addSublayer(outer)
        stamps.append(h)
    }

    private func stepFX(_ t: CFTimeInterval, _ dt: CGFloat) {
        for s in sparks {
            let k = clamp01(CGFloat((t - s.born) / s.life))
            s.vel = CGPoint(x: s.vel.x * (1 - dt * 3), y: s.vel.y * (1 - dt * 3) - 60 * dt)
            s.pos = CGPoint(x: s.pos.x + s.vel.x * dt, y: s.pos.y + s.vel.y * dt)
            s.layer.position = s.pos
            s.layer.opacity = Float((1 - k) * 0.9)
            s.layer.transform = CATransform3DMakeScale(1 - k * 0.7, 1 - k * 0.7, 1)
            if k >= 1 { s.layer.removeFromSuperlayer() }
        }
        sparks.removeAll { t - $0.born >= $0.life }
        for r in ripples {
            let k = clamp01(CGFloat((t - r.born) / 0.4)), rad = 4 + easeOut(k) * 20
            r.layer.path = CGPath(ellipseIn: CGRect(x: r.pos.x - rad, y: r.pos.y - rad, width: rad * 2, height: rad * 2), transform: nil)
            r.layer.lineWidth = 2.4 * (1 - k)
            r.layer.opacity = Float(1 - k)
            if k >= 1 { r.layer.removeFromSuperlayer() }
        }
        ripples.removeAll { t - $0.born >= 0.4 }
        for s in stamps {
            let k = clamp01(CGFloat((t - s.born) / 0.58))
            let sc = 0.34 * (k < 0.35 ? backOut(k / 0.35) : 1 + 0.25 * easeOut((k - 0.35) / 0.65))
            s.layer.position = CGPoint(x: s.pos.x + 22, y: s.pos.y + 20 + 14 * easeOut(k))
            s.layer.transform = CATransform3DMakeScale(max(0.01, sc), max(0.01, sc), 1)
            s.layer.opacity = Float(k < 0.55 ? 1 : 1 - (k - 0.55) / 0.45)
            if k >= 1 { s.layer.removeFromSuperlayer() }
        }
        stamps.removeAll { t - $0.born >= 0.58 }
    }

    // MARK: картинки слов

    private func image(_ s: String, color: NSColor, glow: NSColor?) -> (CGImage?, CGSize) {
        var at: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let g = glow { let sh = NSShadow(); sh.shadowColor = g; sh.shadowBlurRadius = 9; sh.shadowOffset = .zero; at[.shadow] = sh }
        let str = NSAttributedString(string: s, attributes: at)
        let m = str.size(), pad: CGFloat = 14
        let sz = CGSize(width: ceil(m.width) + pad * 2, height: ceil(m.height) + pad * 2)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(sz.width * scale), pixelsHigh: Int(sz.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return (nil, sz) }
        rep.size = sz
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        str.draw(at: CGPoint(x: pad, y: pad))
        NSGraphicsContext.restoreGraphicsState()
        return (rep.cgImage, sz)
    }

    private func render(_ w: FlyWord) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let (img, sz) = image(w.text, color: .white, glow: NSColor(white: 0, alpha: 0.85))
        let (hot, _) = image(w.text, color: DICT_LIME, glow: DICT_LIME.withAlphaComponent(0.9))
        w.layer.bounds = CGRect(origin: .zero, size: sz)
        if w.face.superlayer == nil {
            w.pill.backgroundColor = NSColor(white: 0.07, alpha: 0.94).cgColor
            w.pill.borderColor = DICT_LIME.withAlphaComponent(0.55).cgColor
            w.pill.borderWidth = 1
            w.pill.opacity = 0
            w.layer.addSublayer(w.pill); w.layer.addSublayer(w.face); w.layer.addSublayer(w.glow)
        }
        w.pill.frame = w.layer.bounds.insetBy(dx: 5, dy: 10)
        w.pill.cornerRadius = w.pill.bounds.height / 2
        w.face.frame = w.layer.bounds
        w.face.contents = img
        w.face.contentsScale = scale
        w.glow.frame = w.layer.bounds
        w.glow.contents = hot
        w.glow.contentsScale = scale
        w.size = CGSize(width: sz.width - 28, height: sz.height - 28)
        CATransaction.commit()
    }

    private func setHint(_ s: String) {
        guard s != hintText else { return }
        hintText = s
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if s.isEmpty { hint.contents = nil; hint.bounds = .zero } else {
            let (img, sz) = image(s, color: NSColor(white: 1, alpha: 0.9), glow: nil)
            hint.contents = img; hint.contentsScale = scale; hint.bounds = CGRect(origin: .zero, size: sz)
        }
        CATransaction.commit()
    }

    private static let dotLime = softDot(DICT_LIME), dotWhite = softDot(NSColor(srgbRed: 0.97, green: 1, blue: 0.82, alpha: 1))
    private static func softDot(_ c: NSColor) -> CGImage? {
        let n = 128
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gr = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [c.cgColor, c.withAlphaComponent(0.35).cgColor, c.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 0.35, 1]) else { return nil }
        let m = CGPoint(x: n / 2, y: n / 2)
        ctx.drawRadialGradient(gr, startCenter: m, startRadius: 0, endCenter: m, endRadius: CGFloat(n) / 2, options: [])
        return ctx.makeImage()
    }
}

/// Прозрачное окно на весь экран: клики проходят насквозь, фокус не забирает
final class DictOverlay: NSObject {
    private var panel: NSPanel?
    private var link: CADisplayLink?
    private(set) var scene: DictScene?
    private(set) var screen: NSScreen = NSScreen.main ?? NSScreen.screens[0]
    var now: CFTimeInterval { CACurrentMediaTime() }

    func prepare(on s: NSScreen) -> DictScene {
        screen = s
        if panel == nil {
            let p = NSPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.ignoresMouseEvents = true; p.level = .screenSaver; p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.isReleasedWhenClosed = false
            p.sharingType = .readOnly
            let v = NSView(frame: CGRect(origin: .zero, size: s.frame.size))
            v.wantsLayer = true
            p.contentView = v
            panel = p
        }
        panel?.setFrame(s.frame, display: false)
        scene?.root.removeFromSuperlayer()
        let sc = DictScene(size: s.frame.size, scale: s.backingScaleFactor, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        panel?.contentView?.layer?.addSublayer(sc.root)
        sc.onDone = { [weak self] in self?.hide() }
        scene = sc
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        panel?.orderFrontRegardless()
        if link == nil, let v = panel?.contentView {
            let l = v.displayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        }
        return sc
    }

    /// точка экрана (начало внизу слева, общие координаты) → точка сцены
    func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - screen.frame.minX, y: p.y - screen.frame.minY) }

    @objc private func tick() { scene?.update(now) }

    func hide() {
        link?.invalidate(); link = nil
        panel?.orderOut(nil)
    }
}

// MARK: кадр без экрана (снимки, самопроверка)

extension DictScene {
    /// Нарисовать капсулу в картинку: состояние «слушаю» с текстом, «распознаю» или подпись.
    /// Фон — как рабочий стол в светлой или тёмной теме. Окна не показываются.
    static func snapshot(kind: String, text: String, dark: Bool, size: CGSize = CGSize(width: 880, height: 190), scale: CGFloat = 2) -> NSImage {
        let sc = DictScene(size: size, scale: scale, reduceMotion: false)
        var t: CFTimeInterval = 1000
        sc.begin(t, hint: kind == "working" ? L("hud.working") : nil)
        let words = text.split(separator: " ").map(String.init)
        for i in 0..<70 {
            t += 1.0 / 60
            if kind == "listening" {
                sc.setLevel(0.45 + 0.35 * CGFloat(sin(Double(i) * 0.5)))
                if i % 4 == 0 { sc.setText(words.prefix(min(words.count, i / 4 + 1)).joined(separator: " "), t) }
            }
            if kind == "working", i == 2 { sc.setLevel(0); sc.working(L("hud.working"), t) }
            if kind == "message", i == 2 { sc.message(text, t) }
            sc.update(t)
        }
        let px = (Int(size.width * scale), Int(size.height * scale))
        guard let ctx = CGContext(data: nil, width: px.0, height: px.1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return NSImage() }
        ctx.scaleBy(x: scale, y: scale)
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: (dark ? [NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1), NSColor(srgbRed: 0.05, green: 0.05, blue: 0.07, alpha: 1)]
                                         : [NSColor(srgbRed: 0.86, green: 0.89, blue: 0.93, alpha: 1), NSColor(srgbRed: 0.95, green: 0.96, blue: 0.94, alpha: 1)]).map(\.cgColor) as CFArray,
                           locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: 0, y: 0), options: [])
        sc.root.render(in: ctx)
        guard let img = ctx.makeImage() else { return NSImage() }
        return NSImage(cgImage: img, size: size)
    }
}
