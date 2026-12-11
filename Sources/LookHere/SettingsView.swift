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
        .frame(width: 640, height: 380)
        .onChange(of: page) { stopRecording() }
        .onDisappear { stopRecording() }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general:
            Section {
                Toggle("ログイン時に起動する", isOn: Binding(get: { launchesAtLogin }, set: { isOn in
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
                Toggle("描いたものを数秒で消す", isOn: $store.config.fadesDrawings)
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
                Toggle("カーソル強調を出す", isOn: $store.config.cursorHighlight.enabled)
                Picker("形", selection: $store.config.cursorHighlight.style) {
                    Text("輪").tag(Config.CursorHighlight.Style.ring)
                    Text("線だけ").tag(Config.CursorHighlight.Style.outline)
                    Text("円").tag(Config.CursorHighlight.Style.disc)
                    Text("レーザー").tag(Config.CursorHighlight.Style.laser)
                    Text("指示棒").tag(Config.CursorHighlight.Style.stick)
                }
                .pickerStyle(.segmented)
                ColorPicker("色", selection: color(\.cursorHighlight.color), supportsOpacity: false)
                steps("大きさ", Config.highlightSizes, Self.sizeNames, $store.config.cursorHighlight.size)
            }
            Section {
                Toggle("クリックした場所に効果を出す", isOn: $store.config.cursorHighlight.clickRipple)
                Picker("効果", selection: $store.config.cursorHighlight.clickEffect) {
                    Text("波紋").tag(Config.CursorHighlight.ClickEffect.ripple)
                    Text("はじける線").tag(Config.CursorHighlight.ClickEffect.burst)
                }
                .pickerStyle(.segmented)
                .disabled(!store.config.cursorHighlight.clickRipple)
                ColorPicker("色", selection: color(\.cursorHighlight.clickColor), supportsOpacity: false)
                steps("大きさ", Config.highlightSizes, Self.sizeNames, $store.config.cursorHighlight.clickSize)
            } footer: {
                Text("カーソル強調を出していなくても働きます。")
            }
        case .shortcuts:
            Section {
                shortcutRow("ツールバーの出し入れ", id: Config.toggleID, shortcut: normalizedShortcut(store.config.hotkey) ?? "", canClear: false)
            } header: {
                Text("どこでも")
            } footer: {
                Text("キーを押して替えます。Esc でやめます。")
            }
            Section("ツールバーを出している間") {
                ForEach(Command.all, id: \.self) { command in
                    shortcutRow(command.name, id: command.id, shortcut: store.config.shortcut(for: command))
                }
            }
            Section {
                Button("すべて既定に戻す") {
                    stopRecording()
                    (store.config.shortcuts, store.config.hotkey) = ([:], Config().hotkey)
                }
            }
        case .about:
            Section {
                LabeledContent("バージョン \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")") {
                    Button("アップデートを確認…", action: onCheckForUpdates)
                }
                LabeledContent("設定ファイル", value: store.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                if let error = store.fileError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
        }
    }

    // ショートカットの記録。押したキーを待っている行（Command.id か Config.toggleID）
    @State private var recording: String?
    @State private var recordProblem: String?
    @State private var recordMonitor: Any?

    /// 1 行。押すと、次に押したキーを待つ。割り当てがあれば、キーの形と、外すボタンを出す
    private func shortcutRow(_ title: String, id: String, shortcut: String, canClear: Bool = true) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                if recording == id {
                    Text("キーを押す…")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Color.accentColor, lineWidth: 1.5))
                } else {
                    Button { startRecording(id) } label: {
                        if shortcut.isEmpty {
                            Text("ショートカットを追加").foregroundStyle(.tertiary)
                        } else {
                            HStack(spacing: 3) {
                                ForEach(Array(shortcutSymbols(shortcut).enumerated()), id: \.offset) { _, key in
                                    Text(key)
                                        .font(.system(size: 11, weight: .medium))
                                        .padding(.horizontal, 4)
                                        .frame(minWidth: 20, minHeight: 20)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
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
        } label: {
            Text(title)
            if recording == id, let recordProblem { Text(recordProblem).foregroundStyle(.red) }
        }
    }

    private func startRecording(_ id: String) {
        stopRecording()
        (recording, store.isRecordingShortcut) = (id, true)
        // キーは記録に使い、ほかへは渡さない。別の場所を押したら、記録をやめる。
        // 記録中に出し入れのキーでツールバーを出したときは、キーが描画面（パネル）へ行くので、そこでもやめる
        recordMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            guard event.type == .keyDown, !(event.window is NSPanel) else {
                stopRecording()
                return event
            }
            record(keyCode: Int(event.keyCode), modifiers: event.modifierFlags.intersection([.command, .control, .option, .shift]))
            return nil
        }
    }

    private func stopRecording() {
        if let recordMonitor { NSEvent.removeMonitor(recordMonitor) }
        (recording, recordProblem, recordMonitor, store.isRecordingShortcut) = (nil, nil, nil, false)
    }

    private func record(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
        guard let id = recording, !(keyCode == kVK_Escape && modifiers.isEmpty) else { return stopRecording() }
        guard let shortcut = shortcutText(keyCode: keyCode, modifiers: modifiers) else {
            recordProblem = "このキーは使えません。英数字・Tab・Space を使います。"
            return
        }
        if let problem = store.config.problem(assigning: shortcut, to: id) {
            recordProblem = problem
            return
        }
        if id == Config.toggleID { store.config.hotkey = shortcut } else { store.config.shortcuts[id] = shortcut }
        stopRecording()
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
