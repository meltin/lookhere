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
    /// 描いたものを、数秒で自動で消す。入れている間に描いたものだけが消える
    var fadesDrawings = false
    /// 描き終えてから、消え始めるまでの秒数
    var fadeSeconds = 3.0
    /// 既定から替えたショートカット。操作の名前（Command.id）→ "p" や "cmd+shift+z"。空の文字は、割り当てなし
    var shortcuts: [String: String] = [:]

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

        /// 輪（縁と薄い塗り）、線（縁だけ）、円（塗りだけ）、レーザー（光る小さな点）、指示棒（画面の下から伸びる、手の付いた棒）
        enum Style: String, Codable, CaseIterable {
            case ring, outline, disc, laser, stick

            var label: String {
                switch self {
                case .ring: "輪"
                case .outline: "線だけ"
                case .disc: "円"
                case .laser: "レーザー"
                case .stick: "指示棒"
                }
            }

            /// ツールバーの帯と設定の画面で、同じ絵を見せる
            var symbol: String {
                switch self {
                case .ring: "circle.circle"
                case .outline: "circle"
                case .disc: "circle.fill"
                case .laser: "laser.burst"
                case .stick: "hand.point.up"
                }
            }
        }

        /// 波紋（広がる輪）、はじける線（放射状の線と点と十字）
        enum ClickEffect: String, Codable, CaseIterable {
            case ripple, burst

            var label: String {
                switch self {
                case .ripple: "波紋"
                case .burst: "はじける線"
                }
            }

            var symbol: String {
                switch self {
                case .ripple: "dot.circle.and.hand.point.up.left.fill"
                case .burst: "sparkles"
                }
            }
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
        fadesDrawings = try values.decodeIfPresent(Bool.self, forKey: .fadesDrawings) ?? defaults.fadesDrawings
        fadeSeconds = try values.decodeIfPresent(Double.self, forKey: .fadeSeconds) ?? defaults.fadeSeconds
        shortcuts = try values.decodeIfPresent([String: String].self, forKey: .shortcuts) ?? defaults.shortcuts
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
    var clampedFadeSeconds: Double { min(max(fadeSeconds, 0.5), 60) }
    var clampedRingSize: CGFloat { min(max(cursorHighlight.size, 32), 200) }
    var clampedClickSize: CGFloat { min(max(cursorHighlight.clickSize, 32), 200) }
}

/// ツールバーを出している間に、ショートカットで呼べる操作
enum Command: Hashable {
    case tool(Tool), cursorHighlight, clickEffect, undo, redo, autoFade, clearAll

    static let all: [Command] = Tool.allCases.map(Command.tool) + [.cursorHighlight, .clickEffect, .undo, .redo, .autoFade, .clearAll]

    /// 設定ファイルでの名前
    var id: String {
        switch self {
        case .tool(let tool): tool.rawValue
        case .cursorHighlight: "cursorHighlight"
        case .clickEffect: "clickEffect"
        case .undo: "undo"
        case .redo: "redo"
        case .autoFade: "autoFade"
        case .clearAll: "clearAll"
        }
    }

    var name: String {
        switch self {
        case .tool(let tool): tool.name
        case .cursorHighlight: "カーソル強調"
        case .clickEffect: "クリックの効果"
        case .undo: "取り消す"
        case .redo: "やり直す"
        case .autoFade: "描いたものを自動で消す"
        case .clearAll: "全消去"
        }
    }

    var defaultShortcut: String {
        switch self {
        case .tool(let tool): tool.defaultShortcut
        case .undo: "cmd+z"
        case .redo: "shift+cmd+z"
        case .autoFade: "f"
        case .cursorHighlight, .clickEffect, .clearAll: ""
        }
    }
}

extension Config {
    /// 設定の画面で「出し入れ」を指す名前。これだけは、ほかのアプリを使っている間も効く
    static let toggleID = "toggle"

    /// いま効いているショートカット。なければ空の文字。読めない書き方は既定に戻す
    func shortcut(for command: Command) -> String {
        guard let written = shortcuts[command.id] else { return command.defaultShortcut }
        return written.isEmpty ? "" : normalizedShortcut(written) ?? command.defaultShortcut
    }

    /// 押されたキーに当たる操作。手で書いた設定で重なっていたら、並びの先にあるほう
    func command(for shortcut: String) -> Command? {
        Command.all.first { self.shortcut(for: $0) == shortcut }
    }

    /// ボタンに乗せたときの説明。「ペン (P)」
    func label(for command: Command) -> String {
        let keys = shortcutSymbols(shortcut(for: command)).joined()
        return keys.isEmpty ? command.name : "\(command.name) (\(keys))"
    }

    /// そのショートカットを割り当てられない理由。割り当てられるなら nil
    func problem(assigning shortcut: String, to id: String) -> String? {
        let keys = shortcutSymbols(shortcut).joined()
        if ["cmd+q", "cmd+w"].contains(shortcut) { return "\(keys) は LookHere が使っています。" }
        // Shift だけでは、ほかのアプリで大文字を打てなくなる
        if id == Self.toggleID, !["ctrl+", "option+", "cmd+"].contains(where: shortcut.contains) { return "出し入れには、⌃ ⌥ ⌘ のどれかを付けます。" }
        if id != Self.toggleID, normalizedShortcut(hotkey) == shortcut { return "\(keys) は「出し入れ」に使っています。" }
        if let other = Command.all.first(where: { $0.id != id && self.shortcut(for: $0) == shortcut }) {
            return "\(keys) は「\(other.name)」に使っています。"
        }
        return nil
    }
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

let hotkeyKeys: [String: Int] = [
    "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
    "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
    "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
    "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
    "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
    "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
    "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
    "tab": kVK_Tab, "space": kVK_Space,
]

private let shortcutModifiers: [(name: String, flag: NSEvent.ModifierFlags, carbon: Int, symbol: String)] = [
    ("ctrl", .control, controlKey, "⌃"), ("option", .option, optionKey, "⌥"), ("shift", .shift, shiftKey, "⇧"), ("cmd", .command, cmdKey, "⌘"),
]

/// 押されたキーを "shift+cmd+z" の形にする。修飾キーの並びは決まっているので、文字のまま比べられる。
/// 書き表せないキー（矢印、記号、F キー）は nil
func shortcutText(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> String? {
    guard let key = hotkeyKeys.first(where: { $0.value == keyCode })?.key else { return nil }
    return (shortcutModifiers.filter { modifiers.contains($0.flag) }.map(\.name) + [key]).joined(separator: "+")
}

/// 手で書かれたショートカットを、shortcutText と同じ形にそろえる。修飾キーはなくてもよい。読めなければ nil
func normalizedShortcut(_ text: String) -> String? {
    let parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let keyName = parts.last, let keyCode = hotkeyKeys[keyName] else { return nil }
    let carbon = parts.dropLast().compactMap { hotkeyModifiers[$0] }
    guard carbon.count == parts.count - 1 else { return nil }
    let bits = carbon.reduce(0, |)
    let flags = shortcutModifiers.filter { bits & $0.carbon != 0 }.reduce(into: NSEvent.ModifierFlags()) { $0.insert($1.flag) }
    return shortcutText(keyCode: keyCode, modifiers: flags)
}

/// 画面に出す形。"shift+cmd+z" → ["⇧", "⌘", "Z"]
func shortcutSymbols(_ shortcut: String) -> [String] {
    shortcut.split(separator: "+").map { part in
        shortcutModifiers.first { $0.name == part }?.symbol ?? ["tab": "⇥", "space": "Space"][String(part)] ?? part.uppercased()
    }
}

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
