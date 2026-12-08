import CoreGraphics
import Testing
@testable import LookHere

@Test func arrowHeadWingsSitBehindTheTipOnBothSides() {
    let wings = arrowHead(from: .zero, to: CGPoint(x: 10, y: 0), length: 2)
    #expect(wings.count == 2)
    #expect(abs(wings[0].x - (10 - 2 * cos(.pi / 6))) < 1e-9)
    #expect(abs(wings[0].x - wings[1].x) < 1e-9)
    #expect(abs(wings[0].y + wings[1].y) < 1e-9)
    #expect(abs(abs(wings[0].y) - 1) < 1e-9)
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
    #expect(fadeOpacity(age: 0) == 1)
    #expect(fadeOpacity(age: 1.5) == 1)
    #expect(abs(fadeOpacity(age: 1.75) - 0.5) < 1e-9)
    #expect(fadeOpacity(age: 2) == 0)
    #expect(fadeOpacity(age: 10) == 0)
}
