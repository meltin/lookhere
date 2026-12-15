import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    let onCheckForUpdates: () -> Void
    // ログイン時に起動するかは macOS が持つ。設定ファイルには書かない（別の Mac に持っていく値ではないため）
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    @State private var page = Page.general

    // 左の一覧で切り替えるページ
    private enum Page: String, CaseIterable, Identifiable {
        case general = "一般", drawing = "描画", cursor = "カーソル強調", shortcuts = "ショートカット", about = "情報"

        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .drawing: "pencil.tip"
            case .cursor: "cursorarrow.rays"
            case .shortcuts: "keyboard"
            case .about: "info.circle"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            List(Page.allCases, selection: $page) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                .listStyle(.sidebar)
                .frame(width: 170)
            Divider()
            Form { content }
                .formStyle(.grouped)
        }
        // ページを替えても窓の大きさは変えない
        .frame(width: 640, height: 440)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general:
            Section {
                feature("ログイン時に起動する", "Mac にログインすると、メニューバーに LookHere が出ます", symbol: "power", isOn: Binding(get: { launchesAtLogin }, set: { isOn in
                    do {
                        if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        loginError = nil
                    } catch {
                        loginError = error.localizedDescription
                    }
                    launchesAtLogin = SMAppService.mainApp.status == .enabled
                }))
                if let loginError {
                    Text("切り替えられませんでした。\(loginError)").font(.footnote).foregroundStyle(.red)
                }
            }
            Section("ツールバー") {
                Picker("位置", selection: $store.config.toolbarEdge) {
                    ForEach(ToolbarEdge.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("最初に選ぶツール", selection: $store.config.defaultTool) {
                    ForEach(Tool.allCases.filter { $0 != .capture }) { tool in
                        Text(tool.name).tag(tool.rawValue)
                    }
                }
            }
        case .drawing:
            Section("線") {
                ColorPicker("ペンと図形の色", selection: color(\.strokeColor), supportsOpacity: false)
                steps("太さ", Config.strokeWidths, ["極細", "細", "中", "太", "極太"], $store.config.strokeWidth)
                ColorPicker("蛍光ペンの色", selection: color(\.highlighterColor), supportsOpacity: false)
            }
            Section {
                feature("描いたものを数秒で消す", "描き終えてそのままにすると消えます。ぼかしとスポットライトは残ります",
                        symbol: "timer", isOn: $store.config.fadesDrawings, command: .autoFade)
                // 打ち終えて Return を押すか、欄を離れると効く。0.5〜60 秒の外は、使うときに収める
                // 枠と上下のボタンを付けて、打ち込めることが見て分かるようにする
                LabeledContent("消えるまで") {
                    TextField("消えるまで", value: $store.config.fadeSeconds, format: .number)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 56)
                    Text("秒")
                    Stepper("消えるまで", value: $store.config.fadeSeconds, in: 0.5...60, step: 1).labelsHidden()
                }
                    .disabled(!store.config.fadesDrawings)
            }
        case .cursor:
            Section {
                feature("カーソル強調を出す", "ツールバーを出していないときも働きます。マウスの操作は下のアプリに届きます",
                        symbol: "cursorarrow.rays", isOn: $store.config.cursorHighlight.enabled, command: .cursorHighlight)
                tiles("形", Config.CursorHighlight.Style.allCases.map { ($0, $0.label, $0.symbol) },
                      $store.config.cursorHighlight.style, tint: color(\.cursorHighlight.color).wrappedValue)
                ColorPicker("色", selection: color(\.cursorHighlight.color), supportsOpacity: false)
                steps("大きさ", Config.highlightSizes, Self.sizeNames, $store.config.cursorHighlight.size)
            }
            Section {
                feature("クリックした場所に効果を出す", "カーソル強調を出していなくても働きます",
                        symbol: "cursorarrow.click.2", isOn: $store.config.cursorHighlight.clickRipple, command: .clickEffect)
                tiles("効果", Config.CursorHighlight.ClickEffect.allCases.map { ($0, $0.label, $0.symbol) },
                      $store.config.cursorHighlight.clickEffect, tint: color(\.cursorHighlight.clickColor).wrappedValue)
                    .disabled(!store.config.cursorHighlight.clickRipple)
                ColorPicker("色", selection: color(\.cursorHighlight.clickColor), supportsOpacity: false)
                steps("大きさ", Config.highlightSizes, Self.sizeNames, $store.config.cursorHighlight.clickSize)
            }
        case .shortcuts:
            Section {
                LabeledContent("ツールバーの出し入れ") {
                    ShortcutField(store: store, title: "ツールバーの出し入れ", id: Config.toggleID, canClear: false)
                }
            } header: {
                Text("どこでも")
            } footer: {
                Text("キーを押して替えます。Esc でやめます。")
            }
            Section("ツールバーを出している間") {
                ForEach(Command.all, id: \.self) { command in
                    LabeledContent(command.name) { ShortcutField(store: store, title: command.name, id: command.id) }
                }
            }
            Section {
                Button("すべて既定に戻す") {
                    (store.config.shortcuts, store.config.hotkey) = ([:], Config().hotkey)
                }
            }
        case .about:
            Section {
                VStack(spacing: 4) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                    Text("LookHere").font(.title2.bold())
                    Text("バージョン \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                LabeledContent {
                    Button("アップデートを確認…", action: onCheckForUpdates)
                } label: {
                    Text("アップデート")
                    Text("1 日に 1 回、新しい版があるか確かめます。見つかると、入れるかどうかを尋ねます")
                }
                link("更新情報", "https://github.com/meltin/lookhere/releases")
            }
            Section {
                LabeledContent {
                    Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([store.url]) }
                } label: {
                    Text("設定ファイル")
                    Text(store.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                }
                if let error = store.fileError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                link("GitHub", "https://github.com/meltin/lookhere", detail: "meltin/lookhere")
            }
        }
    }

    /// 機能を入り切りする行。左に絵、名前の下に「入れると何が起きるか」、右にその機能のキーとスイッチ
    private func feature(_ title: String, _ detail: String, symbol: String, isOn: Binding<Bool>, command: Command? = nil) -> some View {
        // LabeledContent は部品を 1 行目の高さにそろえる。説明で 2〜3 行になるので、自分で縦の中央にそろえる
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 40, height: 30)
                .background(.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1) // 右の部品に押されて、名前が折り返さないように
            Spacer(minLength: 8)
            // キーは縮めない。幅が足りないときは、左の名前と説明が折り返す
            if let command { ShortcutField(store: store, title: title, id: command.id).fixedSize() }
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
    }

    /// 見た目を、名前ではなく絵で選ぶ。絵は、いま選んでいる色で描く
    private func tiles<Value: Hashable>(_ title: String, _ options: [(value: Value, label: String, symbol: String)],
                                        _ selection: Binding<Value>, tint: Color) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                ForEach(options, id: \.value) { option in
                    let isSelected = selection.wrappedValue == option.value
                    Button { selection.wrappedValue = option.value } label: {
                        VStack(spacing: 2) {
                            Image(systemName: option.symbol)
                                .font(.title3)
                                .foregroundStyle(tint)
                                .frame(width: 50, height: 32)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(Color.accentColor, lineWidth: isSelected ? 2 : 0))
                            Text(option.label).font(.caption2).foregroundStyle(isSelected ? .primary : .secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.label)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    /// ブラウザーで開く行。外へ出ることを ↗ で示し、行き先を下に書く
    private func link(_ title: String, _ address: String, detail: String? = nil) -> some View {
        Button {
            if let url = URL(string: address) { NSWorkspace.shared.open(url) }
        } label: {
            LabeledContent {
                Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
            } label: {
                Text(title)
                if let detail { Text(detail) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static let sizeNames = ["最小", "小", "中", "大", "最大"]

    /// 太さや大きさを 5 段階から選ぶ
    private func steps(_ title: String, _ values: [Double], _ names: [String], _ selection: Binding<Double>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Array(zip(values, names)), id: \.0) { value, name in Text(name).tag(value) }
        }
        .pickerStyle(.segmented)
    }

    // 設定ファイルには "#RRGGBB" で持ち、画面では色として見せる
    private func color(_ keyPath: WritableKeyPath<Config, String>) -> Binding<Color> {
        Binding(
            get: { Color(nsColor: NSColor(hex: store.config[keyPath: keyPath]) ?? .black) },
            set: { store.config[keyPath: keyPath] = NSColor($0).hex }
        )
    }
}

/// ショートカットのキー。押すと、次に押したキーを待つ。割り当てがあれば、外すボタンも出す。
/// 設定のどの行にも、はじめの案内にも置けるよう、記録の状態は自分で持つ
struct ShortcutField: View {
    @ObservedObject var store: SettingsStore
    let title: String
    /// Command.id か Config.toggleID
    let id: String
    var canClear = true
    /// キーの大きさの倍率。はじめの案内では大きく見せる
    var scale: CGFloat = 1

    @State private var isRecording = false
    @State private var problem: String?
    @State private var monitor: Any?

    private var shortcut: String {
        if id == Config.toggleID { return normalizedShortcut(store.config.hotkey) ?? "" }
        return Command.all.first { $0.id == id }.map(store.config.shortcut(for:)) ?? ""
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 6) {
                if isRecording {
                    Text("キーを押す…")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Color.accentColor, lineWidth: 1.5))
                } else {
                    Button(action: start) {
                        if shortcut.isEmpty {
                            Text("キーを追加").foregroundStyle(.tertiary)
                        } else {
                            HStack(spacing: 3 * scale) {
                                ForEach(Array(shortcutSymbols(shortcut).enumerated()), id: \.offset) { _, key in
                                    Text(key)
                                        .font(.system(size: 11 * scale, weight: .medium))
                                        .padding(.horizontal, 4 * scale)
                                        .frame(minWidth: 20 * scale, minHeight: 20 * scale)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4 * scale, style: .continuous))
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title) のショートカットを替える")
                    if canClear, !shortcut.isEmpty {
                        Button { store.config.shortcuts[id] = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tertiary)
                            .accessibilityLabel("\(title) のショートカットを外す")
                    }
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        (isRecording, store.isRecordingShortcut) = (true, true)
        // キーは記録に使い、ほかへは渡さない。別の場所を押したら、記録をやめる（別の行を押せば、そちらが記録を始める）。
        // 記録中に出し入れのキーでツールバーを出したときは、キーが描画面（パネル）へ行くので、そこでもやめる
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            guard event.type == .keyDown, !(event.window is NSPanel) else {
                stop()
                return event
            }
            record(keyCode: Int(event.keyCode), modifiers: event.modifierFlags.intersection([.command, .control, .option, .shift]))
            return nil
        }
    }

    private func stop() {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        (isRecording, problem, monitor, store.isRecordingShortcut) = (false, nil, nil, false)
    }

    private func record(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
        guard !(keyCode == kVK_Escape && modifiers.isEmpty) else { return stop() }
        guard let shortcut = shortcutText(keyCode: keyCode, modifiers: modifiers) else {
            problem = "このキーは使えません。英数字・Tab・Space を使います。"
            return
        }
        if let problem = store.config.problem(assigning: shortcut, to: id) {
            self.problem = problem
            return
        }
        if id == Config.toggleID { store.config.hotkey = shortcut } else { store.config.shortcuts[id] = shortcut }
        stop()
    }
}
