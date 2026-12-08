import AppKit
import Carbon.HIToolbox

// 枠なしの窓は既定ではキーウィンドウになれない。1文字キーを受けるために許す
final class CanvasPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class CanvasView: NSView {
    private let store: SettingsStore
    private let model: ToolbarModel
    private let onSettings: () -> Void
    private let onClose: () -> Void
    private var strokes: [Stroke] = []
    private var current: Stroke?
    private var isFadeTickScheduled = false

    init(store: SettingsStore, model: ToolbarModel, onSettings: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.onSettings = onSettings
        self.store = store
        self.model = model
        self.onClose = onClose
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    func clearAll() {
        strokes = []
        current = nil
        needsDisplay = true
    }

    // ⌘, で設定を開く。⌘ 付きのキーは keyDown より先にここへ来る
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers == .command, Int(event.keyCode) == kVK_ANSI_Comma else { return super.performKeyEquivalent(with: event) }
        onSettings()
        return true
    }

    // 文字ではなく keyCode で見る。日本語入力がオンでも同じキーで効く
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return }
        if Int(event.keyCode) == kVK_Escape {
            onClose()
        } else if let tool = Tool.allCases.first(where: { $0.keyCode == Int(event.keyCode) }) {
            model.tool = tool
            model.showsOptions = true
        }
    }

    // アクセシビリティの許可がないときだけ、窓が直接マウスを受けてここを通る。
    // 許可があるときは窓を素通しにし、AppDelegate のイベントタップが begin / drag / end を呼ぶ
    override func mouseDown(with event: NSEvent) { begin(at: convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { drag(to: convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) { end() }

    func begin(at point: CGPoint) {
        model.showsOptions = false // 描いている間は、色と太さの帯で画面を隠さない
        let config = store.config
        let isHighlighter = model.tool == .highlighter
        let color = isHighlighter
            ? (NSColor(hex: config.highlighterColor) ?? .systemYellow).withAlphaComponent(0.4)
            : NSColor(hex: config.strokeColor) ?? .systemRed
        // 蛍光ペンは文字の高さを覆えるよう、線の 4.5 倍の太さにする
        let width = config.clampedStrokeWidth * (isHighlighter ? 4.5 : 1)
        current = Stroke(tool: model.tool, points: [point], color: color, width: width)
        needsDisplay = true
    }

    func drag(to point: CGPoint) {
        guard let stroke = current, let start = stroke.points.first else { return }
        // 図形は始点と終点だけ、線は通った点をすべて持つ
        let isShape = [.arrow, .rectangle, .ellipse].contains(stroke.tool)
        current = Stroke(tool: stroke.tool, points: isShape ? [start, point] : stroke.points + [point],
                         color: stroke.color, width: stroke.width)
        needsDisplay = true
    }

    func end() {
        guard let stroke = current else { return }
        strokes = strokes + [Stroke(tool: stroke.tool, points: stroke.points, color: stroke.color, width: stroke.width, finishedAt: Date())]
        current = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // 完全に透明だとクリックが下のアプリへ抜けることがあるので、見えない程度に塗る
        NSColor(white: 0, alpha: 0.01).setFill()
        bounds.fill()
        let now = Date()
        (strokes + (current.map { [$0] } ?? [])).forEach { draw($0, now: now) }
        scheduleFadeTickIfNeeded()
    }

    private func opacity(of stroke: Stroke, now: Date) -> Double {
        guard stroke.tool == .fading, let finishedAt = stroke.finishedAt else { return 1 }
        return fadeOpacity(age: now.timeIntervalSince(finishedAt))
    }

    private func draw(_ stroke: Stroke, now: Date) {
        guard let first = stroke.points.first, let last = stroke.points.last else { return }
        stroke.color.withAlphaComponent(stroke.color.alphaComponent * opacity(of: stroke, now: now)).set()
        let path = NSBezierPath()
        path.lineWidth = stroke.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch stroke.tool {
        case .pen, .highlighter, .fading:
            path.move(to: first)
            stroke.points.forEach { path.line(to: $0) } // 1点だけでも点として描かれる
        case .arrow:
            guard first != last else { return }
            path.move(to: first)
            path.line(to: last)
            let head = NSBezierPath()
            head.move(to: last)
            arrowHead(from: first, to: last, length: stroke.width * 4.5).forEach { head.line(to: $0) }
            head.close()
            head.lineJoinStyle = .round
            head.lineWidth = stroke.width
            head.fill()
            head.stroke()
        case .rectangle, .ellipse:
            let rect = NSRect(x: min(first.x, last.x), y: min(first.y, last.y),
                              width: abs(last.x - first.x), height: abs(last.y - first.y))
            if stroke.tool == .rectangle { path.appendRect(rect) } else { path.appendOval(in: rect) }
        }
        path.stroke()
    }

    // 消えかけの線がある間だけ、約 30fps で描き直す。消えきった線は捨てる
    private func scheduleFadeTickIfNeeded() {
        guard !isFadeTickScheduled, strokes.contains(where: { $0.tool == .fading }) else { return }
        isFadeTickScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(33))
            isFadeTickScheduled = false
            let now = Date()
            strokes = strokes.filter { opacity(of: $0, now: now) > 0 }
            needsDisplay = true
        }
    }
}
