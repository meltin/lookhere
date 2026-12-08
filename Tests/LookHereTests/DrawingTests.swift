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

@Test func fadeOpacityHoldsThenFadesToZero() {
    #expect(fadeOpacity(age: 0) == 1)
    #expect(fadeOpacity(age: 1.5) == 1)
    #expect(abs(fadeOpacity(age: 1.75) - 0.5) < 1e-9)
    #expect(fadeOpacity(age: 2) == 0)
    #expect(fadeOpacity(age: 10) == 0)
}
