import AppKit
import Carbon.HIToolbox
import Testing
@testable import LookHere

@Test func missingKeysFallBackToDefaults() throws {
    let config = try JSONDecoder().decode(Config.self, from: Data(#"{"toolbarEdge":"top","cursorHighlight":{"size":100}}"#.utf8))
    #expect(config.toolbarEdge == .top)
    #expect(config.cursorHighlight.size == 100)
    #expect(config.cursorHighlight.enabled == Config().cursorHighlight.enabled)
    #expect(config.cursorHighlight.style == .ring && !config.cursorHighlight.clickRipple && config.cursorHighlight.clickEffect == .ripple)
    #expect(config.strokeColor == Config().strokeColor)
    // 効果の色がない設定では、カーソル強調の色を引き継ぐ
    let old = try JSONDecoder().decode(Config.self, from: Data(##"{"cursorHighlight":{"color":"#FF0000","size":96}}"##.utf8))
    #expect(old.cursorHighlight.clickColor == "#FF0000" && old.cursorHighlight.clickSize == 96)
    // 5 つのどれでもない値は、いちばん近い段階として見せる
    #expect(Config.nearestStep(to: 7.3, in: Config.strokeWidths) == 6 && Config.nearestStep(to: 200, in: Config.highlightSizes) == 128)
    // 既定の太さと大きさは、5 段階のどれか
    #expect(Config.strokeWidths.contains(Config().strokeWidth) && Config.highlightSizes.contains(Config().cursorHighlight.size))
}

@Test func configRoundTripsThroughJSON() throws {
    var config = Config()
    config.hotkey = "ctrl+shift+d"
    config.strokeWidth = 9
    config.cursorHighlight.style = .disc
    config.defaultTool = "select"
    config.mosaicStyle = .pixel
    config.mosaicStrength = 12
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
}

@Test func hexColorsRoundTripAndRejectGarbage() {
    #expect(NSColor(hex: "#FF3B30")?.hex == "#FF3B30")
    #expect(NSColor(hex: "00ff00")?.hex == "#00FF00")
    #expect(NSColor(hex: "red") == nil)
    #expect(NSColor(hex: "#12345") == nil)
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
