import CoreGraphics

/// クリックした場所ではじける線。一辺 2r の正方形の中心から広がる。端の丸い線で描く。
/// 手描きに見えるよう、線の長さと向き、点と十字の場所をわざと不ぞろいにしてある
func clickBurstPath(radius r: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let at = { (distance: CGFloat, degrees: CGFloat) in
        CGPoint(x: r + r * distance * cos(degrees * .pi / 180), y: r + r * distance * sin(degrees * .pi / 180))
    }
    // 中心を空けた 8 本の線（向き、内側の端、外側の端）。左右が長く、斜めは短い
    let rays: [(CGFloat, CGFloat, CGFloat)] = [
        (2, 0.3, 0.8), (42, 0.36, 0.6), (92, 0.22, 0.6), (136, 0.36, 0.56),
        (184, 0.2, 0.72), (212, 0.3, 0.56), (270, 0.3, 0.7), (306, 0.3, 0.52),
    ]
    rays.forEach { degrees, inner, outer in
        path.move(to: at(inner, degrees))
        path.addLine(to: at(outer, degrees))
    }
    // 外に散らす点（向き、中心からの遠さ）
    let dots: [(CGFloat, CGFloat)] = [(76, 0.86), (122, 0.84), (200, 0.9), (318, 0.86), (345, 0.9)]
    dots.forEach { degrees, distance in
        // ごく短い線は、丸い端で点になる。長さ 0 だと描かれないことがある
        let p = at(distance, degrees)
        path.move(to: p)
        path.addLine(to: CGPoint(x: p.x + 0.01, y: p.y))
    }
    // 十字
    let crosses: [(CGFloat, CGFloat)] = [(22, 0.82), (50, 1), (226, 1)]
    let arm = r * 0.09
    crosses.forEach { degrees, distance in
        let p = at(distance, degrees)
        path.move(to: CGPoint(x: p.x - arm, y: p.y))
        path.addLine(to: CGPoint(x: p.x + arm, y: p.y))
        path.move(to: CGPoint(x: p.x, y: p.y - arm))
        path.addLine(to: CGPoint(x: p.x, y: p.y + arm))
    }
    return path
}
