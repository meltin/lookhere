import AppKit

struct Stroke {
    let tool: Tool
    var points: [CGPoint]
    // 描き始めたときの設定を持つ。あとで設定を変えても、描いた線は変わらない
    var color: NSColor
    var width: CGFloat
    // 四角と楕円を塗りつぶすか
    var isFilled = false
    // 番号の目印に書く数
    var number = 0
    // テキストの中身
    var text = ""
    // 矢印の三角を付ける端
    var startHead = false
    var endHead = false
    // ぼかしの見た目と強さ
    var mosaic = MosaicLook(style: .blur, strength: 8)
    // テキストと番号を、つまみで引き伸ばした倍率。太さ（5 段階）は変えずに、見た目だけ大きくする
    var scale: CGFloat = 1
    // 選択ツールで回した角度（ラジアン、反時計回り）。囲む四角の中心で回す。points は回す前のまま持つ
    var rotation: CGFloat = 0
    // 描き終えた時刻。自動で消えるものは、ここからの経過で薄くなる
    var finishedAt: Date?
    // 自動で消えるか。描いたときの設定で決まり、あとで設定を変えても変わらない
    var fades = false
}

/// ぼかしの見た目（ぼかし・モザイク）と強さ（pt）。同じ組み合わせのぼかしは、同じ画像から切り抜く
struct MosaicLook: Hashable {
    var style: Config.MosaicStyle
    var strength: CGFloat
}

/// イベントタップの座標（主画面の左上が原点、下向き）を AppKit の画面座標（主画面の左下が原点、上向き）にする
func cocoaPoint(fromTap point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
    CGPoint(x: point.x, y: primaryHeight - point.y)
}

/// 撮影の頼み方。座標は描画面の中の位置
enum CaptureRequest {
    case area(CGRect)
    case window(at: CGPoint)
}

/// Shift を押している間の終点。四角と楕円は縦横の長さを揃え、線と矢印は 15 度刻みのまっすぐな線にする
func constrainedPoint(tool: Tool, start: CGPoint, point: CGPoint) -> CGPoint {
    let dx = point.x - start.x, dy = point.y - start.y
    switch tool {
    case .counter, .select, .text, .capture:
        return point
    case .rectangle, .filledRectangle, .ellipse, .spotlight, .mosaic:
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
    case .pen, .highlighter, .arrow:
        let step = CGFloat.pi / 12
        let angle = (atan2(dy, dx) / step).rounded() * step
        let length = hypot(dx, dy)
        return CGPoint(x: start.x + length * cos(angle), y: start.y + length * sin(angle))
    }
}

/// 矢印の輪郭。三角のある端へ向かって軸が太くなる。三角と軸は、長く引くほど大きくなる（三角の長さは太さの 3.5〜7 倍、幅は軸のおよそ 3 倍）。短い矢印では縮む
func arrowOutline(from start: CGPoint, to end: CGPoint, width: CGFloat, startHead: Bool, endHead: Bool) -> [CGPoint] {
    let length = hypot(end.x - start.x, end.y - start.y)
    guard length > 0 else { return [] }
    let along = CGPoint(x: (end.x - start.x) / length, y: (end.y - start.y) / length)
    let headLength = min(max(width * 3.5, min(length * 0.13, width * 7)), length / (startHead && endHead ? 2.2 : 1.5))
    let headHalf = headLength * 0.42
    let shaftHalf = min(max(width * 0.5, headHalf * 0.34), headHalf * 0.45)
    // 三角が片方だけなら、反対の端は細くする
    let startHalf = endHead && !startHead ? shaftHalf * 0.3 : shaftHalf
    let endHalf = startHead && !endHead ? shaftHalf * 0.3 : shaftHalf
    func point(_ distance: CGFloat, _ offset: CGFloat) -> CGPoint {
        CGPoint(x: start.x + along.x * distance - along.y * offset, y: start.y + along.y * distance + along.x * offset)
    }
    // 片側を始点から終点へたどり、反対側を折り返す
    let side: [(CGFloat, CGFloat)] =
        (startHead ? [(0, 0), (headLength, headHalf), (headLength, shaftHalf)] : [(0, startHalf)])
        + (endHead ? [(length - headLength, shaftHalf), (length - headLength, headHalf), (length, 0)] : [(length, endHalf)])
    return side.map { point($0.0, $0.1) } + side.reversed().map { point($0.0, -$0.1) }
}

/// 点から折れ線までの最短距離。線や矢印をクリックで選ぶときの当たり判定に使う
func distance(from point: CGPoint, toPolyline points: [CGPoint]) -> CGFloat {
    guard let first = points.first else { return .infinity }
    return zip(points, points.dropFirst()).map { a, b -> CGFloat in
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared == 0 ? 0 : min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared, 0), 1)
        return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy))
    }.min() ?? hypot(point.x - first.x, point.y - first.y)
}

/// 自動で消えるものの不透明度。描き終えて hold 秒はそのまま、そこから 0.5 秒で消える
func fadeOpacity(age: TimeInterval, hold: TimeInterval) -> Double {
    max(0, min(1, (hold + 0.5 - age) / 0.5))
}

/// 指示棒の絵（Resources/hand_glove.png。tinyhand のもの）の中の場所。画像の幅と高さに対する割合で、縦は上から測る。
/// tinyhand は読み込むたびに測るが、絵は 1 枚だけなので、測った値を書いておく
enum StickArt {
    static let aspect: CGFloat = 1024.0 / 1536
    // 指先、手首（手と棒の境目）、棒の端
    static let tip: CGFloat = 0.0944, wrist: CGFloat = 0.4518, rodEnd: CGFloat = 0.9525
    // 指先と棒の、横の位置
    static let tipX: CGFloat = 0.4614, rodX: CGFloat = 0.5132
}

/// 指示棒の根元が落ち着く、横の位置。指す場所より右。根元は遅れてここへ寄るので、動かすと棒が振れる
func stickGripTarget(tipX: CGFloat, width: CGFloat) -> CGFloat {
    min(max(tipX + 0.3 * width, 0.15 * width), 1.05 * width)
}

/// 指示棒の置き方。棒の根元（画面の下の外。横の位置は gripX）を軸に回して、指先をちょうど tip に合わせる。
/// 棒は根元から手首までの長さに伸ばす。手は伸ばさない
func stickPose(tip: CGPoint, gripX: CGFloat, in size: CGSize, handLength: CGFloat) -> (grip: CGPoint, rotation: CGFloat, rodLength: CGFloat, width: CGFloat) {
    let grip = CGPoint(x: gripX, y: -0.12 * size.height)
    let width = handLength / (StickArt.wrist - StickArt.tip) * StickArt.aspect
    // 指先は棒の軸から少し横にずれている。その分だけ傾けて、指先を合わせる
    let offset = (StickArt.tipX - StickArt.rodX) * width
    let dx = tip.x - grip.x, dy = tip.y - grip.y
    let rodLength = max(0.05 * size.height, sqrt(max(0, dx * dx + dy * dy - offset * offset)) - handLength)
    return (grip, atan2(dy, dx) - atan2(rodLength + handLength, offset), rodLength, width)
}
