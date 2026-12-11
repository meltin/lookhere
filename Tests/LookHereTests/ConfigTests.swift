import AppKit
import Carbon.HIToolbox
import Testing
@testable import LookHere

@Test func missingKeysFallBackToDefaults() throws {
    let config = try JSONDecoder().decode(Config.self, from: Data(#"{"toolbarEdge":"top","strokeWidth":5,"cursorHighlight":{"size":100}}"#.utf8))
    #expect(config.toolbarEdge == .top)
    // 5 段階にない値は、いちばん近い段階として読む
    #expect(config.cursorHighlight.size == 96 && config.strokeWidth == 4)
    #expect(config.cursorHighlight.enabled == Config().cursorHighlight.enabled)
    #expect(!config.arrowStartHead && config.arrowEndHead)
    #expect(config.cursorHighlight.style == .ring && !config.cursorHighlight.clickRipple && config.cursorHighlight.clickEffect == .ripple)
    #expect(config.strokeColor == Config().strokeColor)
    // 効果の色がない設定では、カーソル強調の色を引き継ぐ
    let old = try JSONDecoder().decode(Config.self, from: Data(##"{"cursorHighlight":{"color":"#FF0000","size":96}}"##.utf8))
    #expect(old.cursorHighlight.clickColor == "#FF0000" && old.cursorHighlight.clickSize == 96)
    // 既定の太さと大きさは、5 段階のどれか
    #expect(Config.strokeWidths.contains(Config().strokeWidth) && Config.highlightSizes.contains(Config().cursorHighlight.size))
}

@Test func configRoundTripsThroughJSON() throws {
    var config = Config()
    config.hotkey = "ctrl+shift+d"
    config.strokeWidth = 10
    config.cursorHighlight.style = .disc
    config.defaultTool = "select"
    config.mosaicStyle = .pixel
    config.mosaicStrength = 12
    config.fadesDrawings = true
    config.fadeSeconds = 10
    config.cursorHighlight.clickRipple = true
    config.cursorHighlight.clickEffect = .burst
    config.cursorHighlight.clickColor = "#00FF00"
    config.cursorHighlight.clickSize = 128
    #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config)) == config)
}

@Test func outOfRangeValuesAreClamped() {
    var config = Config()
    config.strokeWidth = 9999
    config.cursorHighlight.size = -5
    #expect(config.clampedStrokeWidth == 20)
    #expect(config.clampedRingSize == 32)
    config.fadeSeconds = 0
    #expect(config.clampedFadeSeconds == 0.5)
    config.fadeSeconds = 7.5
    #expect(config.clampedFadeSeconds == 7.5)
}

@Test func hexColorsRoundTripAndRejectGarbage() {
    #expect(NSColor(hex: "#FF3B30")?.hex == "#FF3B30")
    #expect(NSColor(hex: "00ff00")?.hex == "#00FF00")
    #expect(NSColor(hex: "red") == nil)
    #expect(NSColor(hex: "#12345") == nil)
}

@Test func shortcutsFallBackToDefaultsAndRefuseConflicts() throws {
    // 押したキーと、手で書いたものが、同じ形になる
    #expect(shortcutText(keyCode: kVK_ANSI_Z, modifiers: [.command, .shift]) == "shift+cmd+z")
    #expect(normalizedShortcut("Cmd + Shift + Z") == "shift+cmd+z" && normalizedShortcut("P") == "p")
    #expect(shortcutText(keyCode: kVK_LeftArrow, modifiers: []) == nil && normalizedShortcut("hyper+p") == nil)
    #expect(shortcutSymbols("shift+cmd+z") == ["⇧", "⌘", "Z"] && shortcutSymbols("option+tab") == ["⌥", "⇥"])

    // 前の版の設定（shortcuts がない）は、既定のキーで読める
    var config = try JSONDecoder().decode(Config.self, from: Data(#"{"hotkey":"option+tab"}"#.utf8))
    #expect(config.command(for: "p") == .tool(.pen) && config.command(for: "cmd+z") == .undo)
    #expect(config.label(for: .tool(.pen)) == "ペン (P)" && config.label(for: .clearAll) == "全消去")

    // 替える、外す、読めない書き方は既定に戻す
    config.shortcuts = ["pen": "option+1", "arrow": "", "undo": "???"]
    #expect(config.command(for: "option+1") == .tool(.pen) && config.command(for: "p") == nil)
    #expect(config.command(for: "a") == nil && config.label(for: .tool(.arrow)) == "矢印")
    #expect(config.command(for: "cmd+z") == .undo)

    // 使っているキー、出し入れのキー、閉じるキーは割り当てない。出し入れには修飾キーが要る
    #expect(config.problem(assigning: "h", to: "pen") != nil && config.problem(assigning: "option+1", to: "pen") == nil)
    #expect(config.problem(assigning: "option+tab", to: "pen") != nil && config.problem(assigning: "cmd+w", to: "pen") != nil)
    #expect(config.problem(assigning: "d", to: Config.toggleID) != nil && config.problem(assigning: "ctrl+d", to: Config.toggleID) == nil)
    #expect(config.problem(assigning: "shift+d", to: Config.toggleID) != nil)
    #expect(config.problem(assigning: "p", to: "arrow") == nil)
}

@Test func hotkeyParsing() {
    let optionTab = parseHotkey("option+tab")
    #expect(optionTab?.keyCode == UInt32(kVK_Tab))
    #expect(optionTab?.modifiers == UInt32(optionKey))
    #expect(parseHotkey("Ctrl + Shift + D")?.modifiers == UInt32(controlKey | shiftKey))
    #expect(parseHotkey("tab") == nil) // 修飾キーなしは受け付けない
    #expect(parseHotkey("hyper+tab") == nil)
    #expect(parseHotkey("option+") == nil)
    #expect(parseHotkey("") == nil)
}
