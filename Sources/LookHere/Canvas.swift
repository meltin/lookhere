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
    private(set) var selected: Int? {
        didSet { if selected == nil, oldValue != nil { model.giveBackStyle() } }
    }
    // 選んだものを動かしている間の、掴んだ点と掴む前の一覧。四隅のつまみを掴んだら、反対の角を軸に伸び縮みさせる。
    // つまみの少し外側を掴んだら、中心で回す
    private var grab: (point: CGPoint, before: [Stroke], resize: (anchor: CGPoint, corner: CGPoint)?, isRotating: Bool)?
    // つまみを引いている間の、Shift を押す直前の縦横の倍率。Shift を押している間は、この時点の比を保つ
    private var freeScale: (x: CGFloat, y: CGFloat) = (1, 1)
    /// ウィンドウを撮るとき、マウスの下の窓に出す枠
    var hoverRect: NSRect? { didSet { if hoverRect != oldValue { ink.needsDisplay = true } } }
    /// 範囲を撮るときの照準。マウスの位置（画面の端から端までの線を引く）と、その周りを拡大した画像
    var aim: (point: CGPoint, loupe: CGImage?)? { didSet { ink.needsDisplay = true } }
    // 色や太さを続けて変えている間は、取り消しの履歴を 1 つにまとめる
    private var isRestyling = false
    private var isAdoptingStyle = false
    private var styleSink: AnyCancellable?

    // 線はこの子ビューに描く。ぼかしの面をその下に挟むため
    private let ink = InkView()
    /// 描画面の下にある画面を、見た目と強さごとに全体ぼかした画像。ぼかしの四角は、これを切り抜いて描く（AppDelegate が映像から作って渡す）
    var backdrops: [MosaicLook: CGImage] = [:] { didSet { ink.needsDisplay = true } }
    /// いま要る見た目と強さの組（描いている途中のものを含む）が変わったとき。空なら映像を止める
    var onMosaicChange: (Set<MosaicLook>) -> Void = { _ in }
    private var looks: Set<MosaicLook> = []
    private var textField: NSTextField?
    private var textObserver: NSObjectProtocol?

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

    private static let accent = NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)
    // 四角・ぼかし・スポットライトで揃える角の丸み
    private static let cornerRadius: CGFloat = 8

    /// その場所で出すカーソル。ツールと、マウスの下にあるものに合わせる
    func cursor(at point: CGPoint) -> NSCursor {
        switch model.tool {
        case .select:
            if let grab {
                if grab.isRotating, let index = selected, strokes.indices.contains(index) { return rotateCursor(at: point, around: strokes[index]) }
                return grab.resize.map { resizeCursor(corner: $0.corner, anchor: $0.anchor) } ?? .closedHand
            }
            if let index = selected, strokes.indices.contains(index), let box = handleBox(of: strokes[index]) {
                let local = local(point, in: strokes[index])
                if isInRotateZone(local, of: box) { return rotateCursor(at: point, around: strokes[index]) }
                if let corner = corners(of: box).first(where: { isNear($0, local) }) {
                    return resizeCursor(corner: corner, anchor: CGPoint(x: box.minX + box.maxX - corner.x, y: box.minY + box.maxY - corner.y))
                }
            }
            if hitIndex(at: point) != nil { return .openHand }
            // 描くツールから入った選択では、何もない場所を押すと描き始めるので、そのツールのカーソルにする
            return model.returnTool.map { $0 == .text ? .iBeam : .crosshair } ?? .arrow
        case .capture:
            return model.capturesWindow ? Self.cameraCursor : .crosshair
        default:
            // 描くツールのままでも、描いたものの上では掴める
            if grabsImplicitly, hitIndex(at: point) != nil { return .openHand }
            return model.tool == .text ? .iBeam : .crosshair
        }
    }

    /// ウィンドウを撮るときのカーソル
    private static let cameraCursor = symbolCursor("camera.fill")
    // 回すカーソル。向き（斜め 4 方向）ごとに 1 度だけ作る
    private static var rotateCursors: [Int: NSCursor] = [:]

    /// 角の外側で、回せることを示すカーソル。両端に矢じりのある弧で、選んだものの中心から見て外へふくらむ向きにする。
    /// 向きは斜め 45 度の 4 つだけ。マウスが中心のどちら側にあるかで選ぶ
    private func rotateCursor(at point: CGPoint, around stroke: Stroke) -> NSCursor {
        let center = pivot(of: stroke)
        let (isRight, isUp) = (point.x >= center.x, point.y >= center.y)
        let step = isUp ? (isRight ? 1 : 3) : (isRight ? -1 : -3)
        if let cursor = Self.rotateCursors[step] { return cursor }
        let (side, radius, spread) = (CGFloat(26), CGFloat(11), CGFloat.pi * 0.31)
        let angle = CGFloat(step) * .pi / 4
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let middle = CGPoint(x: side / 2, y: side / 2)
            // 弧の中心を手前へずらして、弧の真ん中が画像の真ん中（指す場所）を通るようにする
            let origin = CGPoint(x: middle.x - radius * cos(angle), y: middle.y - radius * sin(angle))
            // 矢じりの長さの分だけ、弧を手前で止める
            let (headLength, headHalf) = (CGFloat(4.5), CGFloat(3))
            let inset = headLength / radius
            let arc = NSBezierPath()
            arc.appendArc(withCenter: origin, radius: radius, startAngle: (angle - spread + inset) * 180 / .pi, endAngle: (angle + spread - inset) * 180 / .pi)
            // 両端に、弧の続きの向きを指す細い三角を付ける
            let heads = NSBezierPath()
            for sign in [CGFloat(-1), 1] {
                let (tip, base) = (angle + sign * spread, angle + sign * (spread - inset))
                let out = CGPoint(x: cos(base), y: sin(base))
                let foot = CGPoint(x: origin.x + radius * out.x, y: origin.y + radius * out.y)
                heads.move(to: CGPoint(x: origin.x + radius * cos(tip), y: origin.y + radius * sin(tip)))
                heads.line(to: CGPoint(x: foot.x + out.x * headHalf, y: foot.y + out.y * headHalf))
                heads.line(to: CGPoint(x: foot.x - out.x * headHalf, y: foot.y - out.y * headHalf))
                heads.close()
            }
            // 細い黒に、1pt の白い縁。明るい画面でも暗い画面でも見える
            NSColor.white.set()
            (arc.lineWidth, heads.lineWidth, heads.lineJoinStyle) = (3.6, 2, .round)
            arc.stroke()
            heads.stroke()
            NSColor.black.set()
            arc.lineWidth = 1.6
            arc.stroke()
            heads.fill()
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
        Self.rotateCursors[step] = cursor
        return cursor
    }

    /// 白い記号に影を付けて、明るい画面でも見えるようにしたカーソル
    private static func symbolCursor(_ name: String) -> NSCursor {
        let configuration = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold).applying(.init(paletteColors: [.white]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return .arrow }
        let size = NSSize(width: symbol.size.width + 6, height: symbol.size.height + 6)
        let image = NSImage(size: size, flipped: false) { _ in
            let shadow = NSShadow()
            (shadow.shadowColor, shadow.shadowBlurRadius, shadow.shadowOffset) = (NSColor.black.withAlphaComponent(0.8), 2, .zero)
            shadow.set()
            symbol.draw(at: NSPoint(x: 3, y: 3), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }

    private func resizeCursor(corner: CGPoint, anchor: CGPoint) -> NSCursor {
        let (isLeft, isTop) = (corner.x < anchor.x, corner.y > anchor.y)
        return .frameResize(position: isTop ? (isLeft ? .topLeft : .topRight) : (isLeft ? .bottomLeft : .bottomRight), directions: .all)
    }

    // MARK: 一覧の更新

    private func redraw() {
        let needed = Set((strokes + (current.map { [$0] } ?? [])).filter { $0.tool == .mosaic }.map(\.mosaic))
        if needed != looks {
            looks = needed
            onMosaicChange(needed)
        }
        ink.needsDisplay = true
        // ツールバーのボタンの見た目に使う。同じ値は書かない（書くたびにツールバーが描き直される）
        let kind = selected.flatMap { strokes.indices.contains($0) ? strokes[$0].tool : nil }
        if model.canUndo == undoStack.isEmpty { model.canUndo = !undoStack.isEmpty }
        if model.canRedo == redoStack.isEmpty { model.canRedo = !redoStack.isEmpty }
        if model.selectedKind != kind { model.selectedKind = kind }
        let isFilled = selected.map { strokes.indices.contains($0) && strokes[$0].isFilled } ?? false
        if model.selectedIsFilled != isFilled { model.selectedIsFilled = isFilled }
        let isStretched = selected.map { strokes.indices.contains($0) && strokes[$0].scale != 1 } ?? false
        if model.selectedIsStretched != isStretched { model.selectedIsStretched = isStretched }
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
        (strokes, current, undoStack, redoStack, selected, grab, textField, aim) = ([], nil, [], [], nil, nil, nil, nil)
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

    // ⌘ や ⌃ 付きのキーは keyDown より先にここへ来る。⌘, の設定だけは替えられない
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 文字を打っている間の ⌘Z などは、入力欄に任せる
        guard textField == nil else { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, Int(event.keyCode) == kVK_ANSI_Comma {
            onSettings()
            return true
        }
        guard !modifiers.isDisjoint(with: [.command, .control]), perform(event) else { return super.performKeyEquivalent(with: event) }
        return true
    }

    // 文字ではなく keyCode で見る。日本語入力がオンでも同じキーで効く
    override func keyDown(with event: NSEvent) {
        let code = Int(event.keyCode)
        let isPlain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if isPlain, code == kVK_Escape {
            onClose()
        } else if isPlain, code == kVK_Delete || code == kVK_ForwardDelete, let index = selected {
            selected = nil
            commit(strokes.enumerated().filter { $0.offset != index }.map(\.element))
        } else {
            _ = perform(event)
        }
    }

    /// 設定のショートカットに当たれば、その操作をする。修飾キーまで同じものだけが当たる
    private func perform(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard let shortcut = shortcutText(keyCode: Int(event.keyCode), modifiers: modifiers),
              let command = store.config.command(for: shortcut) else { return false }
        switch command {
        case .undo: undo()
        case .redo: redo()
        case .clearAll: clearAll()
        case .autoFade: store.config.fadesDrawings.toggle()
        // 設定に書けば、バーのボタンを押したときと同じ道で出る・消える。帯もボタンと同じに出す・戻す
        case .cursorHighlight:
            store.config.cursorHighlight.enabled.toggle()
            model.showExtraOptions(.highlight, isOn: store.config.cursorHighlight.enabled)
        case .clickEffect:
            store.config.cursorHighlight.clickRipple.toggle()
            model.showExtraOptions(.click, isOn: store.config.cursorHighlight.clickRipple)
        case .tool(let tool):
            if tool != .select { selected = nil }
            // 撮影のキーをもう一度押すと、バーのボタンと同じく、撮るのをやめて前のツールに戻る
            if tool == .capture, model.tool == .capture { model.pick(tool) } else { model.select(tool) }
            if model.tool != .capture { aim = nil }
            redraw()
            // マウスを動かす前から、選んだツールのカーソルにする
            if let window { cursor(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)).set() }
        }
        return true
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
        // 画面を触ったら、カーソル強調とクリックの効果の帯はしまう。残すと、選択ツールで選んだものの帯が出ない
        if model.extraOptions != nil { (model.showsOptions, model.extraOptions) = (false, nil) }
        // V にしていなくても、描いたものの上を押したら、選択ツールに替えて掴む
        if grabsImplicitly, hitIndex(at: point) != nil { model.selectTemporarily() }
        if model.tool == .select {
            // 選んでいるものの四隅のつまみを掴んだら大きさを変え、その少し外側を掴んだら回す
            if let index = selected, strokes.indices.contains(index), let box = handleBox(of: strokes[index]) {
                let local = local(point, in: strokes[index])
                if isInRotateZone(local, of: box) {
                    grab = (point: point, before: strokes, resize: nil, isRotating: true)
                    return
                }
                if let corner = corners(of: box).first(where: { isNear($0, local) }) {
                    let anchor = CGPoint(x: box.minX + box.maxX - corner.x, y: box.minY + box.maxY - corner.y)
                    grab = (point: point, before: strokes, resize: (anchor: anchor, corner: corner), isRotating: false)
                    freeScale = (1, 1)
                    return
                }
            }
            selected = hitIndex(at: point)
            if selected == nil { grab = nil } else { grab = (point: point, before: strokes, resize: nil, isRotating: false) }
            if let index = selected { adoptStyle(of: strokes[index]) }
            // 描くツールから入った選択は、何もない場所を押すと元のツールに戻り、そのまま描き始める
            guard selected == nil, let tool = model.returnTool else {
                redraw()
                return
            }
            model.select(tool)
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
        // 塗りつぶした四角は、ツールとして分かれているだけで、描いたものは塗りつぶしの印が付いた四角
        let isFilled = model.tool == .filledRectangle
        current = Stroke(tool: isFilled ? .rectangle : model.tool, points: [point], color: color, width: width,
                         isFilled: isFilled, number: model.tool == .counter ? number : 0,
                         startHead: config.arrowStartHead, endHead: config.arrowEndHead)
        current?.mosaic = MosaicLook(style: config.mosaicStyle, strength: config.clampedMosaicStrength)
        // ぼかしは隠すためのものなので、勝手に消さない。スポットライトも残す
        current?.fades = config.fadesDrawings && ![.mosaic, .spotlight].contains(model.tool)
        redraw()
    }

    /// `constrained` は Shift を押している間。線はまっすぐに、図形は縦横の長さを揃える。
    /// 選んだものの大きさを変えているときは、縦横の比を保つ
    func drag(to point: CGPoint, constrained: Bool = false) {
        if let grab, let index = selected, grab.before.indices.contains(index) {
            let before = grab.before[index]
            var moved = before
            if grab.isRotating {
                // 中心から見た、掴んだ点からの角度の差だけ回す。Shift を押している間は 15 度刻み
                let center = pivot(of: before)
                let angle = before.rotation + atan2(point.y - center.y, point.x - center.x) - atan2(grab.point.y - center.y, grab.point.x - center.x)
                let step = CGFloat.pi / 12
                moved.rotation = constrained ? (angle / step).rounded() * step : angle
            } else if let resize = grab.resize {
                let (anchor, corner) = (resize.anchor, resize.corner)
                // つまみと角は、回す前の向きで持っている。マウスの位置もそこへ戻して比べる。
                // つまみの真ん中を掴んだとは限らないので、掴んだ点からの動きを、つまみの位置に足す（掴んだ瞬間に跳ねない）
                let (here, grabbed) = (local(point, in: before), local(grab.point, in: before))
                let point = CGPoint(x: corner.x + here.x - grabbed.x, y: corner.y + here.y - grabbed.y)
                if [.text, .counter].contains(moved.tool) {
                    moved = rescaled(moved, anchor: anchor, corner: corner, to: point)
                } else {
                    // 反対の角を軸に、つまみの動きに合わせて伸び縮みさせる（幅や高さのない線は、その向きには伸ばさない）
                    var sx = corner.x == anchor.x ? 1 : (point.x - anchor.x) / (corner.x - anchor.x)
                    var sy = corner.y == anchor.y ? 1 : (point.y - anchor.y) / (corner.y - anchor.y)
                    // Shift を押している間は、押した時点の縦横の比を保つ（掴んだときの比に戻すと、押した瞬間に辺が跳ねる）。
                    // マウスの位置を、反対の角から「押した時点のつまみ」への対角線に下ろして、その長さの比を縦にも横にも掛ける。
                    // 縦と横の倍率の大きいほうに揃えると、細長い図形では、短い辺の向きに少し動いただけで全体が何倍にもなる
                    let (dx, dy) = ((corner.x - anchor.x) * freeScale.x, (corner.y - anchor.y) * freeScale.y)
                    if constrained, dx != 0, dy != 0 {
                        let scale = ((point.x - anchor.x) * dx + (point.y - anchor.y) * dy) / (dx * dx + dy * dy)
                        (sx, sy) = (freeScale.x * scale, freeScale.y * scale)
                    } else {
                        freeScale = (sx, sy)
                    }
                    moved.points = moved.points.map { CGPoint(x: anchor.x + ($0.x - anchor.x) * sx, y: anchor.y + ($0.y - anchor.y) * sy) }
                }
                // 回してあるものは、大きさが変わると中心が動き、反対の角が画面の上でずれる。ずれた分だけ戻す
                let (was, now) = (anchor.applying(turn(of: before)), anchor.applying(turn(of: moved)))
                moved.points = moved.points.map { CGPoint(x: $0.x + was.x - now.x, y: $0.y + was.y - now.y) }
            } else {
                // 選んだものを、掴んだ点からの差だけ動かす
                let dx = point.x - grab.point.x, dy = point.y - grab.point.y
                moved.points = moved.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            }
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
            if let index = selected, grab.before.indices.contains(index),
               grab.before[index].points != strokes[index].points || grab.before[index].scale != strokes[index].scale
                || grab.before[index].rotation != strokes[index].rotation {
                undoStack = undoStack + [grab.before]
                redoStack = []
                adoptStyle(of: strokes[index]) // つまみで変えた大きさを、帯の太さに映す
            }
            self.grab = nil
            redraw()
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

    /// 描くツールのまま、描いたものの上を押して掴めるか。ペンの仲間は掴まない。
    /// 線の上から描き足すこと（二重線、囲み直し）が多く、掴むと描けなくなるため
    private var grabsImplicitly: Bool {
        model.tool != .select && model.tool != .capture && !Tool.freehand.contains(model.tool)
    }

    /// 手前に描いたものから見て、その点にある最初のもの。
    /// 描くツールのまま掴むとき（選択ツールを自分で選んでいないとき）は、上に描き足すことの多いもの
    /// （スポットライト・ぼかし）と、すぐ消える線は当てない
    private func hitIndex(at point: CGPoint) -> Int? {
        let isImplicit = model.tool != .select || model.returnTool != nil
        return strokes.indices.reversed().first {
            !(isImplicit && ([.spotlight, .mosaic].contains(strokes[$0].tool) || strokes[$0].fades)) && hit(strokes[$0], at: point)
        }
    }

    private func hit(_ stroke: Stroke, at point: CGPoint) -> Bool {
        let point = local(point, in: stroke)
        let reach = max(stroke.width / 2, 8)
        return switch stroke.tool {
        case .pen, .highlighter, .arrow:
            distance(from: point, toPolyline: stroke.points) <= reach
        case .rectangle where !stroke.isFilled, .ellipse where !stroke.isFilled:
            // 枠だけの図形は、線の上だけ当てる。内側は空いているので、そこには描き足せる
            rect(of: stroke).map { rect in
                func contains(_ box: NSRect) -> Bool {
                    guard box.width > 0, box.height > 0 else { return false }
                    guard stroke.tool == .ellipse else { return box.contains(point) }
                    return pow((point.x - box.midX) / (box.width / 2), 2) + pow((point.y - box.midY) / (box.height / 2), 2) <= 1
                }
                return contains(rect.insetBy(dx: -reach, dy: -reach)) && !contains(rect.insetBy(dx: reach, dy: reach))
            } ?? false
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

    /// 大きさを変えるつまみを置く四角。点 1 つだけの線には出さない
    private func handleBox(of stroke: Stroke) -> NSRect? {
        if [.text, .counter].contains(stroke.tool) { return frame(of: stroke) }
        guard stroke.points.count > 1 else { return nil }
        let xs = stroke.points.map(\.x), ys = stroke.points.map(\.y)
        return NSRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
    }

    /// テキストと番号は、つまみを引いた分だけ倍率を変え、反対の角は動かさない。
    /// 太さは変えない。変えると、選んだときに 5 段階にない値が次に描く設定へ入ってしまう
    private func rescaled(_ stroke: Stroke, anchor: CGPoint, corner: CGPoint, to point: CGPoint) -> Stroke {
        let scale = hypot(point.x - anchor.x, point.y - anchor.y) / max(hypot(corner.x - anchor.x, corner.y - anchor.y), 1)
        var next = stroke
        // 大きいほうには限りを付けない
        next.scale = max(stroke.scale * scale, 0.2)
        let size = frame(of: next).size
        let origin = CGPoint(x: corner.x > anchor.x ? anchor.x : anchor.x - size.width, y: corner.y > anchor.y ? anchor.y : anchor.y - size.height)
        // テキストは左下、番号は中心が位置
        next.points = [stroke.tool == .text ? origin : CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)]
        return next
    }

    /// 回す中心。つまみを置く四角（なければ囲む四角）の真ん中
    private func pivot(of stroke: Stroke) -> CGPoint {
        let box = handleBox(of: stroke) ?? frame(of: stroke)
        return CGPoint(x: box.midX, y: box.midY)
    }

    /// 回す前の向きの座標を、画面の上の座標にする変換
    private func turn(of stroke: Stroke) -> CGAffineTransform {
        guard stroke.rotation != 0 else { return .identity }
        let center = pivot(of: stroke)
        return CGAffineTransform(translationX: center.x, y: center.y).rotated(by: stroke.rotation).translatedBy(x: -center.x, y: -center.y)
    }

    /// 画面の上の点を、回す前の向きの座標に戻す。当たり判定とつまみは、こちらの座標で見る
    private func local(_ point: CGPoint, in stroke: Stroke) -> CGPoint { point.applying(turn(of: stroke).inverted()) }

    /// 回すために掴める場所。四隅のつまみのすぐ外側で、選んだものの上（動かすために掴む場所）は除く
    private func isInRotateZone(_ point: CGPoint, of box: NSRect) -> Bool {
        !box.insetBy(dx: -6, dy: -6).contains(point)
            && corners(of: box).contains { !isNear($0, point) && hypot($0.x - point.x, $0.y - point.y) <= 26 }
    }

    private func isNear(_ knob: CGPoint, _ point: CGPoint) -> Bool { hypot(knob.x - point.x, knob.y - point.y) <= 10 }

    private func corners(of box: NSRect) -> [CGPoint] {
        [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY)]
    }

    // 蛍光ペンは、設定の太さの 4.5 倍・不透明度 0.4 で描いている
    private func styleScale(_ stroke: Stroke) -> CGFloat { stroke.tool == .highlighter ? 4.5 : 1 }

    /// 選んだものの色と太さを、帯に映す
    private func adoptStyle(of stroke: Stroke) {
        // 選んだものの見た目は、次に描くものへ引き継がない。選択が外れたら、選ぶ前の設定に戻す
        let config = store.config
        model.keepStyle { [store] in
            (store.config.strokeColor, store.config.strokeWidth) = (config.strokeColor, config.strokeWidth)
            (store.config.mosaicStyle, store.config.mosaicStrength) = (config.mosaicStyle, config.mosaicStrength)
            (store.config.arrowStartHead, store.config.arrowEndHead) = (config.arrowStartHead, config.arrowEndHead)
        }
        isAdoptingStyle = true
        store.config.strokeColor = stroke.color.withAlphaComponent(1).hex
        store.config.strokeWidth = stroke.width / styleScale(stroke)
        if stroke.tool == .arrow { (store.config.arrowStartHead, store.config.arrowEndHead) = (stroke.startHead, stroke.endHead) }
        if stroke.tool == .mosaic { (store.config.mosaicStyle, store.config.mosaicStrength) = (stroke.mosaic.style, stroke.mosaic.strength) }
        isAdoptingStyle = false
    }

    /// 帯で太さの段階を押したとき。引き伸ばしたテキストや番号を、その段階の大きさに戻す。
    /// 今と同じ段階を押したときは設定が変わらず、restyleSelected には届かないので、ここで戻す
    func resetScaleOfSelected() {
        guard model.tool == .select, let index = selected, strokes.indices.contains(index), strokes[index].scale != 1 else { return }
        if !isRestyling {
            (undoStack, redoStack, isRestyling) = (undoStack + [strokes], [], true)
        }
        strokes = strokes.enumerated().map { offset, stroke in
            guard offset == index else { return stroke }
            var next = stroke
            next.scale = 1
            return next
        }
        redraw()
    }

    private func restyleSelected(with config: Config) {
        // 選択ツールのときだけ。ほかのツールで帯を触っても、前に選んだものは変えない
        guard !isAdoptingStyle, model.tool == .select, let index = selected, strokes.indices.contains(index) else { return }
        var stroke = strokes[index]
        let color = (NSColor(hex: config.strokeColor) ?? stroke.color).withAlphaComponent(stroke.color.alphaComponent)
        // 太さは、スライダーを動かしたときだけ変える。色などを変えただけでは、つまみで広げた大きさを保つ
        // （この時点の store.config は、まだ変わる前の値）
        let width = config.strokeWidth == store.config.strokeWidth ? stroke.width : config.clampedStrokeWidth * styleScale(stroke)
        let heads = stroke.tool == .arrow ? (config.arrowStartHead, config.arrowEndHead) : (stroke.startHead, stroke.endHead)
        let mosaic = stroke.tool == .mosaic ? MosaicLook(style: config.mosaicStyle, strength: config.clampedMosaicStrength) : stroke.mosaic
        guard color.hex != stroke.color.hex || width != stroke.width || heads != (stroke.startHead, stroke.endHead)
            || mosaic != stroke.mosaic else { return }
        // 段階を選び直したら、つまみで引き伸ばした分は戻して、その段階の大きさにそろえる
        if width != stroke.width { stroke.scale = 1 }
        (stroke.color, stroke.width, stroke.startHead, stroke.endHead, stroke.mosaic) = (color, width, heads.0, heads.1, mosaic)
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
            .font: NSFont.systemFont(ofSize: font(width: stroke.width).pointSize * stroke.scale, weight: .semibold),
            .foregroundColor: stroke.color.withAlphaComponent(stroke.color.alphaComponent * alpha),
        ])
    }

    // 押した場所に入力欄を置く。Return で改行し、Esc かほかの場所のクリックで確定する
    private func startText(at point: CGPoint, config: Config) {
        let field = NSTextField(string: "")
        field.font = font(width: config.clampedStrokeWidth)
        field.textColor = NSColor(hex: config.strokeColor) ?? .systemRed
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = false
        field.delegate = self
        let height = field.fittingSize.height
        field.frame = NSRect(x: point.x, y: point.y - height / 2, width: 0, height: height)
        addSubview(field)
        textField = field
        fitText()
        window?.makeFirstResponder(field)
        // 日本語の変換中の文字は「文字が変わった」の知らせに乗らない。入力欄の中身そのものの変化を見て、枠を伸ばす
        textObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: (field.currentEditor() as? NSTextView)?.textStorage, queue: nil
        ) { [weak self] _ in
            // 中身を書き換えている最中には大きさを変えられないので、終わってから合わせる
            DispatchQueue.main.async { self?.fitText() }
        }
    }

    /// 入力欄を、打った文字の大きさに合わせる（上の端と左の端はそのまま）。周りの枠もこの大きさで描く
    private func fitText() {
        guard let field = textField, let font = field.font else { return }
        let lines = (field.currentEditor()?.string ?? field.stringValue).components(separatedBy: "\n")
        let widest = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        // 入力位置の線が収まる分だけ、幅に余裕を持たせる
        let width = min(widest + font.pointSize * 0.3 + 6, max(bounds.maxX - field.frame.minX - 8, 80))
        let height = NSLayoutManager().defaultLineHeight(for: font) * CGFloat(lines.count)
        field.frame = NSRect(x: field.frame.minX, y: field.frame.maxY - height, width: width, height: height)
        ink.needsDisplay = true
    }

    private func finishText() {
        guard let field = textField else { return }
        textField = nil // 入力欄を外すと「編集が終わった」がもう一度来るので、先に手放す
        textObserver.map(NotificationCenter.default.removeObserver)
        textObserver = nil
        let stroke = Stroke(tool: .text, points: [.zero], color: field.textColor ?? .systemRed,
                            width: store.config.clampedStrokeWidth, text: field.stringValue, finishedAt: Date())
        // 入力欄の文字は、枠の左上から少し内側に描かれる
        let size = attributed(stroke, alpha: 1).size()
        var placed = stroke
        placed.fades = store.config.fadesDrawings
        placed.points = [CGPoint(x: field.frame.minX + 2, y: field.frame.maxY - size.height)]
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        ink.needsDisplay = true // 入力欄の枠を消す
        if !field.stringValue.isEmpty { commit(strokes + [placed]) }
    }

    func controlTextDidEndEditing(_ notification: Notification) { finishText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            // Return は改行。行が増えた分、入力欄を上の端はそのままに下へ伸ばす
            textView.insertNewlineIgnoringFieldEditor(nil)
            fitText()
            return true
        }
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
        // ぼかしは画面の中身の代わりなので、いちばん下に描く。スポットライトの外にあれば、ほかの場所と同じように暗くなる
        all.filter { $0.tool == .mosaic }.forEach { draw($0, now: now) }
        // スポットライトがあれば、その四角の外を暗くする。ほかの線はその上に描く
        let spots = all.filter { $0.tool == .spotlight }.compactMap { stroke in
            rect(of: stroke).map { rect in
                let hole = NSBezierPath(roundedRect: rect, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
                let turn = turn(of: stroke)
                hole.transform(using: AffineTransform(m11: turn.a, m12: turn.b, m21: turn.c, m22: turn.d, tX: turn.tx, tY: turn.ty))
                return hole
            }
        }
        if !spots.isEmpty {
            let dim = NSBezierPath(rect: bounds)
            spots.forEach { dim.append($0) }
            dim.windingRule = .evenOdd
            NSColor(white: 0, alpha: 0.55).setFill()
            dim.fill()
        }
        all.filter { $0.tool != .mosaic }.forEach { draw($0, now: now) }
        if let index = selected, strokes.indices.contains(index) {
            // 枠とつまみは、選んだものと一緒に回す
            let context = NSGraphicsContext.current?.cgContext
            context?.saveGState()
            defer { context?.restoreGState() }
            context?.concatenate(turn(of: strokes[index]))
            // 枠は、つまみのある四隅を通る実線。つまみのないもの（テキスト・番号）は、少し外側を囲む
            let box = handleBox(of: strokes[index])
            // つまみのないもの（点 1 つだけの線）は、少し外側を囲む
            let outline = NSBezierPath(rect: box ?? frame(of: strokes[index]).insetBy(dx: -4, dy: -4))
            outline.lineWidth = 3.5
            Self.accent.setStroke()
            outline.stroke()
            // 大きさを変えるつまみ。白い丸に、枠と同じ色の縁
            let shadow = NSShadow()
            (shadow.shadowColor, shadow.shadowBlurRadius, shadow.shadowOffset) = (NSColor.black.withAlphaComponent(0.3), 2, NSSize(width: 0, height: -0.5))
            (box.map(corners(of:)) ?? []).forEach { corner in
                let knob = NSBezierPath(ovalIn: NSRect(x: corner.x - 7, y: corner.y - 7, width: 14, height: 14))
                NSGraphicsContext.saveGraphicsState()
                shadow.set()
                NSColor.white.setFill()
                knob.fill()
                NSGraphicsContext.restoreGraphicsState()
                knob.lineWidth = 3
                knob.stroke()
            }
        }
        // 引いている途中のぼかしと、打っている途中の文字は、枠で場所を見せる（描き終えたら消えるので、撮影や共有には残らない）
        let editing = current.flatMap { $0.tool == .mosaic ? rect(of: $0) : nil } ?? textField.map { $0.frame.insetBy(dx: -6, dy: -6).offsetBy(dx: 0, dy: -2) }
        if let editing {
            let outline = NSBezierPath(roundedRect: editing, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
            outline.lineWidth = 3.5
            Self.accent.setStroke()
            outline.stroke()
        }
        if let hoverRect {
            // 撮るウィンドウは、白い薄い塗りと枠で示す
            let outline = NSBezierPath(rect: hoverRect.insetBy(dx: 1.5, dy: 1.5))
            outline.lineWidth = 3
            NSColor.white.withAlphaComponent(0.3).setFill()
            outline.fill()
            Self.accent.setStroke()
            outline.stroke()
        }
        if let aim { drawAim(at: aim.point, loupe: aim.loupe) }
        scheduleFadeTickIfNeeded()
    }

    /// 範囲を撮るときの照準。細かい位置を合わせやすいように、縦横の線と、マウスの周りの拡大を出す
    private func drawAim(at point: CGPoint, loupe: CGImage?) {
        // 明るい画面でも暗い画面でも見えるよう、白い線に黒い線を重ねる
        for (color, width) in [(NSColor(white: 1, alpha: 0.5), CGFloat(1.5)), (NSColor(white: 0, alpha: 0.7), 0.5)] {
            color.setFill()
            NSRect(x: point.x - width / 2, y: 0, width: width, height: bounds.height).fill()
            NSRect(x: 0, y: point.y - width / 2, width: bounds.width, height: width).fill()
        }
        guard let loupe, let context = NSGraphicsContext.current?.cgContext else { return }
        // マウスの右下に出す。画面の端では、反対側へ回す
        let (side, gap) = (CGFloat(120), CGFloat(18))
        let box = NSRect(x: point.x + gap + side > bounds.maxX ? point.x - gap - side : point.x + gap,
                         y: point.y - gap - side < 0 ? point.y + gap : point.y - gap - side, width: side, height: side)
        let shape = NSBezierPath(roundedRect: box, xRadius: 16, yRadius: 16)
        context.saveGState()
        shape.addClip()
        context.interpolationQuality = .none // 画素をぼかさず、そのまま大きくする
        context.draw(loupe, in: box)
        NSColor(white: 0, alpha: 0.6).setFill()
        NSRect(x: box.midX - 0.25, y: box.minY, width: 0.5, height: side).fill()
        NSRect(x: box.minX, y: box.midY - 0.25, width: side, height: 0.5).fill()
        context.restoreGState()
        shape.lineWidth = 2
        NSColor(white: 0.1, alpha: 0.9).setStroke()
        shape.stroke()
    }

    private func opacity(of stroke: Stroke, now: Date) -> Double {
        guard stroke.fades, let finishedAt = stroke.finishedAt else { return 1 }
        // 手で書かれた値を信用せず、段階に寄せてから使う
        return fadeOpacity(age: now.timeIntervalSince(finishedAt), hold: Config.nearestStep(to: store.config.fadeSeconds, in: Config.fadeSecondsSteps))
    }

    private func rect(of stroke: Stroke) -> NSRect? {
        guard let first = stroke.points.first, let last = stroke.points.last, stroke.points.count > 1 else { return nil }
        return NSRect(x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x), height: abs(last.y - first.y))
    }

    private func counterRadius(_ stroke: Stroke) -> CGFloat { max(9, stroke.width * 2.2) * stroke.scale }

    private func draw(_ stroke: Stroke, now: Date) {
        guard let first = stroke.points.first, let last = stroke.points.last else { return }
        // 選択ツールで回した分だけ、回して描く
        let turn = turn(of: stroke)
        let turned = NSGraphicsContext.current?.cgContext
        turned?.saveGState()
        defer { turned?.restoreGState() }
        turned?.concatenate(turn)
        // 番号の白い数字やテキストも一緒に薄くなるよう、描く面ごと薄くする
        turned?.setAlpha(opacity(of: stroke, now: now))
        stroke.color.set()
        let path = NSBezierPath()
        path.lineWidth = stroke.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch stroke.tool {
        case .pen, .highlighter:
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
        case .rectangle, .filledRectangle, .ellipse:
            guard let rect = rect(of: stroke) else { return }
            if stroke.tool == .rectangle {
                path.appendRoundedRect(rect, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
            } else {
                path.appendOval(in: rect)
            }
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
            // 撮る範囲の外を暗くし、枠と大きさを出す。ウィンドウを撮るときは出さない
            guard !model.capturesWindow, let rect = rect(of: stroke) else { return }
            let dim = NSBezierPath(rect: bounds)
            dim.appendRect(rect)
            dim.windingRule = .evenOdd
            NSColor(white: 0, alpha: 0.4).setFill()
            dim.fill()
            let outline = NSBezierPath(rect: rect)
            outline.lineWidth = 1.5
            NSColor.white.setStroke()
            outline.stroke()
            let size = NSAttributedString(string: " \(Int(rect.width)) × \(Int(rect.height)) ", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.white, .backgroundColor: NSColor(white: 0, alpha: 0.7),
            ])
            // 範囲の下に出す。画面の下の端では、範囲の中に入れる
            size.draw(at: NSPoint(x: rect.minX, y: rect.minY > 24 ? rect.minY - 20 : rect.minY + 6))
            return
        case .mosaic:
            guard let rect = rect(of: stroke), let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            NSBezierPath(roundedRect: rect, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).addClip()
            context.concatenate(turn.inverted()) // 回すのは切り抜く形だけ。下の画面の画像は回さない
            // 強さを変えた直後は、その強さの画像がまだない。届くまで、ほかの強さの画像で隠す
            if let backdrop = backdrops[stroke.mosaic] ?? backdrops.values.first {
                context.draw(backdrop, in: bounds)
            } else {
                // 映像がまだ届いていない間と、画面収録の許可がないときは、灰色で隠す
                context.setFillColor(NSColor.gray.cgColor)
                context.fill(rect)
            }
            context.restoreGState()
            return
        case .spotlight, .select:
            return // スポットライトは drawInk の先頭で済ませている
        }
        path.stroke()
    }

    // 消えかけの線がある間だけ、約 30fps で描き直す。消えきった線は捨てる
    private func scheduleFadeTickIfNeeded() {
        guard !isFadeTickScheduled, strokes.contains(where: \.fades) else { return }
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
