import AppKit
import Carbon.HIToolbox
import Combine
import CoreImage
import ScreenCaptureKit
import SwiftUI

// 前面にいないアプリは、そのままではカーソルの形を変えられない。macOS の非公開の設定で、裏からでも変えられるようにする。
// 描画面はマウスを素通しにしている（スクロールを下のアプリへ通すため）ので、公開されている方法では形を決められない。
// 将来この設定が効かなくなっても、カーソルが下のアプリのままになるだけで、ほかは動く
@_silgen_name("_CGSDefaultConnection") private func _CGSDefaultConnection() -> Int32
@_silgen_name("CGSSetConnectionProperty")
private func CGSSetConnectionProperty(_ connection: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32

final class ToolbarHostingView: NSHostingView<ToolbarView> {
    // アプリが手前にいなくても、最初のクリックでボタンを押せるようにする
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let overlayBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    private let store = SettingsStore()
    private let model = ToolbarModel()
    private let updater = Updater()
    private var applied: Config?
    private var applying: AnyCancellable?
    private var ring: NSWindow?
    private var ripple: NSWindow?
    private let wave = CAShapeLayer()
    private let laser = CAShapeLayer()
    private let laserCore = CAShapeLayer()
    private var stick: NSWindow?
    private let stickGroup = CALayer()
    private let stickRod = CALayer()
    private let stickHand = CALayer()
    private var stickTip = NSPoint.zero
    private var stickGripX: CGFloat?
    private var stickTimer: Timer?
    private var cursorHides = 0
    private var lastCursorHide = Date.distantPast
    private var toolbar: NSPanel?
    private var canvas: CanvasPanel?
    private var canvasView: CanvasView?
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var edgeMenu: NSMenu?
    private var fadeMenuItem: NSMenuItem?
    private var mouseMonitors: [Any?] = []
    private var hotKeyRef: EventHotKeyRef?
    private var tap: CFMachPort?
    private var isTapDrawing = false
    private var isCapturing = false
    private var loupeFilter: SCContentFilter?
    private var isLoupeBusy = false
    private var ownsCursor = false
    private var didPromptAccessibility = false
    private var activationRequest = 0
    private var escapeMonitor: Any?
    private var toolTip: NSPanel?
    private var toolTipTask: Task<Void, Never>?
    private var backdropTask: Task<Void, Never>?
    private var backdrop: BackdropStream?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        _ = CGSSetConnectionProperty(_CGSDefaultConnection(), _CGSDefaultConnection(), "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        ring = makeRing()
        ripple = makeRing()
        stick = makeStick()
        toolbar = makeToolbar()
        canvas = makeCanvas()
        statusItem = makeStatusItem()
        installHotKeyHandler()

        // 全体監視は自分の窓宛てのイベントを届けないので、描画面の上の分はローカル監視で拾う
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown]
        mouseMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] event in
                let isClick = event.type == .leftMouseDown
                MainActor.assumeIsolated { self?.mouseMoved(isClick: isClick) }
            },
            NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] event in
                let isClick = event.type == .leftMouseDown
                MainActor.assumeIsolated { self?.mouseMoved(isClick: isClick) }
                return event
            },
        ]

        // 設定の窓と、はじめの案内を Esc と ⌘W で閉じる。日本語入力の変換中の Esc は、変換の取り消しなので通す。
        // ⌘W は、ふつうはメニューの「閉じる」が受けるが、このアプリにはそのメニューがない
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let isClosing = MainActor.assumeIsolated {
                guard let self, let window = event.window, window === self.settingsWindow || window === self.welcomeWindow,
                      !self.store.isRecordingShortcut else { return false }
                let isCommandW = Int(event.keyCode) == kVK_ANSI_W
                    && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
                guard isCommandW || (Int(event.keyCode) == kVK_Escape
                    && (window.firstResponder as? NSTextView)?.hasMarkedText() != true) else { return false }
                window.performClose(nil)
                return true
            }
            return isClosing ? nil : event
        }

        // 起動時に1回、そのあとは設定が変わるたびに反映する（画面からでもファイルからでも同じ道を通る）
        fputs("launch: AXIsProcessTrusted=\(AXIsProcessTrusted())\n", stderr)
        applying = store.$config.removeDuplicates().sink { [weak self] config in self?.apply(config) }

        // はじめの案内は 1 回だけ。見たかどうかは Mac ごとのことなので、設定ファイルには書かない
        if !UserDefaults.standard.bool(forKey: "welcomeSeen") {
            UserDefaults.standard.set(true, forKey: "welcomeSeen")
            showWelcome()
        }
    }

    private func showWelcome() {
        // 許可が要る理由はこの窓が伝える。案内のキーを試したときに、macOS のダイアログを重ねて出さない
        didPromptAccessibility = true
        let window = NSWindow(contentViewController: NSHostingController(rootView: WelcomeView(store: store, onClose: { [weak self] in self?.welcomeWindow?.close() })))
        window.title = "LookHere へようこそ"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        welcomeWindow = window
        // カーソルのある画面の中央へ出す（center() は別の画面や端を選ぶことがある）
        if let area = cursorScreen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2))
        }
        NSApp.setActivationPolicy(.regular)
        bringForward(window)
    }

    private func apply(_ config: Config) {
        let old = applied
        applied = config

        if let ring, let layer = ring.contentView?.layer {
            let size = config.clampedRingSize
            let color = NSColor(hex: config.cursorHighlight.color) ?? .systemYellow
            ring.setContentSize(NSSize(width: size, height: size))
            layer.cornerRadius = size / 2
            layer.borderColor = color.cgColor
            let (border, fill): (CGFloat, CGFloat) = switch config.cursorHighlight.style {
            case .ring: (4, 0.2)
            case .outline: (4, 0)
            case .disc: (0, 0.4)
            case .laser, .stick: (0, 0)
            }
            layer.borderWidth = border
            layer.backgroundColor = color.withAlphaComponent(fill).cgColor
            // レーザーは、色の点と白い芯を、同じ色の影で光らせる。窓は size の正方形なので、光が四角く切れないよう点は小さくする
            if laser.superlayer == nil {
                layer.addSublayer(laser)
                laser.addSublayer(laserCore)
            }
            let circle = { (r: CGFloat) in CGPath(ellipseIn: CGRect(x: size / 2 - r, y: size / 2 - r, width: 2 * r, height: 2 * r), transform: nil) }
            let dot = size * 0.14
            laser.isHidden = config.cursorHighlight.style != .laser
            laser.path = circle(dot)
            laser.shadowPath = laser.path
            laser.fillColor = color.cgColor
            laser.shadowColor = color.cgColor
            (laser.shadowOpacity, laser.shadowOffset, laser.shadowRadius) = (1, .zero, dot)
            laserCore.path = circle(dot * 0.45)
            laserCore.fillColor = NSColor.white.withAlphaComponent(0.85).cgColor
            moveRing()
            // クリックの効果（波紋の輪か、はじける線）は、輪より一回り大きい窓に描く
            if let ripple, let host = ripple.contentView?.layer {
                // 窓の下地の layer は AppKit が書き換えるので、動かすのは自前の layer にする
                host.borderWidth = 0
                if wave.superlayer == nil { host.addSublayer(wave) }
                let size = config.clampedClickSize
                ripple.setContentSize(NSSize(width: size * 1.4, height: size * 1.4))
                wave.frame = CGRect(x: 0, y: 0, width: size * 1.4, height: size * 1.4)
                let isBurst = config.cursorHighlight.clickEffect == .burst
                wave.lineWidth = isBurst ? size * 0.05 : 3
                wave.lineCap = .round
                wave.path = isBurst ? clickBurstPath(radius: size * 0.7) : CGPath(ellipseIn: wave.frame.insetBy(dx: 1.5, dy: 1.5), transform: nil)
                wave.strokeColor = (NSColor(hex: config.cursorHighlight.clickColor) ?? color).cgColor
                wave.fillColor = nil
                wave.opacity = 0
            }
        }
        // 指示棒は別の窓に描くので、形を替えたときも、出す窓を選び直す
        if old?.cursorHighlight.enabled != config.cursorHighlight.enabled || old?.cursorHighlight.style != config.cursorHighlight.style {
            setCursorHighlight(config.cursorHighlight.enabled)
        }
        fadeMenuItem?.state = config.fadesDrawings ? .on : .off
        if old?.toolbarEdge != config.toolbarEdge {
            edgeMenu?.items.forEach { $0.state = ($0.representedObject as? String) == config.toolbarEdge.rawValue ? .on : .off }
            // SwiftUI が縦横を組み替えたあとの大きさで置き直す
            Task { self.placeToolbar() }
        }
        if old?.hotkey != config.hotkey {
            registerHotKey(config.hotkey)
        }
    }

    /// ボタンの説明を、ボタンの内側の隣に出す。nil で消す。乗せてから少し待って出す
    private func showToolTip(_ text: String?) {
        toolTipTask?.cancel()
        guard let text, let toolbar else {
            toolTip?.orderOut(nil)
            return
        }
        toolTipTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, toolbar.isVisible else { return }
            let panel = toolTip ?? {
                let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.ignoresMouseEvents = true
                panel.hidesOnDeactivate = false
                panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
                panel.collectionBehavior = overlayBehavior
                toolTip = panel
                return panel
            }()
            // 「ペン (P)」を、名前と、キーの形で囲んだショートカットに分けて見せる
            let parts = text.split(separator: " (")
            let host = NSHostingView(rootView: ToolTipView(name: String(parts[0]), key: parts.count == 2 ? String(parts[1].dropLast()) : nil))
            panel.contentView = host
            let size = host.fittingSize
            // ボタンのすぐ隣に出す。ツールバーのボタンなら帯の上に重ね、帯のボタンなら帯の外に出す
            let (mouse, gap, bar) = (NSEvent.mouseLocation, CGFloat(6), toolbarArea(of: toolbar, includesOptions: false))
            let area = bar.contains(mouse) ? bar : toolbarArea(of: toolbar)
            let origin = switch store.config.toolbarEdge {
            case .right: NSPoint(x: area.minX - size.width - gap, y: mouse.y - size.height / 2)
            case .left: NSPoint(x: area.maxX + gap, y: mouse.y - size.height / 2)
            case .top: NSPoint(x: mouse.x - size.width / 2, y: area.minY - size.height - gap)
            case .bottom: NSPoint(x: mouse.x - size.width / 2, y: area.maxY + gap)
            }
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            panel.orderFrontRegardless()
        }
    }

    /// ツールバーが実際に占めている場所。色と太さの帯が隠れている間は、帯の分を除く（そこには描ける）
    private func toolbarArea(of toolbar: NSWindow, includesOptions: Bool = true) -> NSRect {
        let whole = toolbar.frame.insetBy(dx: ToolbarView.shadowInset, dy: ToolbarView.shadowInset)
        let hidden = model.optionsVisible && includesOptions ? 0 : ToolbarView.optionsThickness
        return switch store.config.toolbarEdge {
        case .right: whole.divided(atDistance: hidden, from: .minXEdge).remainder
        case .left: whole.divided(atDistance: hidden, from: .maxXEdge).remainder
        case .top: whole.divided(atDistance: hidden, from: .minYEdge).remainder
        case .bottom: whole.divided(atDistance: hidden, from: .maxYEdge).remainder
        }
    }

    private func mouseMoved(isClick: Bool) {
        moveRing()
        updateCaptureHover()
        updateCursor()
        if isClick { showRipple() }
    }

    /// 描画面の上では、ツールに合ったカーソルにする。下のアプリも自分のカーソルに変えてくるので、動くたびに上書きする
    private func updateCursor(at location: NSPoint? = nil) {
        guard let canvas, let canvasView, let toolbar, canvas.isVisible else { return }
        let p = location ?? NSEvent.mouseLocation
        guard canvas.frame.contains(p) else {
            // 別の画面へ出たら、1 度だけ矢印に戻す（そのままだと、十字のまま残る）
            if ownsCursor { NSCursor.arrow.set() }
            ownsCursor = false
            return
        }
        ownsCursor = true
        let inCanvas = CGPoint(x: p.x - canvas.frame.minX, y: p.y - canvas.frame.minY)
        (toolbarArea(of: toolbar).contains(p) ? NSCursor.arrow : canvasView.cursor(at: inCanvas)).set()
    }

    /// クリックした場所から広がって消える効果（波紋か、はじける線）。線を描くクリックはタップが横取りするので、タップからも呼ぶ
    private func showRipple(at location: NSPoint? = nil) {
        let p = location ?? NSEvent.mouseLocation
        let isOverToolbar = toolbar.map { $0.isVisible && toolbarArea(of: $0).contains(p) } ?? false
        guard store.config.cursorHighlight.clickRipple, !isOverToolbar,
              let ripple else { return }
        ripple.setFrameOrigin(NSPoint(x: p.x - ripple.frame.width / 2, y: p.y - ripple.frame.height / 2))
        ripple.orderFrontRegardless()
        let grow = CABasicAnimation(keyPath: "transform.scale")
        (grow.fromValue, grow.toValue) = (0.3, 1)
        // はじける線は、広がる途中まではっきり見せてから消す。波紋は初めから薄れていく
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        (fade.values, fade.keyTimes) = ([1, store.config.cursorHighlight.clickEffect == .burst ? 1 : 0.5, 0], [0, 0.5, 1])
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.45
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        wave.add(group, forKey: "ripple")
    }

    // 描いている間は、タップが受け取った位置をそのまま渡す。
    // 横取りしたイベントは NSEvent.mouseLocation に反映されず、輪が置き去りになるため
    private func moveRing(to location: NSPoint? = nil) {
        guard let ring else { return }
        let p = location ?? NSEvent.mouseLocation
        // ツールバーの上では輪を消す。ボタンに重なって邪魔になり、窓の重なり順で裏に回ることもある
        let isOverToolbar = toolbar.map { $0.isVisible && toolbarArea(of: $0).contains(p) } ?? false
        ring.alphaValue = isOverToolbar ? 0 : 1
        ring.setFrameOrigin(NSPoint(x: p.x - ring.frame.width / 2, y: p.y - ring.frame.height / 2))
        // apply の途中では store.config がまだ古いので、applied を読む
        let highlight = applied?.cursorHighlight
        // レーザーと指示棒の間は、矢印カーソルを隠す。ツールバーの上では、ボタンを押せるように出す
        hideCursor(highlight?.enabled == true && [.laser, .stick].contains(highlight?.style) && !isOverToolbar)
        stick?.alphaValue = isOverToolbar ? 0 : 1
        stickTip = p
        poseStick(follows: false)
    }

    /// 矢印カーソルを隠す・戻す。ほかのアプリや Dock が出し直すことがあるので、動かしている間は 1 秒おきに隠し直す。
    /// 隠した回数だけ戻さないと出てこないので、数えておく。アプリが終われば、macOS が元に戻す
    private func hideCursor(_ hides: Bool) {
        if hides {
            guard cursorHides == 0 || Date().timeIntervalSince(lastCursorHide) > 1 else { return }
            CGDisplayHideCursor(CGMainDisplayID())
            cursorHides += 1
            lastCursorHide = Date()
        } else {
            (0..<cursorHides).forEach { _ in CGDisplayShowCursor(CGMainDisplayID()) }
            cursorHides = 0
        }
    }

    /// 指示棒を、カーソルのある画面いっぱいの窓の中で、回して伸ばす。指先はいつもカーソルに合わせ、
    /// 根元は遅れて付いてくる（tinyhand と同じ）。根元が落ち着くまでの間だけ、タイマーで寄せていく
    private func poseStick(follows: Bool) {
        guard let config = applied, config.cursorHighlight.style == .stick, let stick,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(stickTip) }) else {
            // 形を替えたら、追いかけるのもやめる
            stickTimer?.invalidate()
            stickTimer = nil
            return
        }
        if stick.frame != screen.frame {
            stick.setFrame(screen.frame, display: false)
            stickGripX = nil
        }
        let tip = CGPoint(x: stickTip.x - screen.frame.minX, y: stickTip.y - screen.frame.minY)
        let target = stickGripTarget(tipX: tip.x, width: screen.frame.width)
        // 1/60 秒ごとに、残りの 15% ずつ寄せる（0.1 秒ほどで追いつく）
        let gripX = stickGripX.map { follows ? $0 + (target - $0) * 0.15 : $0 } ?? target
        stickGripX = gripX
        if abs(target - gripX) <= 0.5 {
            stickTimer?.invalidate()
            stickTimer = nil
        } else if stickTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poseStick(follows: true) }
            }
            // メニューを開いている間やドラッグ中も止めない
            RunLoop.main.add(timer, forMode: .common)
            stickTimer = timer
        }
        let hand = config.clampedRingSize * 2
        let pose = stickPose(tip: tip, gripX: gripX, in: screen.frame.size, handLength: hand)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stickRod.frame = CGRect(x: 0, y: 0, width: pose.width, height: pose.rodLength)
        stickHand.frame = CGRect(x: 0, y: pose.rodLength, width: pose.width, height: hand)
        stickGroup.bounds = CGRect(x: 0, y: 0, width: pose.width, height: pose.rodLength + hand)
        stickGroup.position = pose.grip
        stickGroup.transform = CATransform3DMakeRotation(pose.rotation, 0, 0, 1)
        CATransaction.commit()
    }

    // 指示棒: 1 枚の絵を、手と棒に切り分けて重ねる。棒だけを伸ばすので、手の形は変わらない。
    // 絵は .app の中にある（scripts/bundle.sh が入れる）。swift run では見つからず、何も出ない
    private func makeStick() -> NSWindow {
        let window = makeRing()
        guard let layer = window.contentView?.layer else { return window }
        layer.borderWidth = 0
        let image = Bundle.main.url(forResource: "hand_glove", withExtension: "png").flatMap { NSImage(contentsOf: $0) }?
            .cgImage(forProposedRect: nil, context: nil, hints: nil)
        // 棒の軸の根元を、回す中心にする
        stickGroup.anchorPoint = CGPoint(x: StickArt.rodX, y: 0)
        // contentsRect は下から測る
        stickRod.contentsRect = CGRect(x: 0, y: 1 - StickArt.rodEnd, width: 1, height: StickArt.rodEnd - StickArt.wrist)
        stickHand.contentsRect = CGRect(x: 0, y: 1 - StickArt.wrist, width: 1, height: StickArt.wrist - StickArt.tip)
        [stickRod, stickHand].forEach {
            $0.contents = image
            $0.contentsGravity = .resize
            ($0.shadowOpacity, $0.shadowRadius, $0.shadowOffset) = (0.26, 6, CGSize(width: 4, height: -6))
            stickGroup.addSublayer($0)
        }
        layer.addSublayer(stickGroup)
        return window
    }

    // カーソル強調: マウス操作を下に通す小さな窓をカーソルに追従させる。色と大きさは apply で入れる
    private func makeRing() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .statusBar
        window.collectionBehavior = overlayBehavior
        let view = NSView()
        view.wantsLayer = true
        view.layer?.borderWidth = 4
        window.contentView = view
        return window
    }

    private func makeToolbar() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // 影はガラスが自分で描く
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isMovableByWindowBackground = true
        panel.level = .statusBar
        panel.collectionBehavior = overlayBehavior
        panel.contentView = ToolbarHostingView(rootView: ToolbarView(
            store: store,
            model: model,
            // 設定にも書く。次に起動したときも、最後に押した状態で始まる（クリックの効果と同じ）
            onCursorHighlight: { [weak self] in
                guard let self else { return }
                store.config.cursorHighlight.enabled = !model.cursorHighlight
                setCursorHighlight(store.config.cursorHighlight.enabled)
            },
            onUndo: { [weak self] in self?.canvasView?.undo() },
            onRedo: { [weak self] in self?.canvasView?.redo() },
            onClearAll: { [weak self] in self?.canvasView?.clearAll() },
            onCaptureScreen: { [weak self] in self?.capture(nil) },
            onWidthStep: { [weak self] in self?.canvasView?.resetScaleOfSelected() },
            onClose: { [weak self] in self?.closeEverything() }
        ))
        model.onToolTip = { [weak self] in self?.showToolTip($0) }
        model.onCaptureChange = { [weak self] in self?.updateCaptureHover() }
        return panel
    }

    // 描画面: 出ている間だけマウスとキーを受ける。ツールバーと輪より1段下に置く
    private func makeCanvas() -> CanvasPanel {
        let panel = CanvasPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        panel.collectionBehavior = overlayBehavior
        let view = CanvasView(store: store, model: model, onSettings: { [weak self] in self?.openSettings() }, onClose: { [weak self] in self?.closeEverything() },
                              onCapture: { [weak self] in self?.capture($0) })
        view.onMosaicChange = { [weak self] in self?.setBackdrop($0) }
        panel.contentView = view
        canvasView = view
        return panel
    }

    private var cursorScreen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    }

    // カーソルのある画面の、選んだ辺の中央に置く。そこからはドラッグで動かせる
    private func placeToolbar() {
        guard let toolbar, let host = toolbar.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        guard let area = cursorScreen?.visibleFrame else { return }
        let margin = 12 - ToolbarView.shadowInset
        let origin = switch store.config.toolbarEdge {
        case .top: NSPoint(x: area.midX - size.width / 2, y: area.maxY - size.height - margin)
        case .bottom: NSPoint(x: area.midX - size.width / 2, y: area.minY + margin)
        case .left: NSPoint(x: area.minX + margin, y: area.midY - size.height / 2)
        case .right: NSPoint(x: area.maxX - size.width - margin, y: area.midY - size.height / 2)
        }
        toolbar.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    // 設定の入力欄で ⌘X / ⌘C / ⌘V / ⌘A を効かせるために要る
    private func makeMainMenu() -> NSMenu {
        let edit = NSMenu(title: "編集")
        edit.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        // 設定の窓が開いている間はメニューバーに出る。先頭の項目はアプリのメニューとして扱われる
        let app = NSMenu()
        app.addItem(withTitle: "LookHere を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let main = NSMenu()
        main.addItem(withTitle: "LookHere", action: nil, keyEquivalent: "").submenu = app
        main.addItem(withTitle: "編集", action: nil, keyEquivalent: "").submenu = edit
        return main
    }

    private func makeStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "LookHere")
        let menu = NSMenu()
        menu.addItem(withTitle: "ツールバーを出す／隠す", action: #selector(toggleToolbar), keyEquivalent: "").target = self
        let edges = NSMenu()
        for edge in ToolbarEdge.allCases {
            let edgeItem = edges.addItem(withTitle: edge.label, action: #selector(selectEdge(_:)), keyEquivalent: "")
            edgeItem.target = self
            edgeItem.representedObject = edge.rawValue
        }
        menu.addItem(withTitle: "ツールバーの位置", action: nil, keyEquivalent: "").submenu = edges
        edgeMenu = edges
        menu.addItem(.separator())
        let fade = menu.addItem(withTitle: "描いたものを自動で消す", action: #selector(toggleAutoFade), keyEquivalent: "")
        fade.target = self
        fadeMenuItem = fade
        menu.addItem(withTitle: "全消去", action: #selector(clearAll), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "設定…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "アップデートを確認…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "LookHere を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        return item
    }

    @objc func toggleAutoFade() { store.config.fadesDrawings.toggle() }

    @objc func clearAll() { canvasView?.clearAll() }

    /// Esc と、ツールバーの ✕。バーを閉じ、カーソル強調も切る（⌥Tab は、バーだけを閉じて強調は残す）
    private func closeEverything() {
        if toolbar?.isVisible == true { toggleToolbar() }
        store.config.cursorHighlight.enabled = false
    }

    @objc func selectEdge(_ sender: NSMenuItem) {
        guard let edge = (sender.representedObject as? String).flatMap(ToolbarEdge.init) else { return }
        store.config.toolbarEdge = edge
    }

    @objc func checkForUpdates() {
        if toolbar?.isVisible == true { toggleToolbar() }
        updater.checkForUpdates()
    }

    @objc func openSettings() {
        // 描画面は設定の窓より手前にあるので、出ていれば先に閉じる
        if toolbar?.isVisible == true { toggleToolbar() }
        let window = settingsWindow ?? {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: store, onCheckForUpdates: { [weak self] in self?.updater.checkForUpdates() })))
            window.title = "LookHere の設定"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            return window
        }()
        settingsWindow = window
        // 開くたびに、カーソルのある画面の中央へ出す（center() は別の画面を選ぶことがある）
        if !window.isVisible, let area = cursorScreen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2))
        }
        // 設定の窓が開いている間だけ、普通のアプリになる（Ripcord と同じやり方）。
        // Dock に出ないアプリは「手前に出たい」と頼むことしかできず、使用中のアプリに負けて裏に出る
        NSApp.setActivationPolicy(.regular)
        bringForward(window)
    }

    /// 窓を手前に出し、アプリを前面にするよう頼む。まず開いた操作の中ですぐ頼み（いちばん通りやすい）、
    /// 通らなければ1秒ほど頼み直す。アプリの種類の切り替えが効くのは run loop の次の周で、
    /// 頼みが負けると、窓は使用中のアプリの裏に灰色のまま残り、キーもそちらへ行く
    private func bringForward(_ target: NSWindow) {
        activationRequest += 1
        let request = activationRequest
        let previous = NSWorkspace.shared.frontmostApplication
        func attempt() {
            NSApp.activate()
            target.orderFrontRegardless() // 頼みが断られても、ほかのアプリの窓より手前には出す
            target.makeKey()
        }
        attempt()
        Task {
            for _ in 1..<10 {
                try? await Task.sleep(for: .milliseconds(100))
                let front = NSWorkspace.shared.frontmostApplication
                guard request == activationRequest, target.isVisible,
                      !NSApp.isActive || !target.isKeyWindow,
                      // 依頼者が別のアプリへ移ったなら、追いかけない
                      front == previous || front == .current else { return }
                attempt()
            }
        }
    }

    // 設定の窓と、はじめの案内を両方閉じたら、Dock に出ないアプリに戻る
    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        guard ![settingsWindow, welcomeWindow].contains(where: { $0 !== closing && $0?.isVisible == true }) else { return }
        NSApp.setActivationPolicy(.accessory)
        // アプリの切り替え（AltTab など）は、前面から外れたときに種類を見直す。これがないと、窓のないまま一覧に残る
        NSApp.deactivate()
    }

    // 出している間は描く、閉じたら普段の操作に戻る
    @objc func toggleToolbar() {
        guard let toolbar, let canvas, let canvasView else { return }
        if toolbar.isVisible {
            toolbar.orderOut(nil)
            showToolTip(nil)
            model.showsOptions = false
            canvas.orderOut(nil)
            canvasView.reset() // 閉じたら描いたものは捨てる
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            isTapDrawing = false
            NSCursor.arrow.set()
        } else if let screen = cursorScreen {
            // タップが使えれば窓はマウス素通しにして、スクロールを下のアプリへ通す。
            // 使えなければ窓が直接マウスを受ける（描けるが、スクロールは通らない）
            let isTapping = startTap()
            canvas.ignoresMouseEvents = isTapping
            fputs("show: AXIsProcessTrusted=\(AXIsProcessTrusted()) tap=\(isTapping)\n", stderr)
            if !isTapping, !didPromptAccessibility {
                didPromptAccessibility = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
            canvas.setFrame(screen.frame, display: true)
            canvas.orderFrontRegardless()
            canvas.makeKey()
            canvas.makeFirstResponder(canvasView)
            if toolbar.screen != screen { placeToolbar() }
            toolbar.orderFrontRegardless()
            // 出した直後は、設定で決めたツールを選び、色と太さの帯も見せる
            model.select(Tool(rawValue: store.config.defaultTool) ?? .pen)
        }
    }

    // クリックとドラッグだけを OS の入口で横取りする。アクセシビリティの許可がなければ作れず false を返す
    private func startTap() -> Bool {
        if tap == nil {
            let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                    eventsOfInterest: mask, callback: { _, type, event, _ in
                let location = event.location
                let isShift = event.flags.contains(.maskShift)
                // タップの source はメインの run loop に載せるので、ここはメインスレッド
                let isSwallowed = MainActor.assumeIsolated {
                    (NSApp.delegate as? AppDelegate)?.handleTap(type, at: location, isShift: isShift) ?? false
                }
                return isSwallowed ? nil : Unmanaged.passUnretained(event)
            }, userInfo: nil)
            if let tap {
                CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            }
        }
        guard let tap else { return false }
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    /// 描画に使ったら true（下のアプリには渡さない）。迷ったら false で素通しにする
    private func handleTap(_ type: CGEventType, at location: CGPoint, isShift: Bool) -> Bool {
        guard let tap, let canvas, let canvasView, let toolbar, canvas.isVisible,
              let primary = NSScreen.screens.first else { return false }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            CGEvent.tapEnable(tap: tap, enable: true)
            return false
        }
        let point = cocoaPoint(fromTap: location, primaryHeight: primary.frame.height)
        let inCanvas = CGPoint(x: point.x - canvas.frame.minX, y: point.y - canvas.frame.minY)
        switch type {
        case .leftMouseDown:
            // 押した時点の判定を、離すまで保つ。ツールバーの上と別の画面は素通し
            let toolbarArea = toolbarArea(of: toolbar)
            // 更新の案内など、自分のほかの窓の上も素通しにする（押せなくならないように）
            let isOnOtherWindow = NSApp.windows.contains {
                $0.isVisible && !$0.ignoresMouseEvents && $0 !== toolbar && $0.frame.contains(point)
            }
            // CleanShot X の範囲選択など、ほかのアプリが描画面より手前に出した窓の上も素通しにする
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            let isUnderAnotherApp = windows.contains { window in
                guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                      window[kCGWindowOwnerName as String] as? String != "Window Server", // カーソルやメニューバーの下地
                      let layer = window[kCGWindowLayer as String] as? Int, layer > canvas.level.rawValue,
                      let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
                return frame.contains(location)
            }
            isTapDrawing = canvas.frame.contains(point) && !toolbarArea.contains(point) && !isOnOtherWindow && !isUnderAnotherApp
            guard isTapDrawing else { return false }
            canvas.makeKey() // 別の画面をクリックしたあとでも、1文字キーが届くように戻す
            canvasView.begin(at: inCanvas)
            updateCursor(at: point)
            showRipple(at: point)
        case .leftMouseDragged:
            guard isTapDrawing else { return false }
            canvasView.drag(to: inCanvas, constrained: isShift)
            moveRing(to: point)
            updateCursor(at: point)
            updateCaptureHover(at: point)
        case .leftMouseUp:
            guard isTapDrawing else { return false }
            isTapDrawing = false
            canvasView.end()
            updateCursor(at: point)
        default:
            return false
        }
        return true
    }

    /// 手前から見て、その点（主画面の左上が原点）にある最初のふつうの窓の枠。自分の窓は除く
    private func windowFrame(at global: CGPoint) -> CGRect? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.lazy.compactMap { window -> CGRect? in
            guard window[kCGWindowLayer as String] as? Int == 0, window[kCGWindowOwnerPID as String] as? pid_t != getpid(),
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }.first { $0.contains(global) }
    }

    // 撮影ツールの間の目印。ウィンドウを撮るときはマウスの下の窓に枠を、範囲を撮るときは照準（線と拡大）を出す
    private func updateCaptureHover(at location: NSPoint? = nil) {
        // 撮っている最中は出さない（マウスが動くと出直して、画像に写ってしまう）
        guard let canvas, let canvasView, let toolbar, canvas.isVisible, model.tool == .capture, !isCapturing,
              let primary = NSScreen.screens.first else {
            canvasView?.hoverRect = nil
            canvasView?.aim = nil
            loupeFilter = nil
            return
        }
        let mouse = location ?? NSEvent.mouseLocation
        guard !model.capturesWindow else {
            canvasView.aim = nil
            let frame = windowFrame(at: CGPoint(x: mouse.x, y: primary.frame.height - mouse.y))
            canvasView.hoverRect = frame.map {
                NSRect(x: $0.minX - canvas.frame.minX, y: primary.frame.height - $0.maxY - canvas.frame.minY, width: $0.width, height: $0.height)
            }
            return
        }
        canvasView.hoverRect = nil
        guard canvas.frame.contains(mouse), !toolbarArea(of: toolbar).contains(mouse) else {
            canvasView.aim = nil
            return
        }
        // 拡大の画像は少し遅れて届く。届くまでは前の画像のまま、線だけ先に動かす
        canvasView.aim = (CGPoint(x: mouse.x - canvas.frame.minX, y: mouse.y - canvas.frame.minY), canvasView.aim?.loupe)
        refreshLoupe(at: mouse)
    }

    /// マウスの周り 30pt 四方を撮って、照準の拡大に渡す。前の 1 枚が終わるまで、次は撮らない
    private func refreshLoupe(at mouse: NSPoint) {
        guard !isLoupeBusy, let screen = canvas?.screen,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        isLoupeBusy = true
        let side: CGFloat = 30
        let configuration = SCStreamConfiguration()
        // 画面の中の四角（左上が原点）
        configuration.sourceRect = CGRect(x: mouse.x - screen.frame.minX - side / 2, y: screen.frame.maxY - mouse.y - side / 2, width: side, height: side)
        configuration.width = Int(side * screen.backingScaleFactor)
        configuration.height = Int(side * screen.backingScaleFactor)
        configuration.showsCursor = false
        Task {
            defer { isLoupeBusy = false }
            if loupeFilter == nil {
                // 自分の窓（照準そのもの）は写さない。除けなければ、拡大は出さない
                guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                      let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
                let own = content.applications.filter { $0.processID == getpid() }
                guard !own.isEmpty else { return }
                loupeFilter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            }
            // 画面の端では四角がはみ出して撮れないことがある。そのときは前の画像のままにする
            guard let filter = loupeFilter,
                  let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
                  let aim = canvasView?.aim else { return }
            canvasView?.aim = (aim.point, image)
        }
    }

    /// 描いた線ごと画面を撮って、クリップボードとデスクトップに保存する。`request` が nil なら画面全体。
    /// ツールバーは写さない。初回は macOS が「画面収録」の許可を求める
    /// ぼかしに使う映像を流し始める・止める。LookHere の窓を除いた画面を映像として受け取り、
    /// 1 コマずつ、要る見た目と強さの分だけぼかして描画面に渡す。ぼかしが 1 つでもある間だけ流す（その間、macOS が収録中の印を出す）
    private func setBackdrop(_ looks: Set<MosaicLook>) {
        guard !looks.isEmpty else {
            backdropTask?.cancel()
            let old = backdrop?.stream
            backdrop = nil
            canvasView?.backdrops = [:]
            Task { try? await old?.stopCapture() }
            return
        }
        backdrop?.setLooks(looks)
        guard backdrop == nil, let screen = canvas?.screen,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        let output = BackdropStream { [weak self] in if self?.backdrop != nil { self?.canvasView?.backdrops = $0 } }
        output.setLooks(looks)
        backdrop = output
        let size = screen.frame.size
        backdropTask = Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
                let configuration = SCStreamConfiguration()
                // ぼかすので細かさは要らない。半分の大きさで受け取って軽くする
                configuration.width = Int(size.width * BackdropStream.scale)
                configuration.height = Int(size.height * BackdropStream.scale)
                configuration.showsCursor = false
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                configuration.pixelFormat = kCVPixelFormatType_32BGRA // 既定の形式のままだと、色が化ける
                // 自分の窓を映像から除く。除けないと、ぼかしがぼかし自身を写して色が化けるので、そのときは流さない
                let own = content.applications.filter { $0.processID == getpid() }
                let ownWindows = content.windows.filter { $0.owningApplication?.processID == getpid() }
                fputs("backdrop: own apps=\(own.count) windows=\(ownWindows.count)\n", stderr)
                guard !own.isEmpty || !ownWindows.isEmpty else { return }
                let filter = own.isEmpty
                    ? SCContentFilter(display: display, excludingWindows: ownWindows)
                    : SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "lookhere.backdrop"))
                try await stream.startCapture()
                // 始まるまでの間に止められていたら、すぐ止める
                if backdrop === output { output.stream = stream } else { try? await stream.stopCapture() }
            } catch {
                fputs("backdrop: \(error)\n", stderr)
                CGRequestScreenCaptureAccess()
                if backdrop === output { backdrop = nil }
            }
        }
    }

    private func capture(_ request: CaptureRequest?) {
        guard let canvas, let toolbar, let screen = canvas.screen, let primary = NSScreen.screens.first,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        // 画面の中の四角（左上が原点）にそろえる
        let origin = canvas.frame.origin
        let area: CGRect
        switch request {
        case nil:
            area = CGRect(origin: .zero, size: screen.frame.size)
        case .area(let rect):
            area = CGRect(x: rect.minX + origin.x - screen.frame.minX, y: screen.frame.maxY - (rect.maxY + origin.y),
                          width: rect.width, height: rect.height)
        case .window(let point):
            let global = CGPoint(x: point.x + origin.x, y: primary.frame.height - (point.y + origin.y))
            guard let frame = windowFrame(at: global) else { return NSSound.beep() }
            area = frame.offsetBy(dx: -screen.frame.minX, dy: -(primary.frame.height - screen.frame.maxY))
                .intersection(CGRect(origin: .zero, size: screen.frame.size))
        }
        canvasView?.hoverRect = nil
        canvasView?.aim = nil
        isCapturing = true
        let toolbarID = CGWindowID(toolbar.windowNumber)
        let scale = screen.backingScaleFactor
        Task {
            defer { isCapturing = false }
            do {
                try? await Task.sleep(for: .milliseconds(60)) // 範囲の枠が画面から消えるのを待つ
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return NSSound.beep() }
                let configuration = SCStreamConfiguration()
                configuration.sourceRect = area
                configuration.width = Int(area.width * scale)
                configuration.height = Int(area.height * scale)
                configuration.showsCursor = false
                let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { $0.windowID == toolbarID })
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setData(png, forType: .png)
                let stamp = DateFormatter()
                stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
                let name = "LookHere \(stamp.string(from: Date())).png"
                try png.write(to: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Desktop/\(name)"))
                NSSound(named: "Tink")?.play()
            } catch {
                // 許可がないときはここへ来る。macOS の案内を出す
                fputs("capture: \(error)\n", stderr)
                CGRequestScreenCaptureAccess()
                NSSound.beep()
            }
        }
    }

    private func setCursorHighlight(_ isOn: Bool) {
        model.cursorHighlight = isOn
        let isStick = applied?.cursorHighlight.style == .stick
        moveRing()
        for (window, shows) in [(ring, isOn && !isStick), (stick, isOn && isStick)] {
            if shows { window?.orderFrontRegardless() } else { window?.orderOut(nil) }
        }
    }

    private func installHotKeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            // Carbon のイベントはメインスレッドで届く
            MainActor.assumeIsolated {
                (NSApp.delegate as? AppDelegate)?.toggleToolbar()
            }
            return noErr
        }, 1, &spec, nil, nil)
    }

    // 読めない書き方や登録の失敗では、前のショートカットを残す
    private func registerHotKey(_ text: String) {
        guard let hotkey = parseHotkey(text) else {
            NSLog("ショートカットを読めません: \(text)")
            return
        }
        var newRef: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4C4B_4852), id: 1) // 'LKHR'
        let status = RegisterEventHotKey(hotkey.keyCode, hotkey.modifiers, id, GetApplicationEventTarget(), 0, &newRef)
        guard status == noErr else {
            NSLog("ショートカットを登録できませんでした: \(text) (\(status))")
            return
        }
        // 新しいほうが取れてから古いほうを外す
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = newRef
    }
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()

/// ぼかし用の映像を受け取り、1 コマずつぼかして渡す
final class BackdropStream: NSObject, SCStreamOutput, @unchecked Sendable {
    /// 画面の大きさ（pt）に対して、受け取る映像の大きさ
    static let scale: CGFloat = 0.5
    var stream: SCStream?
    private let context = CIContext()
    private let onFrame: @MainActor ([MosaicLook: CGImage]) -> Void
    // 作る画像の見た目と強さの組と、最後のコマ。映像を受け取るスレッドから読むので、鍵をかける
    private let lock = NSLock()
    private var looks: Set<MosaicLook> = []
    private var last: CIImage?

    init(onFrame: @escaping @MainActor ([MosaicLook: CGImage]) -> Void) { self.onFrame = onFrame }

    func setLooks(_ looks: Set<MosaicLook>) {
        let image = lock.withLock {
            self.looks = looks
            return last
        }
        // 画面が止まっていると次のコマが来ないので、最後のコマを描き直す
        if let image { DispatchQueue.global(qos: .userInteractive).async { self.render(image) } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // 画面が変わっていないコマには、画像が付かない
        guard type == .screen, let buffer = sampleBuffer.imageBuffer else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        lock.withLock { last = image }
        render(image)
    }

    private func render(_ image: CIImage) {
        let looks = lock.withLock { self.looks }
        let frames = looks.reduce(into: [MosaicLook: CGImage]()) { frames, look in
            let hidden = switch look.style {
            case .blur: image.clampedToExtent().applyingGaussianBlur(sigma: look.strength * Self.scale)
            case .pixel: image.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                    kCIInputScaleKey: look.strength * 2 * Self.scale, kCIInputCenterKey: CIVector(x: 0, y: 0),
                ])
            }
            frames[look] = context.createCGImage(hidden, from: image.extent)
        }
        DispatchQueue.main.async { self.onFrame(frames) }
    }
}
