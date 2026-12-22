import SwiftUI

// MARK: - Décors de fêtes sur l'accueil (selon le mois, s'arrêtent seuls)

enum Fete {
    case aucune, noel, saintValentin, paques, halloween

    /// Décembre = Noël, février = Saint-Valentin, octobre = Halloween, mois de Pâques (mars ou avril) = Pâques
    static var current: Fete {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let month = cal.component(.month, from: now)
        switch month {
        case 12: return .noel
        case 2: return .saintValentin
        case 10: return .halloween
        default: return month == paquesMois(cal.component(.year, from: now)) ? .paques : .aucune
        }
    }

    /// Mois de Pâques (3 = mars, 4 = avril), algorithme de Meeus
    static func paquesMois(_ year: Int) -> Int {
        let a = year % 19, b = year / 100, c = year % 100
        let d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        return (h + l - 7 * m + 114) / 31
    }
}

/// Petit générateur pseudo-aléatoire stable : chaque tuile garde le même décor
private struct Graine {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(truncatingIfNeeded: seed &* 2654435761) | 1 }
    mutating func next() -> CGFloat {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return CGFloat(state % 10_000) / 10_000
    }
}

private func heart(_ c: CGPoint, _ s: CGFloat) -> Path {
    var p = Path()
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: c.x + x * s, y: c.y + y * s) }
    p.move(to: pt(0, 6))
    p.addCurve(to: pt(-4, -13), control1: pt(-10, -2), control2: pt(-10, -12))
    p.addCurve(to: pt(0, -9), control1: pt(-1, -13.5), control2: pt(0, -11))
    p.addCurve(to: pt(4, -13), control1: pt(0, -11), control2: pt(1, -13.5))
    p.addCurve(to: pt(0, 6), control1: pt(10, -12), control2: pt(10, -2))
    p.closeSubpath()
    return p
}

private func bat(_ c: CGPoint, _ s: CGFloat, _ flap: CGFloat) -> Path {
    let wy = -7 + flap * 8
    let pts: [(CGFloat, CGFloat)] = [(0, -3), (3, -1), (8, -5), (14, -4), (18, wy), (17, 2), (14, 4), (11, 2), (8, 5),
                                     (5, 2.5), (0, 6), (-5, 2.5), (-8, 5), (-11, 2), (-14, 4), (-17, 2), (-18, wy),
                                     (-14, -4), (-8, -5), (-3, -1)]
    var p = Path()
    for (i, (x, y)) in pts.enumerated() {
        let q = CGPoint(x: c.x + x * s, y: c.y + y * s)
        if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
    }
    p.closeSubpath()
    return p
}

/// Décor posé sur une tuile (neige, cœurs, œufs, toile d'araignée)
struct FeteDeco: View {
    let seed: Int
    var small = false

    var body: some View {
        switch Fete.current {
        case .aucune: EmptyView()
        default:
            Canvas { ctx, size in
                switch Fete.current {
                case .noel: neige(&ctx, size)
                case .saintValentin: valentin(&ctx, size)
                case .paques: paques(&ctx, size)
                case .halloween: halloween(&ctx, size)
                case .aucune: break
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func neige(_ ctx: inout GraphicsContext, _ size: CGSize) {
        var r = Graine(seed)
        let w = size.width, h = size.height
        let base: CGFloat = small ? 0.22 : 0.30
        let edge = h * base
        // petits flocons discrets
        for _ in 0..<4 {
            let c = CGPoint(x: w * (0.08 + r.next() * 0.84), y: h * (0.55 + r.next() * 0.40))
            let rad = h * (0.03 + r.next() * 0.02)
            var f = Path()
            for i in 0..<6 {
                let a = CGFloat(i) * .pi / 3
                f.move(to: c)
                f.addLine(to: CGPoint(x: c.x + cos(a) * rad, y: c.y + sin(a) * rad))
            }
            ctx.stroke(f, with: .color(.white.opacity(0.25)), lineWidth: max(1, rad * 0.18))
        }
        var snow = Path(CGRect(x: 0, y: 0, width: w, height: edge))
        var x: CGFloat = 0
        while x < w {
            let rad = w * (0.04 + r.next() * 0.04)
            snow.addEllipse(in: CGRect(x: x - rad, y: edge - rad, width: rad * 2, height: rad * 2))
            x += rad * 1.3
        }
        x = w * r.next() * 0.06
        while x < w {
            let dw = w * (0.07 + r.next() * 0.07)
            let depth = h * (base + 0.05 + r.next() * 0.28)
            let x1 = x, x2 = x + dw, xc = (x1 + x2) / 2
            let mid = edge + (depth - edge) * 0.45
            snow.move(to: CGPoint(x: x1, y: edge - 2))
            snow.addCurve(to: CGPoint(x: xc, y: depth), control1: CGPoint(x: x1, y: mid), control2: CGPoint(x: xc - dw * 0.28, y: depth))
            snow.addCurve(to: CGPoint(x: x2, y: edge - 2), control1: CGPoint(x: xc + dw * 0.28, y: depth), control2: CGPoint(x: x2, y: mid))
            snow.closeSubpath()
            x = x2 + w * r.next() * 0.07
        }
        ctx.fill(snow, with: .color(.white))
    }

    private func valentin(_ ctx: inout GraphicsContext, _ size: CGSize) {
        var r = Graine(seed)
        let w = size.width, h = size.height, k = w / 230
        var wire = Path()
        wire.move(to: CGPoint(x: 0, y: h * 0.05))
        wire.addQuadCurve(to: CGPoint(x: w, y: h * 0.05), control: CGPoint(x: w / 2, y: h * 0.16))
        ctx.stroke(wire, with: .color(Color(red: 1, green: 0.82, blue: 0.86)), lineWidth: 1.5 * k)
        let colors: [Color] = [Color(red: 1, green: 0.30, blue: 0.43), Color(red: 1, green: 0.56, blue: 0.67), .white,
                               Color(red: 1, green: 0.16, blue: 0.33)]
        let n = small ? 5 : 7
        for i in 0..<n {
            let c = CGPoint(x: (CGFloat(i) + 0.5) / CGFloat(n) * w, y: h * 0.09 + sin(CGFloat(i) * 1.3) * h * 0.02)
            ctx.fill(heart(c, k * (0.9 + r.next() * 0.4)), with: .color(colors[Int(r.next() * 4) % 4]))
        }
        for _ in 0..<3 {
            ctx.fill(heart(CGPoint(x: w * (0.1 + r.next() * 0.8), y: h * (0.6 + r.next() * 0.35)), k * 0.6),
                     with: .color(Color(red: 1, green: 0.70, blue: 0.78).opacity(0.35)))
        }
    }

    private func paques(_ ctx: inout GraphicsContext, _ size: CGSize) {
        var r = Graine(seed)
        let w = size.width, h = size.height, k = w / 230
        let gh = h * (small ? 0.09 : 0.16)
        ctx.fill(Path(CGRect(x: 0, y: h - gh * 0.7, width: w, height: gh)), with: .color(Color(red: 0.30, green: 0.69, blue: 0.31)))
        let greens: [Color] = [Color(red: 0.36, green: 0.72, blue: 0.36), Color(red: 0.49, green: 0.85, blue: 0.34),
                               Color(red: 0.30, green: 0.69, blue: 0.31)]
        for i in 0...40 {
            let x = CGFloat(i) * w / 40
            var blade = Path()
            blade.move(to: CGPoint(x: x, y: h))
            blade.addQuadCurve(to: CGPoint(x: x + (r.next() - 0.5) * 12, y: h - gh * (0.9 + r.next() * 0.7)),
                               control: CGPoint(x: x + (r.next() - 0.5) * 8, y: h - gh * (0.6 + r.next() * 0.8)))
            ctx.stroke(blade, with: .color(greens[i % 3]), style: StrokeStyle(lineWidth: 3 * k, lineCap: .round))
        }
        let eggs: [(Color, Color)] = [
            (Color(red: 1, green: 0.82, blue: 0.40), Color(red: 0.94, green: 0.28, blue: 0.44)),
            (Color(red: 0.63, green: 0.91, blue: 0.90), Color(red: 0.37, green: 0.38, blue: 0.81)),
            (Color(red: 1, green: 0.68, blue: 0.68), Color(red: 1, green: 0.84, blue: 0.65)),
            (Color(red: 0.79, green: 1, blue: 0.75), Color(red: 0.23, green: 0.53, blue: 1))
        ]
        let n = small ? 2 : 3
        let es = k * (small ? 0.8 : 1.4)
        for i in 0..<n {
            let (c1, c2) = eggs[(abs(seed) + i) % 4]
            let cx = (CGFloat(i) + 0.7) / (CGFloat(n) + 0.4) * w, cy = h - gh * 0.75
            var e = ctx
            e.translateBy(x: cx, y: cy)
            e.rotate(by: .degrees(Double((r.next() - 0.5) * 40)))
            e.fill(Path(ellipseIn: CGRect(x: -9 * es, y: -12 * es, width: 18 * es, height: 24 * es)), with: .color(c1))
            e.fill(Path(CGRect(x: -9 * es, y: -1 * es, width: 18 * es, height: 4 * es)), with: .color(c2))
            e.fill(Path(ellipseIn: CGRect(x: -5.6 * es, y: -7.6 * es, width: 3.2 * es, height: 3.2 * es)), with: .color(.white.opacity(0.8)))
        }
        for i in 0..<3 {
            let fx = w * (0.08 + CGFloat(i) * 0.07), fy = h * (0.08 + CGFloat(i % 2) * 0.05)
            for p in 0..<5 {
                let a = CGFloat(p) * 2 * .pi / 5
                let c = CGPoint(x: fx + cos(a) * 5 * k, y: fy + sin(a) * 5 * k)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3.5 * k, y: c.y - 3.5 * k, width: 7 * k, height: 7 * k)), with: .color(.white))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: fx - 2.8 * k, y: fy - 2.8 * k, width: 5.6 * k, height: 5.6 * k)),
                     with: .color(Color(red: 1, green: 0.82, blue: 0.40)))
        }
    }

    private func halloween(_ ctx: inout GraphicsContext, _ size: CGSize) {
        var r = Graine(seed)
        let w = size.width, h = size.height, k = w / 230
        let left = seed % 2 != 0
        let cx: CGFloat = left ? 0 : w
        let radius = w * 0.42
        let web = Color.white.opacity(0.72)
        let angles: [CGFloat] = (0..<6).map { CGFloat($0) / 5 * .pi / 2 }.map { left ? $0 : .pi - $0 }
        var lines = Path()
        for a in angles {
            lines.move(to: CGPoint(x: cx, y: 0))
            lines.addLine(to: CGPoint(x: cx + cos(a) * radius, y: sin(a) * radius))
        }
        for ring in 1...4 {
            let rr = radius * CGFloat(ring) / 4.5
            for (i, a) in angles.enumerated() {
                let pt = CGPoint(x: cx + cos(a) * rr, y: sin(a) * rr)
                if i == 0 { lines.move(to: pt) } else {
                    let pa = angles[i - 1]
                    let mid = CGPoint(x: ((cx + cos(pa) * rr) + pt.x) / 2 * 0.97 + cx * 0.03, y: (sin(pa) * rr + pt.y) / 2 * 0.97)
                    lines.addQuadCurve(to: pt, control: mid)
                }
            }
        }
        ctx.stroke(lines, with: .color(web), lineWidth: 1)
        let sx = w * (left ? 0.78 : 0.22), sy = h * (0.25 + r.next() * 0.15)
        var thread = Path(); thread.move(to: CGPoint(x: sx, y: 0)); thread.addLine(to: CGPoint(x: sx, y: sy))
        ctx.stroke(thread, with: .color(web), lineWidth: 1)
        var legs = Path()
        for dx: CGFloat in [-1, 1] {
            for dy: CGFloat in [-1, -0.3, 0.4, 1] {
                legs.move(to: CGPoint(x: sx, y: sy)); legs.addLine(to: CGPoint(x: sx + dx * 9 * k, y: sy + dy * 6 * k))
            }
        }
        ctx.stroke(legs, with: .color(Color(white: 0.07)), lineWidth: 1.4 * k)
        ctx.fill(Path(ellipseIn: CGRect(x: sx - 5 * k, y: sy - 5 * k, width: 10 * k, height: 10 * k)), with: .color(Color(white: 0.07)))
        let ps = k * (small ? 0.8 : 1)
        let px = w * (left ? 0.15 : 0.85), py = h * 0.86
        let orange = Color(red: 0.91, green: 0.44, blue: 0.10)
        ctx.fill(Path(ellipseIn: CGRect(x: px - 16 * ps, y: py - 11 * ps, width: 18 * ps, height: 22 * ps)), with: .color(orange))
        ctx.fill(Path(ellipseIn: CGRect(x: px - 2 * ps, y: py - 11 * ps, width: 18 * ps, height: 22 * ps)), with: .color(orange))
        ctx.fill(Path(ellipseIn: CGRect(x: px - 9 * ps, y: py - 12 * ps, width: 18 * ps, height: 24 * ps)), with: .color(Color(red: 1, green: 0.55, blue: 0.10)))
        ctx.fill(Path(CGRect(x: px - 1.5 * ps, y: py - 16 * ps, width: 3 * ps, height: 6 * ps)), with: .color(Color(red: 0.29, green: 0.48, blue: 0.16)))
        var face = Path()
        face.move(to: CGPoint(x: px - 6 * ps, y: py - 3 * ps)); face.addLine(to: CGPoint(x: px - 3 * ps, y: py - 6 * ps)); face.addLine(to: CGPoint(x: px, y: py - 3 * ps)); face.closeSubpath()
        face.move(to: CGPoint(x: px, y: py - 3 * ps)); face.addLine(to: CGPoint(x: px + 3 * ps, y: py - 6 * ps)); face.addLine(to: CGPoint(x: px + 6 * ps, y: py - 3 * ps)); face.closeSubpath()
        face.move(to: CGPoint(x: px - 6 * ps, y: py + 4 * ps)); face.addLine(to: CGPoint(x: px - 3 * ps, y: py + 7 * ps)); face.addLine(to: CGPoint(x: px, y: py + 5 * ps))
        face.addLine(to: CGPoint(x: px + 3 * ps, y: py + 7 * ps)); face.addLine(to: CGPoint(x: px + 6 * ps, y: py + 4 * ps)); face.closeSubpath()
        ctx.fill(face, with: .color(Color(red: 0.23, green: 0.07, blue: 0)))
    }
}

/// Animation de fond : flocons (Noël), cœurs (Saint-Valentin), pétales (Pâques), chauves-souris et lune (Halloween)
struct FeteFall: View {
    var body: some View {
        let fete = Fete.current
        if fete == .aucune {
            EmptyView()
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                Canvas { ctx, size in
                    let t = CGFloat(timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100_000))
                    var r = Graine(7)
                    let n = fete == .halloween ? 12 : (fete == .noel ? 70 : 40)
                    if fete == .halloween {
                        let rad = size.height * 0.075
                        ctx.fill(Path(ellipseIn: CGRect(x: size.width * 0.9 - rad, y: size.height * 0.15 - rad, width: rad * 2, height: rad * 2)),
                                 with: .color(Color(red: 1, green: 0.96, blue: 0.76).opacity(0.9)))
                    }
                    for _ in 0..<n {
                        let x0 = r.next(), y0 = r.next(), phase = r.next() * 6.28
                        let speed = fete == .halloween ? 0.04 + r.next() * 0.05 : 0.025 + r.next() * 0.05
                        let sz = 1.5 + r.next() * 3.5
                        let alpha = 0.45 + r.next() * 0.5
                        let col = Int(r.next() * 4) % 4
                        switch fete {
                        case .halloween:
                            let x = (x0 + speed * t).truncatingRemainder(dividingBy: 1.1) - 0.05
                            let y = (y0 * 0.8 + sin(t * 2 + phase) * 0.02) * size.height
                            let flap = (sin(t * 12 + phase) + 1) / 2
                            ctx.fill(bat(CGPoint(x: x * size.width, y: y), 0.5 + sz * 0.15, flap), with: .color(Color(white: 0.04)))
                        default:
                            let y = ((y0 + speed * t).truncatingRemainder(dividingBy: 1.04) - 0.02) * size.height
                            let x = (x0 + sin(t * 0.8 + phase) * (0.004 + sz * 0.002)) * size.width
                            switch fete {
                            case .saintValentin:
                                let cols: [Color] = [Color(red: 1, green: 0.30, blue: 0.43), Color(red: 1, green: 0.56, blue: 0.67),
                                                     Color(red: 1, green: 0.76, blue: 0.82)]
                                ctx.fill(heart(CGPoint(x: x, y: y), 0.3 + sz * 0.12), with: .color(cols[col % 3].opacity(alpha)))
                            case .paques:
                                let cols: [Color] = [Color(red: 1, green: 0.84, blue: 0.88), Color(red: 1, green: 0.95, blue: 0.69), .white,
                                                     Color(red: 0.79, green: 1, blue: 0.75)]
                                var p = ctx
                                p.translateBy(x: x, y: y)
                                p.rotate(by: .degrees(Double(t * 40 + phase * 57)))
                                p.fill(Path(ellipseIn: CGRect(x: -sz, y: -sz * 0.6, width: sz * 2, height: sz * 1.2)), with: .color(cols[col].opacity(alpha)))
                            default:
                                ctx.fill(Path(ellipseIn: CGRect(x: x - sz / 2, y: y - sz / 2, width: sz, height: sz)), with: .color(.white.opacity(alpha)))
                            }
                        }
                    }
                }
            }
            .allowsHitTesting(false)
            .ignoresSafeArea()
        }
    }
}
