import Testing
@testable import CuratorCore

@Test func spacingScaleIsStrictlyIncreasing() {
    let s = SpaceScale.all
    #expect(s.count == 10)
    #expect(zip(s, s.dropFirst()).allSatisfy { $0 < $1 })
    #expect(s.allSatisfy { $0 > 0 && $0.rounded() == $0 })
}

@Test func radiusScaleIsStrictlyIncreasing() {
    let r = RadiusScale.all
    #expect(zip(r, r.dropFirst()).allSatisfy { $0 < $1 })
}

@Test func springsMatchTheSpec() {
    #expect(MotionToken.arrive.curve == .spring(duration: 0.45, bounce: 0.15))
    #expect(MotionToken.settle.curve == .smooth(duration: 0.5))
    #expect(MotionToken.drop.curve == .smooth(duration: 0.45))
    #expect(MotionToken.stack.curve == .snappy(duration: 0.4))
    #expect(MotionToken.quick.curve == .snappy(duration: 0.2))
    for token in [MotionToken.arrive, .settle, .drop, .stack, .quick] { #expect(token.curve.isSpring) }
}

@Test func nothingFallingAwayBounces() {
    // A dropped photo must not bounce back up: `drop` is a spring without bounce.
    #expect(MotionToken.drop.curve == .smooth(duration: 0.45))
    if case let .spring(_, bounce) = MotionToken.arrive.curve { #expect(bounce > 0 && bounce < 0.3) }
}

@Test func reducedMotionIsNeverASpring() {
    for token in MotionToken.allCases {
        if let r = token.reduced { #expect(!r.isSpring) }
        #expect(token.curve(reduceMotion: true) == token.reduced)
        #expect(token.curve(reduceMotion: false) == token.curve)
    }
    #expect(MotionToken.arrive.reduced == .easeInOut(duration: 0.15))
    #expect(MotionToken.ambient.reduced == nil)
}
