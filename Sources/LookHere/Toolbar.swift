import Carbon.HIToolbox
import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case select, pen, highlighter, arrow, rectangle, filledRectangle, ellipse, text, counter, mosaic, spotlight, capture

    var id: String { rawValue }

    // 手描きの線。ツールバーではボタン 1 つにまとめ、種類は帯で選ぶ
    static let freehand: [Tool] = [.pen, .highlighter]
    // ツールバーでの並び。組の間に区切り線を入れる（図形／目印）
    static let groups: [[Tool]] = [[.arrow, .rectangle, .filledRectangle, .ellipse, .text], [.counter, .mosaic, .spotlight]]

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .capture: "camera"
        case .text: "textformat" // 日本語では「ああ」になるので、ToolButton で英語の形（Aa）に固定する
        case .mosaic: "checkerboard.rectangle"
        case .pen: "pencil"
        case .highlighter: "highlighter"
        case .arrow: "arrow.up.right"
        case .rectangle: "square"
        case .filledRectangle: "square.fill"
        case .ellipse: "circle"
        case .counter: "1.circle"
        case .spotlight: "rectangle.inset.filled"
        }
    }

    var name: String {
        switch self {
        case .select: "選択"
        case .capture: "撮影して保存"
        case .text: "テキスト"
        case .mosaic: "ぼかし"
        case .pen: "ペン"
        case .highlighter: "蛍光ペン"
        case .arrow: "矢印"
        case .rectangle: "四角"
        case .filledRectangle: "塗りつぶした四角"
        case .ellipse: "楕円"
        case .counter: "番号"
        case .spotlight: "スポットライト"
        }
    }

    /// 既定のショートカット。設定で替えられる
    var defaultShortcut: String {
        switch self {
        case .select: "v"
        case .capture: "c"
        case .text: "t"
        case .mosaic: "m"
        case .pen: "p"
        case .highlighter: "h"
        case .arrow: "a"
        case .rectangle: "r"
        case .filledRectangle: "b"
        case .ellipse: "o"
        case .counter: "n"
        case .spotlight: "s"
        }
    }

    /// 始点と終点の 2 点で決まる図形か（そうでなければ、通った点をすべて持つ線か、1 点の目印）
    var isShape: Bool { [.arrow, .rectangle, .filledRectangle, .ellipse, .mosaic, .spotlight, .capture].contains(self) }
}

enum ToolbarEdge: String, CaseIterable, Codable {
    case top, bottom, left, right

    var isVertical: Bool { self == .left || self == .right }

    var label: String {
        switch self {
        case .top: "上"
        case .bottom: "下"
        case .left: "左"
        case .right: "右"
        }
    }
}

@MainActor
@Observable
final class ToolbarModel {
    var tool: Tool = .pen { didSet { onCaptureChange() } }
    var cursorHighlight = false
    /// 撮影ツールの出し入れと、撮り方の切り替えを知らせる。マウスを動かす前に、窓の枠や照準を片付けるため
    @ObservationIgnored var onCaptureChange: () -> Void = {}
    // 撮影ツールに入る前のツール。撮影のボタンをもう一度押すと、これに戻る
    @ObservationIgnored private var toolBeforeCapture: Tool = .pen
    /// ボタンに乗せたときの説明を出す。前面にならないアプリでは標準のツールチップが出ないので、自前の窓に出す
    @ObservationIgnored var onToolTip: (String?) -> Void = { _ in }
    /// 色と太さの帯を出しているか。ツールを選ぶと出て、描き始めると消える
    var showsOptions = false
    /// 帯に、ツールの代わりに出しているもの（カーソル強調か、クリックの効果の、色と種類）
    enum ExtraOptions { case highlight, click }
    var extraOptions: ExtraOptions?
    /// 帯が実際に見えているか。選択ツールでは、何かを選んでいる間だけ出す（選んだものに合う中身になる）
    var optionsVisible: Bool {
        if extraOptions != nil { return showsOptions }
        // スポットライトには、変えられるものがない
        guard let kind = tool == .select ? selectedKind : tool, kind != .spotlight else { return false }
        return tool == .select || showsOptions
    }
    // 撮影で、ドラッグした範囲ではなく、クリックしたウィンドウを撮るか
    var capturesWindow = false { didSet { onCaptureChange() } }
    // 描画面の状態の写し。ボタンの見た目に使う
    var canUndo = false
    var canRedo = false
    var selectedKind: Tool?
    // 選んでいるものが、つまみで引き伸ばされているか。5 段階のどの大きさでもないので、帯ではどれも点けない
    var selectedIsStretched = false
    // 選んでいるものが、塗りつぶした四角か。太さがないので、帯に太さを出さない
    var selectedIsFilled = false

    // 最後に使った手描きの線。ツールバーのペンのボタンは、これを選ぶ
    var lastFreehand: Tool = .pen

    /// 描くツールのまま、描いたものの上を押して選択に入ったときの、元のツール。何もない場所を押すと、これに戻って描く
    @ObservationIgnored private(set) var returnTool: Tool?

    /// 選択をやめたときに、次に描く設定（色・太さなど）を、選ぶ前に戻す。
    /// 選んだものの見た目を帯に映すために設定を書き換えるので、戻さないと次に描くものがその色になる
    @ObservationIgnored private var restoreStyle: (() -> Void)?

    /// 選んだものの見た目を設定に書く前に呼ぶ。続けて別のものを選んでも、最初に選ぶ前の設定を覚えておく
    func keepStyle(_ restore: @escaping () -> Void) {
        if restoreStyle == nil { restoreStyle = restore }
    }

    /// 選択が外れたとき、描くツールに替えたときに呼ぶ
    func giveBackStyle() {
        let restore = restoreStyle
        restoreStyle = nil
        restore?()
    }

    /// 描いたものの上を押したとき。選択ツールに替えるが、元のツールを覚えておく
    func selectTemporarily() {
        let from = tool
        select(.select)
        returnTool = from
    }

    /// ツールを選んで、色と太さの帯を出す
    func select(_ tool: Tool) {
        returnTool = nil
        if tool == .capture, self.tool != .capture { toolBeforeCapture = self.tool }
        self.tool = tool
        // ツールを替えたあとに戻す。選択ツールのうちに戻すと、選んでいたものまで元の色になる
        if tool != .select { giveBackStyle() }
        if Tool.freehand.contains(tool) { lastFreehand = tool }
        (showsOptions, extraOptions) = (true, nil)
    }

    /// カーソル強調かクリックの効果を、ボタンで入れた・切ったあとに呼ぶ。
    /// 入れたときは帯にその色と種類を出し、切ったらツールの帯に戻す
    func showExtraOptions(_ kind: ExtraOptions, isOn: Bool) {
        if isOn { (showsOptions, extraOptions) = (true, kind) } else if extraOptions == kind { extraOptions = nil }
    }

    /// カーソル強調かクリックの効果のボタンを押したとき、入れてあるのに帯が出ていなければ、帯を出して true を返す。
    /// このときは切らない。帯を見たいだけで切れてしまうと、入れ直すことになる
    func revealsExtraOptions(_ kind: ExtraOptions, isOn: Bool) -> Bool {
        guard isOn, !(extraOptions == kind && showsOptions) else { return false }
        (showsOptions, extraOptions) = (true, kind)
        return true
    }

    /// ツールバーのボタンから選ぶ。選択中のツールをもう一度押すと、帯を出し入れする。
    /// 撮影だけは、もう一度押すと前のツールに戻る（撮るのをやめる）
    func pick(_ tool: Tool) {
        returnTool = nil // V を自分で押したら、描くツールには戻らない
        if self.tool == tool, extraOptions == nil {
            if tool == .capture { select(toolBeforeCapture) } else { showsOptions.toggle() }
        } else {
            select(tool)
        }
    }
}

struct ToolbarView: View {
    @ObservedObject var store: SettingsStore
    let model: ToolbarModel
    let onCursorHighlight: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onClearAll: () -> Void
    let onCaptureScreen: () -> Void
    /// 矢印の両端や塗りつぶしを切り替えたとき。選んでいるものに反映する
    let onWidthStep: () -> Void
    let onClose: () -> Void

    // 影が切れないように、ガラスの外側へ取る余白。窓を置くときにもこの分を引く
    static let shadowInset: CGFloat = 10

    // 帯はツールバーより少し小さくする（ボタン 30、余白 6、角丸 12）
    private static let optionSize: CGFloat = 30
    // ツールバーのボタンの大きさ。余白は 7、角丸は 13
    static let barSize: CGFloat = 32
    // 帯の厚みと、ツールバーとのすき間。隠れている間、この分はクリックを線として扱う
    static let optionsThickness: CGFloat = optionSize + 12 + optionsGap
    private static let optionsGap: CGFloat = 8
    // 帯に並べる色。これ以外の色は設定画面で選ぶ
    private static let swatches = ["#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#007AFF", "#FFFFFF"]

    private var isVertical: Bool { store.config.toolbarEdge.isVertical }

    var body: some View {
        // 帯は画面の内側に出す。隠れている間も場所は空けておく（窓の大きさを変えると、動かした位置がずれる）
        let edge = store.config.toolbarEdge
        // 帯は、メニューのように、選んだツールのボタンの位置から始める。
        // ツールバーの終わりからはみ出すときは、終わりに揃えて止める
        let outer = isVertical
            ? AnyLayout(HStackLayout(alignment: .tool, spacing: Self.optionsGap))
            : AnyLayout(VStackLayout(alignment: .tool, spacing: Self.optionsGap))
        let (start, length) = toolPosition
        let aligned = options
            .alignmentGuide(VerticalAlignment.tool) { max(0, start + $0.height - length) }
            .alignmentGuide(HorizontalAlignment.tool) { max(0, start + $0.width - length) }
        return outer {
            if edge == .right || edge == .bottom { aligned }
            bar
                .alignmentGuide(VerticalAlignment.tool) { _ in start }
                .alignmentGuide(HorizontalAlignment.tool) { _ in start }
            if edge == .left || edge == .top { aligned }
        }
        .fixedSize()
        .padding(Self.shadowInset)
        .environment(model)
    }

    /// 選んでいるツールのボタンが始まる位置と、ツールバー全体の長さ
    private var toolPosition: (start: CGFloat, length: CGFloat) {
        // bar の並びと同じ順。nil は区切り線（1.5 + 余白 4×2）か、ツールではないボタン
        let slots: [(Tool?, CGFloat)] = [(.select, Self.barSize), (nil, 9.5), (.pen, Self.barSize), (nil, 9.5)]
            + Tool.groups.flatMap { $0.map { (Optional($0), Self.barSize) } + [(nil, 9.5)] }
            + [(nil, Self.barSize), (nil, Self.barSize), (.capture, Self.barSize), (nil, 9.5), (nil, Self.barSize), (nil, Self.barSize), (nil, Self.barSize), (nil, Self.barSize), (nil, 9.5), (nil, Self.barSize)]
        let target: Tool = model.extraOptions != nil ? .capture : Tool.freehand.contains(model.tool) ? .pen : model.tool
        // カーソル強調のボタンは撮影の 2 つ手前、クリックの効果は 1 つ手前
        let back = switch model.extraOptions {
        case .highlight: 2
        case .click: 1
        case nil: 0
        }
        let index = (slots.firstIndex { $0.0 == target } ?? 0) - back
        // 帯の最初のボタンの中心を、選んだボタンの中心に合わせる（余白 7 − 6、ボタンの差の半分 1）
        let start = 7 + slots.prefix(index).reduce(0) { $0 + $1.1 + 4 } - 6 + (Self.barSize - Self.optionSize) / 2
        return (start, 14 + slots.reduce(0) { $0 + $1.1 } + CGFloat(slots.count - 1) * 4)
    }

    private var options: some View {
        let isHighlighter = model.tool == .highlighter
        let key: WritableKeyPath<Config, String> = switch model.extraOptions {
        case .highlight: \.cursorHighlight.color
        case .click: \.cursorHighlight.clickColor
        case nil: isHighlighter ? \.highlighterColor : \.strokeColor
        }
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        // 選択ツールのときは、選んでいるものの種類に合わせたボタンを出す
        let kind = model.tool == .select ? model.selectedKind : model.tool
        return layout {
            if model.tool == .capture, model.extraOptions == nil {
                ToolButton(symbol: "rectangle.dashed", label: "ドラッグした範囲を撮る", isSelected: !model.capturesWindow, size: Self.optionSize) { model.capturesWindow = false }
                ToolButton(symbol: "macwindow", label: "クリックしたウィンドウを撮る", isSelected: model.capturesWindow, size: Self.optionSize) { model.capturesWindow = true }
                ToolButton(symbol: "display", label: "画面全体を撮る", size: Self.optionSize, action: onCaptureScreen)
            } else if kind == .mosaic, model.extraOptions == nil {
                // ぼかしに色はない。見た目と強さだけを選ぶ
                let style = store.config.mosaicStyle
                ToolButton(symbol: "drop", label: "ぼかし", isSelected: style == .blur, size: Self.optionSize) { store.config.mosaicStyle = .blur }
                ToolButton(symbol: "square.grid.3x3.fill", label: "モザイク", isSelected: style == .pixel, size: Self.optionSize) { store.config.mosaicStyle = .pixel }
                separator
                WidthSlider(value: $store.config.mosaicStrength)
                    .frame(width: isVertical ? Self.optionSize : 96, height: isVertical ? 96 : Self.optionSize)
                    .accessibilityLabel("強さ")
            } else {
            ForEach(Self.swatches, id: \.self) { hex in
                let isSelected = store.config[keyPath: key].uppercased() == hex
                Button { store.config[keyPath: key] = hex } label: {
                    Circle().fill(Color(nsColor: NSColor(hex: hex) ?? .white))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(.primary.opacity(isSelected ? 1 : 0), lineWidth: 2).padding(-4))
                        .frame(width: Self.optionSize, height: Self.optionSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("色 \(hex)")
            }
            separator
            if model.extraOptions == .highlight {
                let style = store.config.cursorHighlight.style
                ToolButton(symbol: "circle.circle", label: "輪", isSelected: style == .ring, size: Self.optionSize) { store.config.cursorHighlight.style = .ring }
                ToolButton(symbol: "circle", label: "線だけ", isSelected: style == .outline, size: Self.optionSize) { store.config.cursorHighlight.style = .outline }
                ToolButton(symbol: "circle.fill", label: "円", isSelected: style == .disc, size: Self.optionSize) { store.config.cursorHighlight.style = .disc }
                ToolButton(symbol: "laser.burst", label: "レーザー", isSelected: style == .laser, size: Self.optionSize) { store.config.cursorHighlight.style = .laser }
                ToolButton(symbol: "hand.point.up", label: "指示棒", isSelected: style == .stick, size: Self.optionSize) { store.config.cursorHighlight.style = .stick }
                separator
                sizeSteps(Config.highlightSizes, \.cursorHighlight.size, label: "大きさ")
            } else if model.extraOptions == .click {
                let effect = store.config.cursorHighlight.clickEffect
                ToolButton(symbol: "dot.circle.and.hand.point.up.left.fill", label: "波紋", isSelected: effect == .ripple, size: Self.optionSize) { store.config.cursorHighlight.clickEffect = .ripple }
                ToolButton(symbol: "sparkles", label: "はじける線", isSelected: effect == .burst, size: Self.optionSize) { store.config.cursorHighlight.clickEffect = .burst }
                separator
                sizeSteps(Config.highlightSizes, \.cursorHighlight.clickSize, label: "大きさ")
            } else {
            if Tool.freehand.contains(model.tool) {
                ForEach(Tool.freehand) { kind in
                    ToolButton(symbol: kind.symbol, label: store.config.label(for: .tool(kind)), isSelected: model.tool == kind, size: Self.optionSize) { model.select(kind) }
                }
            }
            if kind == .arrow {
                ToolButton(symbol: "arrowtriangle.backward", label: "始点に三角を付ける", isSelected: store.config.arrowStartHead, size: Self.optionSize) {
                    store.config.arrowStartHead.toggle()
                }
                ToolButton(symbol: "arrowtriangle.forward", label: "終点に三角を付ける", isSelected: store.config.arrowEndHead, size: Self.optionSize) {
                    store.config.arrowEndHead.toggle()
                }
            }
            // 塗りつぶした四角は、太さを変えても見た目が変わらないので出さない
            if kind != .filledRectangle, !(model.tool == .select && model.selectedIsFilled) {
                // ツールごとのボタンがあるときは、太さとの間を区切る
                if Tool.freehand.contains(model.tool) || kind == .arrow { separator }
                sizeSteps(Config.strokeWidths, \.strokeWidth, label: kind == .text ? "文字の大きさ" : "太さ", isText: kind == .text,
                          isCustom: model.tool == .select && model.selectedIsStretched, onPick: onWidthStep)
            }
            }
            }
        }
        .padding(6)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .opacity(model.optionsVisible ? 1 : 0)
        .allowsHitTesting(model.optionsVisible)
    }

    /// 太さや大きさを 5 段階から選ぶ丸。丸の大きさが、そのまま段階の見本になる。テキストでは、大きさの違う「A」にする
    /// `isCustom` は、選んでいるものが 5 段階のどれでもない大きさのとき。どれも点けず、押すとその段階にそろう
    private func sizeSteps(_ values: [Double], _ key: WritableKeyPath<Config, Double>, label: String, isText: Bool = false,
                           isCustom: Bool = false, onPick: @escaping () -> Void = {}) -> some View {
        ForEach(Array(values.enumerated()), id: \.offset) { index, value in
            let isSelected = store.config[keyPath: key] == value && !isCustom
            let dot = CGFloat(4 + index * 3 + max(index - 2, 0))
            let ink = isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.8))
            Button {
                store.config[keyPath: key] = value
                onPick()
            } label: {
                Group {
                    if isText {
                        Text(verbatim: "A").font(.system(size: CGFloat(10 + index * 3), weight: .semibold)).foregroundStyle(ink)
                    } else {
                        Circle().fill(ink).frame(width: dot, height: dot)
                    }
                }
                    .frame(width: Self.optionSize, height: Self.optionSize)
                    .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label) \(index + 1)")
        }
    }

    private var bar: some View {
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            ToolButton(symbol: Tool.select.symbol, label: store.config.label(for: .tool(.select)), isSelected: model.tool == .select) { model.pick(.select) }
            separator
            ToolButton(symbol: model.lastFreehand.symbol, label: store.config.label(for: .tool(model.lastFreehand)),
                       isSelected: Tool.freehand.contains(model.tool)) { model.pick(model.lastFreehand) }
            separator
            ForEach(Tool.groups, id: \.self) { group in
                ForEach(group) { tool in
                    ToolButton(symbol: tool.symbol, label: store.config.label(for: .tool(tool)), isSelected: model.tool == tool) { model.pick(tool) }
                }
                separator
            }
            // どちらも、押すたびに入れる・切る。入れたときは、帯にその色と種類を出す。
            // 入れてあって帯が出ていないときは、まず帯を出す
            ToolButton(symbol: "dot.circle.and.cursorarrow", label: store.config.label(for: .cursorHighlight), isSelected: model.cursorHighlight) {
                if model.revealsExtraOptions(.highlight, isOn: model.cursorHighlight) { return }
                onCursorHighlight()
                model.showExtraOptions(.highlight, isOn: model.cursorHighlight)
            }
            ToolButton(symbol: "hand.tap", label: store.config.label(for: .clickEffect), isSelected: store.config.cursorHighlight.clickRipple) {
                if model.revealsExtraOptions(.click, isOn: store.config.cursorHighlight.clickRipple) { return }
                store.config.cursorHighlight.clickRipple.toggle()
                model.showExtraOptions(.click, isOn: store.config.cursorHighlight.clickRipple)
            }
            ToolButton(symbol: Tool.capture.symbol, label: store.config.label(for: .tool(.capture)), isSelected: model.tool == .capture) { model.pick(.capture) }
            separator
            ToolButton(symbol: "arrow.uturn.backward", label: store.config.label(for: .undo), isEnabled: model.canUndo, action: onUndo)
            ToolButton(symbol: "arrow.uturn.forward", label: store.config.label(for: .redo), isEnabled: model.canRedo, action: onRedo)
            // 入れている間に描いたものは、数秒で消える
            ToolButton(symbol: "timer", label: store.config.label(for: .autoFade), isSelected: store.config.fadesDrawings) { store.config.fadesDrawings.toggle() }
            ToolButton(symbol: "trash", label: store.config.label(for: .clearAll), action: onClearAll)
            separator
            ToolButton(symbol: "xmark", label: "閉じる (Esc)", action: onClose)
        }
        // 外の角丸 14 − 余白 8 = ボタンの角丸 6。内と外の丸みが同心になる
        .padding(7)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private var separator: some View {
        Rectangle()
            .fill(.primary.opacity(0.6))
            .frame(width: isVertical ? 22 : 1.5, height: isVertical ? 1.5 : 22)
            .padding(4)
    }
}

private struct ToolButton: View {
    let symbol: String
    let label: String
    var isSelected = false
    var isEnabled = true
    var size: CGFloat = ToolbarView.barSize
    let action: () -> Void
    @State private var isHovered = false
    @Environment(ToolbarModel.self) private var model

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .environment(\.locale, Locale(identifier: "en"))
                .font(.system(size: (size * 0.53).rounded(), weight: .regular))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(isHovered ? 1 : 0.8)))
                .frame(width: size, height: size)
                .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(isHovered ? 0.12 : 0)),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .onHover {
            isHovered = $0
            model.onToolTip($0 ? label : nil)
        }
        .accessibilityLabel(label)
    }
}

/// 太さのスライダー。長いほうの辺に沿って動く（縦なら上が太い）。
/// SwiftUI の Slider は縦にできず、回して置くとドラッグが追従しないので自前で持つ
private struct WidthSlider: NSViewRepresentable {
    @Binding var value: Double

    func makeNSView(context: Context) -> WidthSliderView { WidthSliderView() }

    func updateNSView(_ view: WidthSliderView, context: Context) {
        view.value = value
        view.onChange = { value = $0 }
        view.needsDisplay = true
    }
}

final class WidthSliderView: NSView {
    var value = 4.0
    var onChange: (Double) -> Void = { _ in }
    private let range = 1.0...20.0
    private let knob: CGFloat = 14

    // つまみを掴んでも、ツールバーごと動かさない
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { track(event) }
    override func mouseDragged(with event: NSEvent) { track(event) }

    private var isVertical: Bool { bounds.height > bounds.width }
    private var travel: CGFloat { max((isVertical ? bounds.height : bounds.width) - knob, 1) }

    private func track(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let ratio = min(max(((isVertical ? point.y : point.x) - knob / 2) / travel, 0), 1)
        onChange((range.lowerBound + ratio * (range.upperBound - range.lowerBound)).rounded())
    }

    override func draw(_ dirtyRect: NSRect) {
        let ratio = (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound)
        let track = isVertical
            ? NSRect(x: bounds.midX - 2, y: knob / 2, width: 4, height: travel)
            : NSRect(x: knob / 2, y: bounds.midY - 2, width: travel, height: 4)
        NSColor.labelColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        let center = isVertical
            ? NSPoint(x: bounds.midX, y: knob / 2 + travel * ratio)
            : NSPoint(x: knob / 2 + travel * ratio, y: bounds.midY)
        NSColor.labelColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - knob / 2, y: center.y - knob / 2, width: knob, height: knob)).fill()
    }
}

// 帯を、選んでいるツールのボタンに揃えるための目印
private extension VerticalAlignment {
    enum Tool: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.top] }
    }
    static let tool = VerticalAlignment(Tool.self)
}

private extension HorizontalAlignment {
    enum Tool: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[HorizontalAlignment.leading] }
    }
    static let tool = HorizontalAlignment(Tool.self)
}

/// ボタンに乗せたときの説明。名前と、キーの形で囲んだショートカット
struct ToolTipView: View {
    let name: String
    let key: String?

    var body: some View {
        HStack(spacing: 8) {
            Text(name)
            if let key {
                Text(key)
                    .frame(minWidth: 10)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white)
        .padding(.leading, 8)
        .padding(.trailing, key == nil ? 8 : 5)
        .padding(.vertical, 5)
        .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
