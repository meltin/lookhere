import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    let onCheckForUpdates: () -> Void
    @State private var hotkeyDraft = ""
    // ログイン時に起動するかは macOS が持つ。設定ファイルには書かない（別の Mac に持っていく値ではないため）
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    @State private var page = Page.general

    // 左の一覧で切り替えるページ
    private enum Page: String, CaseIterable, Identifiable {
        case general = "一般", drawing = "描画", cursor = "カーソル強調", about = "情報"

        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .drawing: "pencil.tip"
            case .cursor: "cursorarrow.rays"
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
        .onAppear { hotkeyDraft = store.config.hotkey }
        .onChange(of: store.config.hotkey) { _, new in hotkeyDraft = new }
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
                        Text(tool.label.components(separatedBy: " (")[0]).tag(tool.rawValue)
                    }
                }
            }
            Section {
                TextField("出し入れ", text: $hotkeyDraft)
                    .onSubmit { if parseHotkey(hotkeyDraft) != nil { store.config.hotkey = hotkeyDraft } }
                if parseHotkey(hotkeyDraft) == nil {
                    Text("読めない書き方です。修飾キー（cmd / ctrl / option / shift）と、英数字・tab・space のどれかを + でつなぎます。")
                        .font(.footnote).foregroundStyle(.red)
                }
            } header: {
                Text("ショートカット")
            } footer: {
                Text("例: option+tab、ctrl+shift+d。Return で反映します。")
            }
        case .drawing:
            Section("線") {
                ColorPicker("ペンと図形の色", selection: color(\.strokeColor), supportsOpacity: false)
                steps("太さ", Config.strokeWidths, ["極細", "細", "中", "太", "極太"], $store.config.strokeWidth)
                ColorPicker("蛍光ペンの色", selection: color(\.highlighterColor), supportsOpacity: false)
            }
        case .cursor:
            Section {
                Toggle("LookHere を起動したときから出す", isOn: $store.config.cursorHighlight.enabled)
                Picker("形", selection: $store.config.cursorHighlight.style) {
                    Text("輪").tag(Config.CursorHighlight.Style.ring)
                    Text("線だけ").tag(Config.CursorHighlight.Style.outline)
                    Text("円").tag(Config.CursorHighlight.Style.disc)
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
