import SwiftUI

/// 初めて起動したときに 1 回出す案内。左に、何ができて、どのキーで出すか。
/// 右に、アクセシビリティの許可が要る理由と、許可しないとどうなるか
struct WelcomeView: View {
    @ObservedObject var store: SettingsStore
    let onClose: () -> Void
    /// 許可が入っているか。見た目を確かめるときに、入っていない状態を渡せるようにしてある
    var isTrusted: () -> Bool = { AXIsProcessTrusted() }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                sample
                ShortcutField(store: store, title: "ツールバーの出し入れ", id: Config.toggleID, canClear: false, scale: 1.8)
                Text("このキーで出し入れします。押すと替えられます")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(20)
            .frame(width: 260)
            .frame(maxHeight: .infinity)
            .background(LinearGradient(colors: [Color.accentColor.opacity(0.10), Color.accentColor.opacity(0.28)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            VStack(alignment: .leading, spacing: 12) {
                Text("見てほしい場所に、直接描く").font(.title2.bold())
                reason("arrow.up.and.down", "**アクセシビリティ**の許可は、描いている間もスクロールを下のアプリへ通すために使います。")
                reason("pencil.tip", "許可しなくても描けます。その間は、スクロールだけが通りません。")
                Spacer()
                // 許可はシステム設定で入れるので、開いている間は 1 秒ごとに見直す
                TimelineView(.periodic(from: .now, by: 1)) { _ in footer(isTrusted: isTrusted()) }
            }
            .padding(24)
        }
        .frame(width: 640, height: 340)
    }

    // 描いたところの見本: 文書の上に、囲みと矢印
    private var sample: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach([0.6, 1, 0.8, 0.45, 0.7], id: \.self) { width in
                Capsule().fill(.quaternary).frame(width: 130 * width, height: 6)
            }
        }
        .padding(14)
        .frame(width: 160, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topLeading) {
            Ellipse().stroke(.red, lineWidth: 2.5).frame(width: 120, height: 24).offset(x: 8, y: 19)
        }
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "arrow.up.left").font(.title2.bold()).foregroundStyle(.red).offset(x: -10, y: -6)
        }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        .accessibilityHidden(true)
    }

    private func reason(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func footer(isTrusted: Bool) -> some View {
        HStack {
            if isTrusted {
                Label("許可されました", systemImage: "checkmark.circle.fill").fontWeight(.semibold)
            } else {
                // macOS のダイアログが出て、そこからシステム設定を開ける
                Button("許可する…") {
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                }
            }
            Spacer()
            Button("はじめる", action: onClose).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
