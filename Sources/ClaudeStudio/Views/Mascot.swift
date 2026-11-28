import SwiftUI

struct Mascot: View {
    var size: CGFloat = 64

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var hovering = false
    @State private var settled = false
    @State private var blinking = false

    private static let torso: [(x: Int, y: Int)] = (0..<9).flatMap { x in (0..<6).map { (x, $0) } }
        .filter { !(($0.0 == 1 || $0.0 == 7) && $0.1 == 2) }
    private static let arms: [(x: Int, y: Int)] = [(-1, 2), (-1, 3), (9, 2), (9, 3)]
    private static let eyes: [(x: Int, y: Int)] = [(1, 2), (7, 2)]
    private static let legs: [Int] = [0, 2, 6, 8]

    private var still: Bool { reduceMotion || (settled && !hovering) }

    var body: some View {
        TimelineView(.animation(paused: still)) { context in
            let t = reduceMotion ? 10 : context.date.timeIntervalSince(start)
            Canvas { gc, canvas in
                draw(in: &gc, size: canvas, time: t)
            }
        }
        .frame(width: size, height: size)
        .onHover { hovering = $0 }
        .onTapGesture { replay() }
        .task(id: start) {
            settled = false
            try? await Task.sleep(for: .seconds(1.2))
            settled = true
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !reduceMotion else { continue }
                blinking = true
                try? await Task.sleep(for: .seconds(0.14))
                blinking = false
            }
        }
        .accessibilityLabel("Claude Studio")
    }

    private func replay() {
        guard !reduceMotion else { return }
        start = Date()
    }

    private func draw(in gc: inout GraphicsContext, size canvas: CGSize, time t: Double) {
        let s = canvas.width
        let plate = Path(roundedRect: CGRect(origin: .zero, size: canvas),
                         cornerRadius: s * 0.225, style: .continuous)
        gc.fill(plate, with: .color(Theme.accent))

        let u = s / 13
        let gap = u * 0.15
        let left = (s - 11 * u) / 2 + u
        let top = (s - 8 * u) / 2
        let bounce = hovering ? abs(sin(t * 7)) * u * 0.25 : 0

        func cell(_ x: Int, _ y: Int, lift: CGFloat, scale: CGFloat = 1) {
            let side = (u - gap) * scale
            let cx = left + CGFloat(x) * u + u / 2
            let cy = top + CGFloat(y) * u + u / 2 - lift
            gc.fill(Path(CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)),
                    with: .color(Theme.mascot))
        }

        func appear(after delay: Double) -> CGFloat {
            let p = min(1, max(0, (t - delay) / 0.25))
            return 1 - pow(1 - p, 3)
        }

        for c in Self.torso {
            let scale = appear(after: Double(c.x + c.y) * 0.03)
            if scale > 0 { cell(c.x, c.y, lift: bounce, scale: scale) }
        }

        for (i, c) in Self.arms.enumerated() {
            let scale = appear(after: 0.4)
            let wave = hovering ? abs(sin(t * 10 + Double(i / 2) * .pi / 2)) * u * 0.4 : 0
            if scale > 0 { cell(c.x, c.y, lift: bounce + wave, scale: scale) }
        }

        if blinking {
            for e in Self.eyes { cell(e.x, e.y, lift: bounce) }
        }

        for (i, x) in Self.legs.enumerated() {
            let scale = appear(after: 0.5 + Double(i) * 0.04)
            guard scale > 0 else { continue }
            let step = hovering ? max(0, sin(t * 7 + (i % 2 == 0 ? 0 : .pi))) * u * 0.3 : 0
            cell(x, 6, lift: step, scale: scale)
            cell(x, 7, lift: step, scale: scale)
        }
    }
}
