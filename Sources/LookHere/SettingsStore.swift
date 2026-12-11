import Combine
import Foundation

/// 設定と設定ファイルを双方向に同期する。
/// 画面で変えればファイルに書き、ファイルが変われば読み直す
@MainActor
final class SettingsStore: ObservableObject {
    @Published var config = Config()
    /// ファイルを読めない、書けないときの説明。設定画面に出す
    @Published var fileError: String?
    /// 設定の画面で、ショートカットにするキーを待っている間。その間の Esc は、窓を閉じずに記録をやめる
    var isRecordingShortcut = false

    let url: URL
    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var saving: AnyCancellable?
    /// 最後にファイルで見た（または書いた）内容
    private var onDisk: Config?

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
            if let loaded = try read() {
                onDisk = loaded
                config = loaded
            }
            fileError = nil
        } catch {
            fileError = "設定ファイルを読めません（直すまで保存しません）: \(error.localizedDescription)"
        }
    }

    private func save(_ config: Config) {
        do {
            // ファイルから読んだ内容そのものなら書かない。手で整えた書式やキーの省略を崩さず、
            // 遅れて走る保存が、その間に手で書き換えられた新しい内容を古い内容で潰すこともない
            if config == onDisk { return }
            // 読めないファイルは上書きしない（read が throw する）。手で書いた内容を消さないため
            let current = try read()
            // 監視が変更を取りこぼしていて、知らないうちにファイルが変わっていたら、ファイルを優先する。
            // 古い内容のまま全体を書くと、手で直した項目を元に戻してしまう
            if let current, current != onDisk {
                onDisk = current
                self.config = current
                return
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // シンボリックリンクなら、リンクを壊さずリンク先に書く
            try (encoder.encode(config) + Data("\n".utf8)).write(to: url.resolvingSymlinksInPath(), options: .atomic)
            onDisk = config
            fileError = nil
        } catch {
            if fileError == nil { fileError = "設定ファイルに書けません: \(error.localizedDescription)" }
        }
    }

    // フォルダーとファイルの両方を見る。置き換え（エディタや chezmoi）はフォルダー側、
    // 上書きはファイル側で気づく。フォルダーの監視は張りっぱなしにし、置き換えで切れる
    // ファイルの監視だけを張り直す。張り直してから読むので、その間の変更も取りこぼさない
    private func watch() {
        if directorySource == nil {
            directorySource = makeSource(url.deletingLastPathComponent())
        }
        fileSource?.cancel()
        fileSource = makeSource(url)
    }

    private func makeSource(_ target: URL) -> DispatchSourceFileSystemObject? {
        let descriptor = open(target.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.watch()
                self?.reload()
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }
}
