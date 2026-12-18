import XCTest
@testable import Meridian

/// Draws every brush on a ball for a person to look at. Skips unless `MERIDIAN_SCULPT_PICTURES` names a folder.
final class SculptPictureTests: XCTestCase {
    func testEveryBrushOnABall() throws {
        try XCTSkipIf(SculptFixtures.pictures == nil, "Set MERIDIAN_SCULPT_PICTURES to a folder to draw the pictures")
        let ball = try Sculpt(SculptFixtures.ball(96))
        let front = V3(0, 0, 1), up = V3(0, 1, 0), right = V3(1, 0, 0)
        // A wavy stroke across the front, a little above the middle, and a second straight one below.
        func wave(_ lift: Float) -> [BrushSample] {
            (0...16).map { i in
                let t = Float(i) / 16 * 1.2 - 0.6
                let n = normalized(front + right * t + up * (lift + 0.12 * sinf(t * 6)))
                return BrushSample(n, normal: n)
            }
        }
        for brush in SculptBrush.allCases {
            var sculpt = ball
            if [.smooth, .flatten, .fill, .scrape, .pinch, .restore, .nudge, .thumb, .twist, .snakeHook, .grab, .elastic].contains(brush) {
                // Something to work on: a ridge and a row of bumps.
                try sculpt.apply(SculptStroke(.draw, BrushStroke(samples: wave(0.25), radius: 0.12, strength: 1)))
                for k in -3...3 {
                    let n = normalized(front + right * (Float(k) * 0.17) - up * 0.3)
                    try sculpt.apply(SculptStroke(.draw, BrushStroke(samples: [BrushSample(n, normal: n)], radius: 0.09, strength: 1, spacing: 1.5)))
                }
                if brush != .restore { sculpt.keepForm() }
            }
            var stroke = SculptStroke(brush, BrushStroke(samples: wave(0.25), radius: 0.16, strength: 0.8))
            switch brush {
            case .grab, .elastic, .thumb, .twist:
                let a = normalized(front + up * 0.25), b = normalized(front + up * 0.25 + right * 0.18 + up * 0.1)
                stroke.stroke.samples = [BrushSample(a, normal: a), BrushSample(a + (b - a) * 0.5), BrushSample(b)]
                stroke.stroke.radius = 0.3
                stroke.stroke.strength = 1
            case .snakeHook:
                let a = normalized(front + up * 0.25)
                stroke.stroke.samples = (0...8).map { BrushSample(a + (a + right * 0.6 + up * 0.4) * (Float($0) * 0.06), normal: a) }
                stroke.stroke.radius = 0.2
                stroke.stroke.strength = 1
            case .restore, .smooth, .flatten, .fill, .scrape:
                stroke.stroke.samples = wave(0.25).filter { $0.position.x > -0.05 }
            default: break
            }
            try sculpt.apply(stroke)
            SculptFixtures.assertSound(sculpt, "\(brush)")
            try SculptFixtures.show(sculpt, "brush-\(brush.rawValue)", yaw: 0, pitch: -0.1, zoom: 1.6, target: V3(0, 0.1, 0.8), size: 384, raking: true)
        }
    }
}
