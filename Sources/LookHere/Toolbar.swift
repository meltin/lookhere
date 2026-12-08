import Carbon.HIToolbox
import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case pen, arrow, rectangle, ellipse, highlighter, fading

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .pen: "pencil"
        case .arrow: "arrow.up.right"
        case .rectangle: "square"
        case .ellipse: "circle"
        case .highlighter: "highlighter"
        case .fading: "scribble.variable"
        }
    }

    var keyCode: Int {
        switch self {
        case .pen: kVK_ANSI_P
        case .arrow: kVK_ANSI_A
        case .rectangle: kVK_ANSI_R
        case .ellipse: kVK_ANSI_O
        case .highlighter: kVK_ANSI_H
        case .fading: kVK_ANSI_F
        }
    }

    var label: String {
        switch self {
        case .pen: "ペン (P)"
        case .arrow: "矢印 (A)"
        case .rectangle: "四角 (R)"
        case .ellipse: "楕円 (O)"
        case .highlighter: "蛍光ペン (H)"
        case .fading: "自動で消える線 (F)"
        }
    }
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
    var tool: Tool = .pen
    var cursorHighlight = false
    /// 色と太さの帯を出しているか。ツールを選ぶと出て、描き始めると消える
    var showsOptions = false

    /// ツールバーのボタンから選ぶ。選択中のツールをもう一度押すと、帯を出し入れする
    func pick(_ tool: Tool) {
        showsOptions = self.tool == tool ? !showsOptions : true
        self.tool = tool
    }
}

struct ToolbarView: View {
    @ObservedObject var store: SettingsStore
    let model: ToolbarModel
    let onCursorHighlight: () -> Void
    let onClearAll: () -> Void
    let onSettings: () -> Void
    let onClose: () -> Void

    // 影が切れないように、ガラスの外側へ取る余白。窓を置くときにもこの分を引く
    static let shadowInset: CGFloat = 10

    // 帯の厚み（ボタン 36 + 余白 8×2）と、ツールバーとのすき間。隠れている間、この分はクリックを線として扱う
    static let optionsThickness: CGFloat = 52 + optionsGap
    private static let optionsGap: CGFloat = 8
    // 帯に並べる色。これ以外の色は設定画面で選ぶ
    private static let swatches = ["#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#007AFF", "#FFFFFF"]
    // 帯の長さがツールバーと揃う長さ（ツールバー 422 − 色 6 つ・区切り・見本の点・間隔）
    private static let sliderLength: CGFloat = 129

    private var isVertical: Bool { store.config.toolbarEdge.isVertical }

    var body: some View {
        // 帯は画面の内側に出す。隠れている間も場所は空けておく（窓の大きさを変えると、動かした位置がずれる）
        let edge = store.config.toolbarEdge
        let outer = isVertical ? AnyLayout(HStackLayout(spacing: Self.optionsGap)) : AnyLayout(VStackLayout(spacing: Self.optionsGap))
        outer {
            if edge == .right || edge == .bottom { options }
            bar
            if edge == .left || edge == .top { options }
        }
        .padding(Self.shadowInset)
    }

    private var options: some View {
        let isHighlighter = model.tool == .highlighter
        let key: WritableKeyPath<Config, String> = isHighlighter ? \.highlighterColor : \.strokeColor
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            ForEach(Self.swatches, id: \.self) { hex in
                let isSelected = store.config[keyPath: key].uppercased() == hex
                Button { store.config[keyPath: key] = hex } label: {
                    Circle().fill(Color(nsColor: NSColor(hex: hex) ?? .white))
                        .frame(width: 20, height: 20)
                        .overlay(Circle().strokeBorder(.primary.opacity(isSelected ? 1 : 0), lineWidth: 2).padding(-4))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("色 \(hex)")
            }
            separator
            // 縦置きでは横のスライダーを 90 度回す（上へ動かすと太くなる）
            // step を付けると目盛りの点が並ぶので、丸めは自分でする
            Slider(value: Binding(get: { store.config.strokeWidth }, set: { store.config.strokeWidth = $0.rounded() }), in: 1...20)
                .controlSize(.small)
                .frame(width: Self.sliderLength)
                .rotationEffect(.degrees(isVertical ? -90 : 0))
                .frame(width: isVertical ? 36 : Self.sliderLength, height: isVertical ? Self.sliderLength : 36)
                .accessibilityLabel("太さ")
            // 今の太さの見本
            Circle().fill(.primary)
                .frame(width: store.config.clampedStrokeWidth, height: store.config.clampedStrokeWidth)
                .frame(width: 36, height: 36)
        }
        .padding(8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .opacity(model.showsOptions ? 1 : 0)
        .allowsHitTesting(model.showsOptions)
    }

    private var bar: some View {
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            ForEach(Tool.allCases) { tool in
                ToolButton(symbol: tool.symbol, label: tool.label, isSelected: model.tool == tool) { model.pick(tool) }
            }
            separator
            ToolButton(symbol: "cursorarrow.rays", label: "カーソル強調", isSelected: model.cursorHighlight, action: onCursorHighlight)
            ToolButton(symbol: "trash", label: "全消去", action: onClearAll)
            separator
            ToolButton(symbol: "gearshape", label: "設定 (⌘,)", action: onSettings)
            ToolButton(symbol: "xmark", label: "閉じる (Esc)", action: onClose)
        }
        // 外の角丸 14 − 余白 8 = ボタンの角丸 6。内と外の丸みが同心になる
        .padding(8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var separator: some View {
        Rectangle()
            .fill(.primary.opacity(0.15))
            .frame(width: isVertical ? 18 : 1, height: isVertical ? 1 : 18)
            .padding(4)
    }
}

private struct ToolButton: View {
    let symbol: String
    let label: String
    var isSelected = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(isHovered ? 1 : 0.8)))
                .frame(width: 36, height: 36)
                .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(isHovered ? 0.12 : 0)),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
