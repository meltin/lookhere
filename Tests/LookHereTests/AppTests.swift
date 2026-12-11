import AppKit
import Carbon.HIToolbox
import Testing
@testable import LookHere

// 設定ファイルは一時フォルダーに置き、終わったら消す。本物の ~/.config には触れない
@MainActor
private func withTemporaryStore(initial: String? = nil, _ body: (SettingsStore) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "lookhere-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "config.json")
    if let initial {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(initial.utf8).write(to: url)
    }
    try await body(SettingsStore(url: url))
}

private func readConfig(_ url: URL) throws -> Config {
    try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
}

@MainActor @Test func firstLaunchWritesDefaults() async throws {
    try await withTemporaryStore { store in
        try #expect(readConfig(store.url) == Config())
    }
}

@MainActor @Test func changesMadeInTheAppAreWrittenToTheFile() async throws {
    try await withTemporaryStore { store in
        store.config.strokeWidth = 6
        store.config.toolbarEdge = .top
        try await Task.sleep(for: .milliseconds(800))
        let saved = try readConfig(store.url)
        #expect(saved.strokeWidth == 6)
        #expect(saved.toolbarEdge == .top)
    }
}

@MainActor @Test func editsToTheFileReachTheApp() async throws {
    try await withTemporaryStore { store in
        // 上書き
        try Data(#"{"strokeWidth":6}"#.utf8).write(to: store.url)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.config.strokeWidth == 6)
        // 置き換え（エディタや chezmoi の書き方）を続けて2回
        try Data(#"{"strokeWidth":10}"#.utf8).write(to: store.url, options: .atomic)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.config.strokeWidth == 10)
        // 5 段階にない値は、いちばん近い段階として読む
        try Data(#"{"strokeWidth":13}"#.utf8).write(to: store.url, options: .atomic)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.config.strokeWidth == 10)
        // 手で書いた形は、中身が同じなら書き直さない
        try await Task.sleep(for: .milliseconds(600))
        try #expect(String(contentsOf: store.url, encoding: .utf8) == #"{"strokeWidth":13}"#)
    }
}

@MainActor @Test func unreadableFileIsNeverOverwritten() async throws {
    let broken = #"{"strokeWidth": "#
    try await withTemporaryStore(initial: broken) { store in
        #expect(store.fileError != nil)
        #expect(store.config == Config())
        store.config.strokeWidth = 7
        try await Task.sleep(for: .milliseconds(800))
        try #expect(String(contentsOf: store.url, encoding: .utf8) == broken)
    }
}

@MainActor
private func makeCanvas(store: SettingsStore, model: ToolbarModel, onClose: @escaping () -> Void = {}) -> (CanvasView, NSWindow) {
    let view = CanvasView(store: store, model: model, onSettings: {}, onClose: onClose)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: .borderless, backing: .buffered, defer: true)
    window.contentView = view
    return (view, window)
}

@MainActor
private func render(_ view: NSView) throws -> NSBitmapImageRep {
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return bitmap
}

private func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
}

private func key(_ keyCode: Int, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                  context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(keyCode)))
}

@MainActor @Test func draggingWithThePenLeavesInkInTheConfiguredColor() async throws {
    try await withTemporaryStore(initial: ##"{"strokeColor":"#00FF00","strokeWidth":10}"##) { store in
        let (view, window) = makeCanvas(store: store, model: ToolbarModel())
        view.mouseDown(with: try mouse(.leftMouseDown, x: 20, y: 100))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 180, y: 100))
        view.mouseUp(with: try mouse(.leftMouseUp, x: 180, y: 100))

        let bitmap = try render(view)
        let onLine = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        let offLine = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 8))
        #expect(onLine.alphaComponent > 0.9)
        // 画面の色空間に変換されるので、緑が勝っていることだけを見る
        #expect(onLine.greenComponent > 0.9 && onLine.greenComponent > onLine.redComponent * 2)
        #expect(offLine.alphaComponent < 0.05)

        view.clearAll()
        let cleared = try render(view)
        try #expect(#require(cleared.colorAt(x: cleared.pixelsWide / 2, y: cleared.pixelsHigh / 2)).alphaComponent < 0.05)
        _ = window
    }
}

@MainActor @Test func optionsStripShowsOnPickAndHidesWhenDrawingStarts() async throws {
    try await withTemporaryStore { store in
        let model = ToolbarModel()
        let (view, window) = makeCanvas(store: store, model: model)
        model.pick(.arrow)
        #expect(model.tool == .arrow && model.showsOptions)
        model.select(.select) // 選択ツールでは、何かを選ぶまで帯を出さない
        #expect(!model.optionsVisible)
        model.select(.arrow)
        model.pick(.arrow) // 選択中のツールをもう一度押すと隠れる
        #expect(!model.showsOptions)
        view.keyDown(with: try key(kVK_ANSI_H))
        #expect(model.tool == .highlighter && model.showsOptions)
        view.begin(at: CGPoint(x: 20, y: 20))
        #expect(!model.showsOptions)
        // 画面を触ると、カーソル強調の帯はしまわれる（選択ツールでも）
        model.select(.select)
        model.showExtraOptions(.highlight, isOn: true)
        view.begin(at: CGPoint(x: 20, y: 20))
        #expect(model.extraOptions == nil && !model.optionsVisible)
        _ = window
    }
}

@MainActor @Test func undoAndRedoStepThroughStrokesAndClearAll() async throws {
    try await withTemporaryStore { store in
        let (view, window) = makeCanvas(store: store, model: ToolbarModel())
        for x in [20.0, 60.0] {
            view.begin(at: CGPoint(x: x, y: 20))
            view.drag(to: CGPoint(x: x, y: 80))
            view.end()
        }
        view.clearAll()
        #expect(view.strokes.isEmpty)
        view.undo() // 全消去も取り消せる
        #expect(view.strokes.count == 2)
        view.undo()
        #expect(view.strokes.count == 1)
        view.redo()
        #expect(view.strokes.count == 2)
        _ = window
    }
}

@MainActor @Test func selectingMovesRestylesAndDeletesAStroke() async throws {
    try await withTemporaryStore { store in
        let model = ToolbarModel()
        let (view, window) = makeCanvas(store: store, model: model)
        model.tool = .rectangle
        view.begin(at: CGPoint(x: 20, y: 20))
        view.drag(to: CGPoint(x: 80, y: 80))
        view.end()

        model.tool = .select
        view.begin(at: CGPoint(x: 150, y: 150)) // 何もない場所
        #expect(view.selected == nil)
        view.begin(at: CGPoint(x: 50, y: 50)) // 枠だけの四角の内側は、当たらない
        #expect(view.selected == nil)
        view.begin(at: CGPoint(x: 20, y: 50)) // 枠の線の上
        #expect(view.selected == 0)
        view.drag(to: CGPoint(x: 30, y: 70))
        view.end()
        #expect(view.strokes[0].points == [CGPoint(x: 30, y: 40), CGPoint(x: 90, y: 100)])

        store.config.strokeWidth = 10 // 帯で太さを変えると、選んだものに反映される
        #expect(view.strokes[0].width == 10)
        view.undo()
        #expect(view.strokes[0].width == 4)
        view.undo() // 動かす前に戻る
        #expect(view.strokes[0].points == [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 80)])

        view.begin(at: CGPoint(x: 50, y: 20))
        view.end()
        // カーソルは、選んだものの上では手、つまみの上では大きさを変える形、何もない場所では矢印
        #expect(view.cursor(at: CGPoint(x: 50, y: 20)) == .openHand)
        #expect(view.cursor(at: CGPoint(x: 80, y: 80)) == .frameResize(position: .topRight, directions: .all))
        #expect(view.cursor(at: CGPoint(x: 150, y: 150)) == .arrow)
        // 右上のつまみを引くと、左下の角を軸に大きくなる
        view.begin(at: CGPoint(x: 80, y: 80))
        view.drag(to: CGPoint(x: 140, y: 110))
        view.end()
        #expect(view.strokes[0].points == [CGPoint(x: 20, y: 20), CGPoint(x: 140, y: 110)])
        // Shift を押している間は、縦横の比（4:3）を保つ。対角線の上まで引けば、ちょうど 2 倍
        view.begin(at: CGPoint(x: 140, y: 110))
        view.drag(to: CGPoint(x: 260, y: 200), constrained: true)
        #expect(view.strokes[0].points == [CGPoint(x: 20, y: 20), CGPoint(x: 260, y: 200)])
        // 対角線から外れても、急に大きくならない（縦に 30 動いただけなら、1.12 倍）
        view.drag(to: CGPoint(x: 140, y: 140), constrained: true)
        #expect(abs(view.strokes[0].points[1].x - 154.4) < 0.01 && abs(view.strokes[0].points[1].y - 120.8) < 0.01)
        // 反対の角を越えると、いったん点まで縮んでから、裏返って大きくなる
        view.drag(to: CGPoint(x: 20, y: 20), constrained: true)
        #expect(view.strokes[0].points == [CGPoint(x: 20, y: 20), CGPoint(x: 20, y: 20)])
        view.drag(to: CGPoint(x: 260, y: 200), constrained: true)
        view.end()
        // 引いている途中で Shift を押したら、押した時点の比を保つ。押した瞬間には何も動かない
        view.begin(at: CGPoint(x: 260, y: 200))
        view.drag(to: CGPoint(x: 500, y: 200)) // 横だけ 2 倍。480 × 180
        view.drag(to: CGPoint(x: 500, y: 200), constrained: true)
        #expect(view.strokes[0].points == [CGPoint(x: 20, y: 20), CGPoint(x: 500, y: 200)])
        view.drag(to: CGPoint(x: 260, y: 110), constrained: true) // その比（8:3）の対角線の上を、半分まで戻す
        #expect(view.strokes[0].points == [CGPoint(x: 20, y: 20), CGPoint(x: 260, y: 110)])
        view.end()
        // つまみの端を掴んでも、掴んだ瞬間には跳ねない
        view.begin(at: CGPoint(x: 264, y: 113))
        view.drag(to: CGPoint(x: 265, y: 113))
        #expect(view.strokes[0].points == [CGPoint(x: 20, y: 20), CGPoint(x: 261, y: 110)])
        view.end()
        view.keyDown(with: try key(kVK_Delete))
        #expect(view.strokes.isEmpty)
        _ = window
    }
}

@Test func distanceToPolylineUsesTheNearestSegment() {
    let line = [CGPoint.zero, CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10)]
    #expect(distance(from: CGPoint(x: 5, y: 3), toPolyline: line) == 3)
    #expect(distance(from: CGPoint(x: 14, y: 13), toPolyline: line) == 5)
}

@MainActor @Test func singleKeysSwitchToolsAndEscapeCloses() async throws {
    try await withTemporaryStore { store in
        let model = ToolbarModel()
        var closed = 0
        let (view, window) = makeCanvas(store: store, model: model, onClose: { closed += 1 })
        for tool in Tool.allCases {
            view.keyDown(with: try key(try #require(hotkeyKeys[tool.defaultShortcut])))
            #expect(model.tool == tool)
        }
        view.keyDown(with: try key(kVK_ANSI_P))
        view.keyDown(with: try key(kVK_ANSI_A, modifiers: .command)) // ⌘A では切り替えない
        #expect(model.tool == .pen)
        // 設定で替えたキーが効き、元のキーは効かなくなる。修飾キーまで同じときだけ当たる
        store.config.shortcuts = ["arrow": "option+a", "clickEffect": "k"]
        view.keyDown(with: try key(kVK_ANSI_A))
        #expect(model.tool == .pen)
        view.keyDown(with: try key(kVK_ANSI_A, modifiers: .option))
        #expect(model.tool == .arrow)
        // キーで入れると帯が出て、切るとツールの帯に戻る（ボタンと同じ）
        view.keyDown(with: try key(kVK_ANSI_K))
        #expect(store.config.cursorHighlight.clickRipple && model.extraOptions == .click)
        view.keyDown(with: try key(kVK_ANSI_K))
        #expect(!store.config.cursorHighlight.clickRipple && model.extraOptions == nil)
        // ⌘ 付きは performKeyEquivalent に来る。替えたあとの ⌘Z は、もう取り消しではない
        #expect(view.performKeyEquivalent(with: try key(kVK_ANSI_Z, modifiers: .command)))
        store.config.shortcuts["undo"] = "ctrl+u"
        #expect(!view.performKeyEquivalent(with: try key(kVK_ANSI_Z, modifiers: .command)))
        #expect(view.performKeyEquivalent(with: try key(kVK_ANSI_U, modifiers: .control)))
        view.keyDown(with: try key(kVK_Escape))
        #expect(closed == 1)
        _ = window
    }
}

@MainActor @Test func returnBreaksTheLineWhileTypingText() async throws {
    let store = SettingsStore(url: FileManager.default.temporaryDirectory.appending(path: "lh-\(UUID().uuidString)/config.json"))
    let model = ToolbarModel()
    model.select(.text)
    let (view, window) = makeCanvas(store: store, model: model)
    view.begin(at: CGPoint(x: 20, y: 150))
    let editor = try #require(window.firstResponder as? NSTextView)
    editor.insertText("a", replacementRange: editor.selectedRange())
    // 変換中の文字でも、入力欄が文字に合わせて伸びる
    let field = try #require(view.subviews.compactMap { $0 as? NSTextField }.first)
    let narrow = field.frame.width
    editor.setMarkedText("わたしのじっきかくにん", selectedRange: NSRange(location: 11, length: 0), replacementRange: editor.selectedRange())
    try await Task.sleep(for: .milliseconds(50))
    #expect(field.frame.width > narrow * 3)
    editor.insertText("", replacementRange: editor.markedRange()) // 変換をやめる
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    editor.insertText("b", replacementRange: editor.selectedRange())
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:))) // Esc で確定
    #expect(view.strokes.map(\.text) == ["a\nb"])
}

@MainActor @Test func mosaicKeepsItsOwnLookUntilSelected() async throws {
    let store = SettingsStore(url: FileManager.default.temporaryDirectory.appending(path: "lh-\(UUID().uuidString)/config.json"))
    let model = ToolbarModel()
    let (view, window) = makeCanvas(store: store, model: model)
    model.select(.mosaic)
    view.begin(at: CGPoint(x: 20, y: 20))
    view.drag(to: CGPoint(x: 80, y: 80), constrained: false)
    view.end()
    // 帯で次のぼかしの見た目を変えても、描いてあるものは変わらない
    store.config.mosaicStyle = .pixel
    #expect(view.strokes.map(\.mosaic.style) == [.blur])
    // 選ぶと帯に今の見た目が映り、変えるとそのぼかしだけが変わる
    model.select(.select)
    view.begin(at: CGPoint(x: 50, y: 50))
    view.end()
    #expect(store.config.mosaicStyle == .blur)
    store.config.mosaicStrength = 15
    #expect(view.strokes.map(\.mosaic.strength) == [15])
    _ = window
}

@MainActor @Test func textAndCounterResizeFromTheirCorners() async throws {
    let store = SettingsStore(url: FileManager.default.temporaryDirectory.appending(path: "lh-\(UUID().uuidString)/config.json"))
    let model = ToolbarModel()
    let (view, window) = makeCanvas(store: store, model: model)
    model.select(.counter)
    view.begin(at: CGPoint(x: 100, y: 100))
    view.end()
    let before = view.strokes[0].width // 太さ 4 の番号は、半径 9 の丸
    model.select(.select)
    view.begin(at: CGPoint(x: 100, y: 100))
    view.end()
    // 右上のつまみを外へ引くと大きくなり、左下の角は動かない
    view.begin(at: CGPoint(x: 109, y: 109))
    view.drag(to: CGPoint(x: 127, y: 127))
    view.end()
    let after = view.strokes[0]
    #expect(after.scale > 1.5)
    #expect(abs(after.points[0].x - 9 * after.scale - 91) < 0.01)
    // 引き伸ばしても太さは段階のまま。次に描く設定にも、段階にない値は入らない
    #expect(after.width == before && store.config.strokeWidth == before)
    // 限りなく大きくでき、色を変えても大きさは保たれる
    view.begin(at: CGPoint(x: after.points[0].x + 9 * after.scale, y: after.points[0].y + 9 * after.scale))
    view.drag(to: CGPoint(x: 400, y: 400))
    view.end()
    let large = view.strokes[0].scale
    #expect(large > 5 && model.selectedIsStretched) // 帯では、どの段階も点かない
    store.config.strokeColor = "#34C759"
    #expect(view.strokes[0].scale == large && view.strokes[0].color.hex == "#34C759")
    // 今と同じ段階を押しても、引き伸ばした分は戻る
    view.resetScaleOfSelected()
    #expect(view.strokes[0].scale == 1 && view.strokes[0].width == before && !model.selectedIsStretched)
    view.undo() // 色と大きさは、続けて変えたので 1 回で戻る
    #expect(view.strokes[0].scale == large && view.strokes[0].color.hex != "#34C759")
    // 別の段階を選ぶと、引き伸ばした分は戻って、その段階の大きさにそろう
    view.begin(at: view.strokes[0].points[0])
    view.end()
    store.config.strokeWidth = 10
    #expect(view.strokes[0].scale == 1 && view.strokes[0].width == 10)
    view.undo()
    #expect(view.strokes[0].scale == large && view.strokes[0].width == before)
    view.undo()
    view.undo()
    #expect(view.strokes[0].scale == 1 && view.strokes[0].width == before)
    _ = window
}

@MainActor @Test func turningAnExtraOnShowsItsStripAndOffReturnsToTheTool() {
    let model = ToolbarModel()
    model.pick(.arrow)
    model.showExtraOptions(.highlight, isOn: true)
    #expect(model.extraOptions == .highlight && model.optionsVisible)
    model.showExtraOptions(.click, isOn: true)
    #expect(model.extraOptions == .click)
    // 帯に出していないほうを切っても、帯は変わらない
    model.showExtraOptions(.highlight, isOn: false)
    #expect(model.extraOptions == .click)
    model.showExtraOptions(.click, isOn: false)
    #expect(model.extraOptions == nil && model.optionsVisible)
    // 入れてあるのに帯が出ていなければ、ボタンは帯を出すだけ。出ていれば、切るほうへ進む
    #expect(model.revealsExtraOptions(.click, isOn: true) && model.extraOptions == .click)
    #expect(!model.revealsExtraOptions(.click, isOn: true))
    model.showsOptions = false
    #expect(model.revealsExtraOptions(.click, isOn: true) && model.optionsVisible)
    #expect(!model.revealsExtraOptions(.highlight, isOn: false))
}

@MainActor @Test func pickingCaptureAgainReturnsToThePreviousTool() {
    let model = ToolbarModel()
    var changes = 0
    model.onCaptureChange = { changes += 1 }
    model.pick(.arrow)
    model.pick(.capture)
    #expect(model.tool == .capture)
    // 撮り方を切り替えたら、すぐ知らせる（窓の枠を片付けるため）
    let before = changes
    model.capturesWindow = true
    #expect(changes == before + 1)
    model.pick(.capture)
    #expect(model.tool == .arrow && model.showsOptions)
}

@MainActor @Test func draggingJustOutsideACornerRotatesTheSelection() async throws {
    try await withTemporaryStore { store in
        let model = ToolbarModel()
        let (view, window) = makeCanvas(store: store, model: model)
        // 横長の塗りつぶした四角（横 40〜160、縦 90〜110）
        model.select(.filledRectangle)
        view.begin(at: CGPoint(x: 40, y: 90))
        view.drag(to: CGPoint(x: 160, y: 110))
        view.end()
        model.select(.select)
        view.begin(at: CGPoint(x: 100, y: 100))
        view.end()
        // 右上の角（160, 110）の少し外側を掴み、中心のまわりを時計回りに 4 分の 1 回す。縦長になる
        #expect(view.cursor(at: CGPoint(x: 160, y: 110)) != view.cursor(at: CGPoint(x: 172, y: 122)))
        view.begin(at: CGPoint(x: 172, y: 122))
        view.drag(to: CGPoint(x: 122, y: 28))
        view.end()
        func alpha(of bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> CGFloat {
            try #require(bitmap.colorAt(x: bitmap.pixelsWide * x / 200, y: bitmap.pixelsHigh * y / 200)).alphaComponent
        }
        let turned = try render(view)
        #expect(try alpha(of: turned, x: 100, y: 50) > 0.9)
        #expect(try alpha(of: turned, x: 150, y: 100) < 0.1)
        // 回したあとも、見えている場所で選べる。元の場所では選べない
        view.begin(at: CGPoint(x: 150, y: 100))
        view.end()
        #expect(model.selectedKind == nil)
        view.begin(at: CGPoint(x: 100, y: 150))
        view.end()
        #expect(model.selectedKind == .rectangle)
        view.undo()
        #expect(try alpha(of: try render(view), x: 150, y: 100) > 0.9)
        _ = window
    }
}

@MainActor @Test func drawingToolsGrabWhatIsUnderTheCursorAndReturnOnAnEmptyClick() async throws {
    try await withTemporaryStore { store in
        let model = ToolbarModel()
        let (view, window) = makeCanvas(store: store, model: model)
        model.select(.rectangle)
        view.begin(at: CGPoint(x: 40, y: 40))
        view.drag(to: CGPoint(x: 120, y: 120))
        view.end()
        // ペンは掴まない。線の上からでも描ける
        model.select(.pen)
        #expect(view.cursor(at: CGPoint(x: 40, y: 80)) == .crosshair)
        view.begin(at: CGPoint(x: 40, y: 80))
        view.drag(to: CGPoint(x: 45, y: 85))
        view.end()
        #expect(model.tool == .pen && view.strokes.count == 2)
        view.undo()
        // 矢印のまま、枠の線の上を押すと、選んで動かせる
        model.select(.arrow)
        store.config.strokeColor = "#0000FF"
        #expect(view.cursor(at: CGPoint(x: 40, y: 80)) == .openHand && view.cursor(at: CGPoint(x: 80, y: 80)) == .crosshair)
        view.begin(at: CGPoint(x: 40, y: 80))
        view.drag(to: CGPoint(x: 50, y: 80))
        view.end()
        #expect(model.tool == .select && view.selected == 0 && view.strokes[0].points.first == CGPoint(x: 50, y: 40))
        #expect(view.cursor(at: CGPoint(x: 180, y: 180)) == .crosshair) // 何もない場所は、次に描く矢印のカーソル
        // 何もない場所（枠の内側も）を押すと、矢印に戻って、そのまま描く
        view.begin(at: CGPoint(x: 90, y: 80))
        view.drag(to: CGPoint(x: 100, y: 90))
        view.end()
        #expect(model.tool == .arrow && view.selected == nil && view.strokes.map(\.tool) == [.rectangle, .arrow])
        // 掴んでいる間は帯に四角の色が出るが、次に描くものには引き継がない。掴んでいた四角の色も変わらない
        #expect(store.config.strokeColor == "#0000FF" && view.strokes[1].color.hex == "#0000FF" && view.strokes[0].color.hex != "#0000FF")
        // 掴んだあとに V を自分で押したとき、V を自分で選んだときは、何もない場所を押してもツールは変わらない
        view.begin(at: CGPoint(x: 50, y: 80))
        view.end()
        model.pick(.select)
        view.begin(at: CGPoint(x: 180, y: 180))
        view.end()
        #expect(model.tool == .select && view.strokes.count == 2 && view.cursor(at: CGPoint(x: 180, y: 180)) == .arrow)
        model.select(.select)
        view.begin(at: CGPoint(x: 180, y: 180))
        view.end()
        #expect(model.tool == .select && view.strokes.count == 2)
        // V で選んだときも、帯にはそのものの色が出るが、選択が外れたら、選ぶ前の設定に戻る
        view.begin(at: CGPoint(x: 50, y: 80))
        view.end()
        #expect(view.selected == 0 && store.config.strokeColor != "#0000FF")
        view.begin(at: CGPoint(x: 180, y: 180))
        view.end()
        #expect(view.selected == nil && store.config.strokeColor == "#0000FF")
        view.begin(at: CGPoint(x: 50, y: 80))
        view.end()
        model.pick(.arrow)
        #expect(store.config.strokeColor == "#0000FF" && view.strokes[0].color.hex != "#0000FF")
        _ = window
    }
}

@MainActor @Test func pressingTheCaptureKeyAgainReturnsToThePreviousTool() async throws {
    try await withTemporaryStore { store in
        let model = ToolbarModel()
        let (view, window) = makeCanvas(store: store, model: model)
        model.select(.arrow)
        view.keyDown(with: try key(kVK_ANSI_C))
        #expect(model.tool == .capture)
        view.keyDown(with: try key(kVK_ANSI_C))
        #expect(model.tool == .arrow)
        _ = window
    }
}

@MainActor @Test func autoFadeIsDecidedWhenDrawnAndSkipsMosaic() async throws {
    let store = SettingsStore(url: FileManager.default.temporaryDirectory.appending(path: "lh-\(UUID().uuidString)/config.json"))
    let model = ToolbarModel()
    let (view, window) = makeCanvas(store: store, model: model)
    // 重ねて描くと、描く代わりに下のものを掴むので、場所をずらす
    func draw(_ tool: Tool, at x: CGFloat) {
        model.select(tool)
        view.begin(at: CGPoint(x: x, y: 20))
        view.drag(to: CGPoint(x: x + 30, y: 80), constrained: false)
        view.end()
    }
    draw(.pen, at: 10)
    // F で入れると、そのあと描いたものだけが消える。ぼかしは消さない
    view.keyDown(with: try key(kVK_ANSI_F))
    #expect(store.config.fadesDrawings)
    draw(.arrow, at: 70)
    draw(.mosaic, at: 130)
    // 切っても、もう描いたものは変わらない
    store.config.fadesDrawings = false
    #expect(view.strokes.map(\.fades) == [false, true, false])
    _ = window
}
