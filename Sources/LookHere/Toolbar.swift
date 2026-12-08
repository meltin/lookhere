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

    private var isVertical: Bool { store.config.toolbarEdge.isVertical }

    var body: some View {
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            ForEach(Tool.allCases) { tool in
                ToolButton(symbol: tool.symbol, label: tool.label, isSelected: model.tool == tool) { model.tool = tool }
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
        .padding(Self.shadowInset)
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
