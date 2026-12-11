import CoreGraphics
import Testing
@testable import LookHere

@Test func arrowOutlineIsSymmetricAndEndsAtTheTip() {
    let outline = arrowOutline(from: .zero, to: CGPoint(x: 100, y: 0), width: 4, startHead: false, endHead: true)
    #expect(outline.count == 8)
    #expect(outline.contains(CGPoint(x: 100, y: 0)))
    // 軸の上下で対称
    #expect(abs(outline.map(\.y).reduce(0, +)) < 1e-9)
    // 短い矢印でも、三角が始点より後ろへはみ出さない
    #expect(arrowOutline(from: .zero, to: CGPoint(x: 6, y: 0), width: 10, startHead: true, endHead: true).allSatisfy { $0.x >= 0 && $0.x <= 6 })
    #expect(arrowOutline(from: .zero, to: .zero, width: 4, startHead: false, endHead: true).isEmpty)
    // 長く引くほど三角は大きくなり、太さの 7 倍で止まる
    func headWidth(_ length: CGFloat) -> CGFloat {
        arrowOutline(from: .zero, to: CGPoint(x: length, y: 0), width: 4, startHead: false, endHead: true).map(\.y).max() ?? 0
    }
    #expect(headWidth(100) < headWidth(200))
    #expect(headWidth(400) == headWidth(800))
}

// 内蔵 1512×982 の上に、外付け 2048×1152 が (-211, 982) にある配置
@Test func tapPointsMapOntoBothScreens() {
    let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let external = CGRect(x: -211, y: 982, width: 2048, height: 1152)
    // 内蔵の左上の角は、タップでは (0, 0)
    #expect(cocoaPoint(fromTap: .zero, primaryHeight: 982) == CGPoint(x: 0, y: 982))
    #expect(builtIn.contains(cocoaPoint(fromTap: CGPoint(x: 700, y: 400), primaryHeight: 982)))
    // 外付けは内蔵の上にあるので、タップでは y が負になる
    let onExternal = cocoaPoint(fromTap: CGPoint(x: -100, y: -500), primaryHeight: 982)
    #expect(onExternal == CGPoint(x: -100, y: 1482))
    #expect(external.contains(onExternal) && !builtIn.contains(onExternal))
}

@Test func shiftSquaresShapesAndStraightensLines() {
    #expect(constrainedPoint(tool: .rectangle, start: .zero, point: CGPoint(x: 30, y: -10)) == CGPoint(x: 30, y: -30))
    // ほぼ水平の線は、長さを保ったまま水平になる
    let end = constrainedPoint(tool: .pen, start: .zero, point: CGPoint(x: 100, y: 5))
    #expect(abs(end.y) < 1e-9 && abs(end.x - hypot(100, 5)) < 1e-9)
}

@Test func fadeOpacityHoldsThenFadesToZero() {
    #expect(fadeOpacity(age: 0, hold: 3) == 1)
    #expect(fadeOpacity(age: 3, hold: 3) == 1)
    #expect(abs(fadeOpacity(age: 3.25, hold: 3) - 0.5) < 1e-9)
    #expect(fadeOpacity(age: 3.5, hold: 3) == 0)
    #expect(fadeOpacity(age: 10, hold: 3) == 0)
    // 秒数を延ばすと、その分だけ長く残る
    #expect(fadeOpacity(age: 10, hold: 10) == 1)
}

@Test func stickPutsTheFingertipOnTheCursor() {
    let size = CGSize(width: 1440, height: 900)
    // 右下の隅だけは、根元が近すぎて手が収まらないので、指先が行き過ぎる（tinyhand も同じ）
    for tip in [CGPoint(x: 700, y: 450), CGPoint(x: 5, y: 890), CGPoint(x: 1430, y: 300), CGPoint(x: 700, y: 0)] {
        // 根元が遅れて、落ち着く場所からずれていても、指先は合う
        let pose = stickPose(tip: tip, gripX: stickGripTarget(tipX: tip.x, width: size.width) - 200, in: size, handLength: 144)
        // 根元から見た指先（棒の軸からのずれ、棒と手の長さ）を回すと、指す場所に来る
        let x = (StickArt.tipX - StickArt.rodX) * pose.width, y = pose.rodLength + 144
        let reached = CGPoint(x: pose.grip.x + x * cos(pose.rotation) - y * sin(pose.rotation), y: pose.grip.y + x * sin(pose.rotation) + y * cos(pose.rotation))
        #expect(hypot(reached.x - tip.x, reached.y - tip.y) < 1e-6)
    }
}
