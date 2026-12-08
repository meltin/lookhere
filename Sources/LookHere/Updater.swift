import AppKit
import Sparkle

/// GitHub Releases から Sparkle で更新する。1日1回の自動確認と、メニューからの手動確認。
/// .app になっていない実行（swift run やテスト）には更新する対象がないので、何もしない
@MainActor
final class Updater: NSObject {
    private var controller: SPUStandardUpdaterController?

    override init() {
        super.init()
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
    }

    func checkForUpdates() {
        // Dock に出ないアプリの窓は、アプリを手前にしないと前に出ない
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }
}

extension Updater: @preconcurrency SPUStandardUserDriverDelegate {
    // LookHere は裏で動くので、そのままだと Sparkle の窓が使用中のアプリの後ろに出る。
    // 自動確認で更新が見つかったときは、窓を出す時点で手前に持ってくる
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        guard handleShowingUpdate, !state.userInitiated else { return }
        NSApp.activate()
    }
}
