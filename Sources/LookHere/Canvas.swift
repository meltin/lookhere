import AppKit
import Carbon.HIToolbox
import Combine

// 枠なしの窓は既定ではキーウィンドウになれない。1文字キーを受けるために許す
final class CanvasPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class CanvasView: NSView, NSTextFieldDelegate {
    private let store: SettingsStore
    private let model: ToolbarModel
    private let onSettings: () -> Void
    private let onClose: () -> Void
    private let onCapture: (CaptureRequest) -> Void
    private(set) var strokes: [Stroke] = []
    private var current: Stroke?
    // 取り消しとやり直しのために、変わる前の線の一覧を積む
    private var undoStack: [[Stroke]] = []
    private var redoStack: [[Stroke]] = []
    private var isFadeTickScheduled = false

    // 選択ツールで選んでいるもの（strokes の位置）
    private(set) var selected: Int?
    // 選んだものを動かしている間の、掴んだ点と掴む前の一覧
    private var grab: (point: CGPoint, before: [Stroke])?
    // 色や太さを続けて変えている間は、取り消しの履歴を 1 つにまとめる
    private var isRestyling = false
    private var isAdoptingStyle = false
    private var styleSink: AnyCancellable?

    // 線はこの子ビューに描く。ぼかしの面をその下に挟むため
    private let ink = InkView()
    private var blurs: [NSVisualEffectView] = []
    private var textField: NSTextField?

    init(store: SettingsStore, model: ToolbarModel, onSettings: @escaping () -> Void, onClose: @escaping () -> Void,
         onCapture: @escaping (CaptureRequest) -> Void = { _ in }) {
        self.onCapture = onCapture
        self.onSettings = onSettings
        self.store = store
        self.model = model
        self.onClose = onClose
        super.init(frame: .zero)
        ink.autoresizingMask = [.width, .height]
        ink.onDraw = { [weak self] in self?.drawInk() }
        addSubview(ink)
        // 帯で色や太さを変えたら、選んでいるものにも反映する（@Published は変わる直前に新しい値を流す）
        styleSink = store.$config.sink { [weak self] in self?.restyleSelected(with: $0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    // MARK: 一覧の更新

    private func redraw() {
        // ぼかしの面を、ぼかしの四角の数と場所に合わせる
        let rects = (strokes + (current.map { [$0] } ?? [])).filter { $0.tool == .mosaic }.compactMap(rect(of:))
        blurs.dropFirst(rects.count).forEach { $0.removeFromSuperview() }
        blurs = zip(rects, blurs.map(Optional.some) + Array(repeating: nil, count: rects.count)).map { rect, existing in
            let view = existing ?? {
                let view = NSVisualEffectView()
                view.material = .fullScreenUI
                view.blendingMode = .behindWindow
                view.state = .active
                addSubview(view, positioned: .below, relativeTo: ink)
                return view
            }()
            view.frame = rect
            return view
        }
        ink.needsDisplay = true
    }

    private func commit(_ next: [Stroke]) {
        undoStack = undoStack + [strokes]
        redoStack = []
        strokes = next
        current = nil
        isRestyling = false
        redraw()
    }

    // 全消去も取り消せる
    func clearAll() {
        selected = nil
        if !strokes.isEmpty { commit([]) }
    }

    /// ツールバーを閉じるとき。描いたものも取り消しの履歴も捨てる
    func reset() {
        textField?.removeFromSuperview()
        (strokes, current, undoStack, redoStack, selected, grab, textField) = ([], nil, [], [], nil, nil, nil)
        redraw()
    }

    func undo() {
        guard let previous = undoStack.last else { return }
        (redoStack, undoStack, strokes, selected, isRestyling) = (redoStack + [strokes], undoStack.dropLast(), previous, nil, false)
        redraw()
    }

    func redo() {
        guard let next = redoStack.last else { return }
        (undoStack, redoStack, strokes, selected, isRestyling) = (undoStack + [strokes], redoStack.dropLast(), next, nil, false)
        redraw()
    }

    // MARK: キー

    // ⌘, で設定、⌘Z で取り消し、⇧⌘Z でやり直し。⌘ 付きのキーは keyDown より先にここへ来る
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 文字を打っている間の ⌘Z などは、入力欄に任せる
        guard textField == nil else { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (modifiers, Int(event.keyCode)) {
        case (.command, kVK_ANSI_Comma): onSettings()
        case (.command, kVK_ANSI_Z): undo()
        case ([.command, .shift], kVK_ANSI_Z): redo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // 文字ではなく keyCode で見る。日本語入力がオンでも同じキーで効く
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return }
        let code = Int(event.keyCode)
        if code == kVK_Escape {
            onClose()
        } else if code == kVK_Delete || code == kVK_ForwardDelete, let index = selected {
            selected = nil
            commit(strokes.enumerated().filter { $0.offset != index }.map(\.element))
        } else if let tool = Tool.allCases.first(where: { $0.keyCode == code }) {
            if tool != .select { selected = nil }
            model.select(tool)
            redraw()
        }
    }

    // MARK: マウス

    // アクセシビリティの許可がないときだけ、窓が直接マウスを受けてここを通る。
    // 許可があるときは窓を素通しにし、AppDelegate のイベントタップが begin / drag / end を呼ぶ
    override func mouseDown(with event: NSEvent) { begin(at: convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil), constrained: event.modifierFlags.contains(.shift))
    }
    override func mouseUp(with event: NSEvent) { end() }

    func begin(at point: CGPoint) {
        finishText()
        isRestyling = false
        if model.tool == .select {
            // 手前に描いたものから当たりを見る
            selected = strokes.indices.reversed().first { hit(strokes[$0], at: point) }
            grab = selected == nil ? nil : (point, strokes)
            if let index = selected { adoptStyle(of: strokes[index]) }
            redraw()
            return
        }
        selected = nil
        model.showsOptions = false // 描いている間は、色と太さの帯で画面を隠さない
        let config = store.config
        if model.tool == .text {
            startText(at: point, config: config)
            return
        }
        let isHighlighter = model.tool == .highlighter
        let color = isHighlighter
            ? (NSColor(hex: config.highlighterColor) ?? .systemYellow).withAlphaComponent(0.4)
            : NSColor(hex: config.strokeColor) ?? .systemRed
        // 蛍光ペンは文字の高さを覆えるよう、線の 4.5 倍の太さにする
        let width = config.clampedStrokeWidth * (isHighlighter ? 4.5 : 1)
        // 番号は、いま出ている番号の続きから振る。全消去すると 1 に戻る
        let number = (strokes.map(\.number).max() ?? 0) + 1
        current = Stroke(tool: model.tool, points: [point], color: color, width: width,
                         isFilled: model.fillsShapes, number: model.tool == .counter ? number : 0,
                         startHead: model.arrowStartHead, endHead: model.arrowEndHead)
        redraw()
    }

    /// `constrained` は Shift を押している間。線はまっすぐに、図形は縦横の長さを揃える
    func drag(to point: CGPoint, constrained: Bool = false) {
        if let grab, let index = selected, grab.before.indices.contains(index) {
            // 選んだものを、掴んだ点からの差だけ動かす
            let dx = point.x - grab.point.x, dy = point.y - grab.point.y
            var moved = grab.before[index]
            moved.points = moved.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            strokes = grab.before.enumerated().map { $0.offset == index ? moved : $0.element }
            redraw()
            return
        }
        guard let stroke = current, let start = stroke.points.first else { return }
        let end = constrained ? constrainedPoint(tool: stroke.tool, start: start, point: point) : point
        var next = stroke
        // 図形は始点と終点だけ、番号は置く場所だけ、線は通った点をすべて持つ
        next.points = stroke.tool == .counter ? [point] : stroke.tool.isShape || constrained ? [start, end] : stroke.points + [point]
        current = next
        redraw()
    }

    func end() {
        if let grab {
            // 動かしていたら、動かす前を取り消しの履歴に積む
            if let index = selected, grab.before.indices.contains(index), grab.before[index].points != strokes[index].points {
                undoStack = undoStack + [grab.before]
                redoStack = []
            }
            self.grab = nil
            return
        }
        guard var stroke = current else { return }
        if stroke.tool == .capture {
            // 撮る前に、範囲の枠を消しておく
            current = nil
            redraw()
            if model.capturesWindow, let point = stroke.points.last {
                onCapture(.window(at: point))
            } else if let rect = rect(of: stroke), rect.width > 4, rect.height > 4 {
                onCapture(.area(rect))
            }
            return
        }
        // ドラッグせずに離したスポットライトやぼかしは、何も囲んでいないので捨てる
        if [.spotlight, .mosaic].contains(stroke.tool), stroke.points.count < 2 {
            current = nil
            redraw()
            return
        }
        stroke.finishedAt = Date()
        commit(strokes + [stroke])
    }

    // MARK: 選択

    private func hit(_ stroke: Stroke, at point: CGPoint) -> Bool {
        switch stroke.tool {
        case .pen, .highlighter, .fading, .arrow:
            distance(from: point, toPolyline: stroke.points) <= max(stroke.width / 2, 8)
        default:
            frame(of: stroke).insetBy(dx: -6, dy: -6).contains(point)
        }
    }

    /// 描いたものを囲む四角。選択の枠と、当たり判定に使う
    private func frame(of stroke: Stroke) -> NSRect {
        guard let first = stroke.points.first else { return .zero }
        switch stroke.tool {
        case .text:
            return NSRect(origin: first, size: attributed(stroke, alpha: 1).size())
        case .counter:
            let radius = counterRadius(stroke)
            return NSRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2)
        default:
            let xs = stroke.points.map(\.x), ys = stroke.points.map(\.y)
            let pad = stroke.tool == .arrow ? stroke.width * 2 : stroke.width / 2
            return NSRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
                .insetBy(dx: -pad, dy: -pad)
        }
    }

    // 蛍光ペンは、設定の太さの 4.5 倍・不透明度 0.4 で描いている
    private func styleScale(_ stroke: Stroke) -> CGFloat { stroke.tool == .highlighter ? 4.5 : 1 }

    /// 選んだものの色と太さを、帯に映す
    private func adoptStyle(of stroke: Stroke) {
        isAdoptingStyle = true
        store.config.strokeColor = stroke.color.withAlphaComponent(1).hex
        store.config.strokeWidth = stroke.width / styleScale(stroke)
        isAdoptingStyle = false
    }

    private func restyleSelected(with config: Config) {
        guard !isAdoptingStyle, let index = selected, strokes.indices.contains(index) else { return }
        var stroke = strokes[index]
        let color = (NSColor(hex: config.strokeColor) ?? stroke.color).withAlphaComponent(stroke.color.alphaComponent)
        let width = config.clampedStrokeWidth * styleScale(stroke)
        guard color.hex != stroke.color.hex || width != stroke.width else { return }
        (stroke.color, stroke.width) = (color, width)
        if !isRestyling {
            (undoStack, redoStack, isRestyling) = (undoStack + [strokes], [], true)
        }
        strokes = strokes.enumerated().map { $0.offset == index ? stroke : $0.element }
        redraw()
    }

    // MARK: テキスト

    private func font(width: CGFloat) -> NSFont { .systemFont(ofSize: 10 + width * 3, weight: .semibold) }

    private func attributed(_ stroke: Stroke, alpha: CGFloat) -> NSAttributedString {
        NSAttributedString(string: stroke.text, attributes: [
            .font: font(width: stroke.width),
            .foregroundColor: stroke.color.withAlphaComponent(stroke.color.alphaComponent * alpha),
        ])
    }

    // 押した場所に入力欄を置く。Return、Esc、ほかの場所のクリックで確定する
    private func startText(at point: CGPoint, config: Config) {
        let field = NSTextField(string: "")
        field.font = font(width: config.clampedStrokeWidth)
        field.textColor = NSColor(hex: config.strokeColor) ?? .systemRed
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        let height = field.fittingSize.height
        field.frame = NSRect(x: point.x, y: point.y - height / 2, width: max(bounds.maxX - point.x - 8, 80), height: height)
        addSubview(field)
        textField = field
        window?.makeFirstResponder(field)
    }

    private func finishText() {
        guard let field = textField else { return }
        textField = nil // 入力欄を外すと「編集が終わった」がもう一度来るので、先に手放す
        let stroke = Stroke(tool: .text, points: [.zero], color: field.textColor ?? .systemRed,
                            width: store.config.clampedStrokeWidth, text: field.stringValue, finishedAt: Date())
        // 入力欄の文字は、枠の左上から少し内側に描かれる
        let size = attributed(stroke, alpha: 1).size()
        var placed = stroke
        placed.points = [CGPoint(x: field.frame.minX + 2, y: field.frame.maxY - size.height)]
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        if !field.stringValue.isEmpty { commit(strokes + [placed]) }
    }

    func controlTextDidEndEditing(_ notification: Notification) { finishText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        finishText() // Esc は入力の確定に使い、ツールバーは閉じない
        return true
    }

    // MARK: 描画

    override func draw(_ dirtyRect: NSRect) {
        // 完全に透明だとクリックが下のアプリへ抜けることがあるので、見えない程度に塗る
        NSColor(white: 0, alpha: 0.01).setFill()
        bounds.fill()
    }

    private func drawInk() {
        let now = Date()
        let all = strokes + (current.map { [$0] } ?? [])
        // スポットライトがあれば、その四角の外を暗くする。ほかの線はその上に描く
        let spots = all.filter { $0.tool == .spotlight }.compactMap(rect(of:))
        if !spots.isEmpty {
            let dim = NSBezierPath(rect: bounds)
            spots.forEach { dim.append(NSBezierPath(roundedRect: $0, xRadius: 8, yRadius: 8)) }
            dim.windingRule = .evenOdd
            NSColor(white: 0, alpha: 0.55).setFill()
            dim.fill()
        }
        all.forEach { draw($0, now: now) }
        if let index = selected, strokes.indices.contains(index) {
            let outline = NSBezierPath(roundedRect: frame(of: strokes[index]).insetBy(dx: -4, dy: -4), xRadius: 4, yRadius: 4)
            outline.setLineDash([4, 3], count: 2, phase: 0)
            outline.lineWidth = 1
            NSColor.white.setStroke()
            outline.stroke()
            outline.setLineDash([4, 3], count: 2, phase: 3.5)
            NSColor.systemBlue.setStroke()
            outline.stroke()
        }
        scheduleFadeTickIfNeeded()
    }

    private func opacity(of stroke: Stroke, now: Date) -> Double {
        guard stroke.tool == .fading, let finishedAt = stroke.finishedAt else { return 1 }
        return fadeOpacity(age: now.timeIntervalSince(finishedAt))
    }

    private func rect(of stroke: Stroke) -> NSRect? {
        guard let first = stroke.points.first, let last = stroke.points.last, stroke.points.count > 1 else { return nil }
        return NSRect(x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x), height: abs(last.y - first.y))
    }

    private func counterRadius(_ stroke: Stroke) -> CGFloat { max(9, stroke.width * 2.2) }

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
            let outline = arrowOutline(from: first, to: last, width: stroke.width, startHead: stroke.startHead, endHead: stroke.endHead)
            guard let tip = outline.first else { return }
            path.move(to: tip)
            outline.dropFirst().forEach { path.line(to: $0) }
            path.close()
            path.lineWidth = 1 // 角を少し丸めるだけの縁
            path.fill()
        case .rectangle, .ellipse:
            guard let rect = rect(of: stroke) else { return }
            if stroke.tool == .rectangle { path.appendRect(rect) } else { path.appendOval(in: rect) }
            if stroke.isFilled { path.fill() }
        case .counter:
            // 太さに合わせて大きくなる丸に、白い数字を入れる
            let radius = counterRadius(stroke)
            NSBezierPath(ovalIn: NSRect(x: last.x - radius, y: last.y - radius, width: radius * 2, height: radius * 2)).fill()
            let text = NSAttributedString(string: "\(stroke.number)", attributes: [
                .font: NSFont.systemFont(ofSize: radius * 1.2, weight: .bold),
                .foregroundColor: NSColor.white,
            ])
            let size = text.size()
            text.draw(at: NSPoint(x: last.x - size.width / 2, y: last.y - size.height / 2))
            return
        case .text:
            attributed(stroke, alpha: 1).draw(at: first)
            return
        case .capture:
            // 撮る範囲の枠。ウィンドウを撮るときは出さない
            guard !model.capturesWindow, let rect = rect(of: stroke) else { return }
            let outline = NSBezierPath(rect: rect)
            outline.setLineDash([6, 4], count: 2, phase: 0)
            outline.lineWidth = 1
            NSColor.white.setStroke()
            outline.stroke()
            return
        case .spotlight, .mosaic, .select:
            return // スポットライトは drawInk の先頭で、ぼかしは専用の面で済ませている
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
            let kept = strokes.filter { opacity(of: $0, now: now) > 0 }
            // 線が減ると位置がずれるので、選択は外す
            if kept.count != strokes.count { (selected, grab) = (nil, nil) }
            strokes = kept
            redraw()
        }
    }
}

/// 線を描くだけの面。マウスは受けず、親の CanvasView に任せる
private final class InkView: NSView {
    var onDraw: () -> Void = {}
    override func draw(_ dirtyRect: NSRect) { onDraw() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
