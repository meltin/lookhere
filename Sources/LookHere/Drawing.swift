import AppKit

struct Stroke {
    let tool: Tool
    let points: [CGPoint]
    // 描き始めたときの設定を持つ。あとで設定を変えても、描いた線は変わらない
    let color: NSColor
    let width: CGFloat
    // 描き終えた時刻。自動で消える線は、ここからの経過で薄くなる
    var finishedAt: Date?
}

/// イベントタップの座標（主画面の左上が原点、下向き）を AppKit の画面座標（主画面の左下が原点、上向き）にする
func cocoaPoint(fromTap point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
    CGPoint(x: point.x, y: primaryHeight - point.y)
}

/// 矢じりの左右の羽の先。矢の先端 `to` と合わせて三角形になる
func arrowHead(from: CGPoint, to: CGPoint, length: CGFloat) -> [CGPoint] {
    let angle = atan2(to.y - from.y, to.x - from.x)
    return [-CGFloat.pi / 6, CGFloat.pi / 6].map { spread in
        CGPoint(x: to.x - length * cos(angle + spread), y: to.y - length * sin(angle + spread))
    }
}

/// 自動で消える線の不透明度。描き終えて 1.5 秒はそのまま、そこから 0.5 秒で消える
func fadeOpacity(age: TimeInterval) -> Double {
    max(0, min(1, (2.0 - age) / 0.5))
}
