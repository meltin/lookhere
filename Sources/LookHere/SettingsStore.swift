import Combine
import Foundation

/// 設定と設定ファイルを双方向に同期する。
/// 画面で変えればファイルに書き、ファイルが変われば読み直す
@MainActor
final class SettingsStore: ObservableObject {
    @Published var config = Config()
    /// ファイルを読めない、書けないときの説明。設定画面に出す
    @Published var fileError: String?

    let url: URL
    private var sources: [DispatchSourceFileSystemObject] = []
    private var saving: AnyCancellable?

    init(url: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/lookhere/config.json")) {
        self.url = url
        reload()
        save(config) // 初回はここで既定値のファイルができる
        watch()
        // スライダーを動かすたびに書かないよう、少し待ってから書く
        saving = $config.dropFirst().removeDuplicates()
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] config in
                self?.save(config)
                self?.watch()
            }
    }

    /// ファイルがなければ nil、読めなければ throw
    private func read() throws -> Config? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
    }

    private func reload() {
        do {
            if let loaded = try read() { config = loaded }
            fileError = nil
        } catch {
            fileError = "設定ファイルを読めません（直すまで保存しません）: \(error.localizedDescription)"
        }
    }

    private func save(_ config: Config) {
        do {
            // 読めないファイルは上書きしない（read が throw する）。手で書いた内容を消さないため。
            // 中身が同じなら書かない。手で整えた書式やキーの省略を崩さないため
            if try read() == config { return }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // シンボリックリンクなら、リンクを壊さずリンク先に書く
            try (encoder.encode(config) + Data("\n".utf8)).write(to: url.resolvingSymlinksInPath(), options: .atomic)
            fileError = nil
        } catch {
            if fileError == nil { fileError = "設定ファイルに書けません: \(error.localizedDescription)" }
        }
    }

    // フォルダーとファイルの両方を見る。置き換え（エディタや chezmoi）はフォルダー側、
    // 上書きはファイル側で気づく。置き換えで古い監視は切れるので、変化のたびに張り直す
    private func watch() {
        sources.forEach { $0.cancel() }
        sources = [url.deletingLastPathComponent(), url].compactMap { target in
            let descriptor = open(target.path, O_EVTONLY)
            guard descriptor >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.reload()
                    self?.watch()
                }
            }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            return source
        }
    }
}
