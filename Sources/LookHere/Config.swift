import AppKit
import Carbon.HIToolbox

/// 設定ファイル（~/.config/lookhere/config.json）の中身。書かれていないキーは既定値になる
struct Config: Codable, Equatable {
    var toolbarEdge = ToolbarEdge.right
    var strokeColor = "#FF3B30"
    var strokeWidth = 4.0
    var highlighterColor = "#FFCC00"
    var cursorHighlight = CursorHighlight()
    var hotkey = "option+tab"
    /// ツールバーを出したときに選ぶツール（Tool の名前。知らない名前ならペン）
    var defaultTool = "pen"
    /// 次に描くぼかしの見た目（blur はぼかし、pixel はモザイク）と強さ
    var mosaicStyle = MosaicStyle.blur
    var mosaicStrength = 8.0
    /// 次に描く矢印の、三角を付ける端
    var arrowStartHead = false
    var arrowEndHead = true

    enum MosaicStyle: String, Codable {
        case blur, pixel
    }

    struct CursorHighlight: Codable, Equatable {
        var enabled = false
        var color = "#FFCC00"
        var size = 72.0
        var style = Style.ring
        /// クリックした場所に効果を出す。カーソル強調を出していなくても働く
        var clickRipple = false
        var clickEffect = ClickEffect.ripple
        var clickColor = "#FFCC00"
        var clickSize = 72.0

        /// 輪（縁と薄い塗り）、線（縁だけ）、円（塗りだけ）
        enum Style: String, Codable, CaseIterable {
            case ring, outline, disc
        }

        /// 波紋（広がる輪）、はじける線（放射状の線と点と十字）
        enum ClickEffect: String, Codable {
            case ripple, burst
        }

        init() {}

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = CursorHighlight()
            enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
            color = try values.decodeIfPresent(String.self, forKey: .color) ?? defaults.color
            size = Config.nearestStep(to: try values.decodeIfPresent(Double.self, forKey: .size) ?? defaults.size, in: Config.highlightSizes)
            style = try values.decodeIfPresent(Style.self, forKey: .style) ?? defaults.style
            clickRipple = try values.decodeIfPresent(Bool.self, forKey: .clickRipple) ?? defaults.clickRipple
            clickEffect = try values.decodeIfPresent(ClickEffect.self, forKey: .clickEffect) ?? defaults.clickEffect
            // 色を分ける前の設定では、効果もカーソル強調の色だった
            clickColor = try values.decodeIfPresent(String.self, forKey: .clickColor) ?? color
            clickSize = Config.nearestStep(to: try values.decodeIfPresent(Double.self, forKey: .clickSize) ?? size, in: Config.highlightSizes)
        }
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Config()
        toolbarEdge = try values.decodeIfPresent(ToolbarEdge.self, forKey: .toolbarEdge) ?? defaults.toolbarEdge
        strokeColor = try values.decodeIfPresent(String.self, forKey: .strokeColor) ?? defaults.strokeColor
        // 5 段階にない値（前のスライダーで入れた値や、手で書いた値）は、いちばん近い段階として読む
        strokeWidth = Self.nearestStep(to: try values.decodeIfPresent(Double.self, forKey: .strokeWidth) ?? defaults.strokeWidth, in: Self.strokeWidths)
        highlighterColor = try values.decodeIfPresent(String.self, forKey: .highlighterColor) ?? defaults.highlighterColor
        cursorHighlight = try values.decodeIfPresent(CursorHighlight.self, forKey: .cursorHighlight) ?? defaults.cursorHighlight
        hotkey = try values.decodeIfPresent(String.self, forKey: .hotkey) ?? defaults.hotkey
        defaultTool = try values.decodeIfPresent(String.self, forKey: .defaultTool) ?? defaults.defaultTool
        mosaicStyle = try values.decodeIfPresent(MosaicStyle.self, forKey: .mosaicStyle) ?? defaults.mosaicStyle
        mosaicStrength = try values.decodeIfPresent(Double.self, forKey: .mosaicStrength) ?? defaults.mosaicStrength
        arrowStartHead = try values.decodeIfPresent(Bool.self, forKey: .arrowStartHead) ?? defaults.arrowStartHead
        arrowEndHead = try values.decodeIfPresent(Bool.self, forKey: .arrowEndHead) ?? defaults.arrowEndHead
    }

    // 帯と設定画面で選べる 5 段階。設定の値は、必ずこのどれかにする（読み込むときに、いちばん近い段階へ寄せる）
    static let strokeWidths = [2.0, 4, 6, 10, 16]
    static let highlightSizes = [40.0, 56, 72, 96, 128]
    static func nearestStep(to value: Double, in steps: [Double]) -> Double {
        steps.min { abs($0 - value) < abs($1 - value) } ?? value
    }

    // 手で書かれた値をそのまま信用しない。使う直前に範囲へ収める
    var clampedStrokeWidth: CGFloat { min(max(strokeWidth, 1), 20) }
    var clampedMosaicStrength: CGFloat { min(max(mosaicStrength, 1), 20) }
    var clampedRingSize: CGFloat { min(max(cursorHighlight.size, 32), 200) }
    var clampedClickSize: CGFloat { min(max(cursorHighlight.clickSize, 32), 200) }
}

extension NSColor {
    /// "#RRGGBB" を読む。読めなければ nil
    convenience init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var hex: String {
        guard let rgb = usingColorSpace(.sRGB) else { return "#000000" }
        let parts = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int(($0 * 255).rounded()) }
        return String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2])
    }
}

private let hotkeyModifiers: [String: Int] = [
    "cmd": cmdKey, "command": cmdKey, "ctrl": controlKey, "control": controlKey,
    "opt": optionKey, "option": optionKey, "alt": optionKey, "shift": shiftKey,
]

private let hotkeyKeys: [String: Int] = [
    "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
    "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
    "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
    "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
    "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
    "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
    "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
    "tab": kVK_Tab, "space": kVK_Space,
]

/// "option+tab" のような書き方を Carbon のキーコードと修飾キーにする。
/// 修飾キーが1つもないものは、普段の入力を奪うので受け付けない
func parseHotkey(_ text: String) -> (keyCode: UInt32, modifiers: UInt32)? {
    let parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let keyName = parts.last, let keyCode = hotkeyKeys[keyName] else { return nil }
    let modifierNames = parts.dropLast()
    let modifiers = modifierNames.compactMap { hotkeyModifiers[$0] }
    guard !modifiers.isEmpty, modifiers.count == modifierNames.count else { return nil }
    return (UInt32(keyCode), UInt32(modifiers.reduce(0, |)))
}
