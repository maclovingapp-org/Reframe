import Testing
@testable import ReframeCore

@Suite("Timeline scale")
struct TimelineScaleTests {
    @Test func mapsBothWays() {
        let scale = TimelineScale(duration: 20, width: 800)
        #expect(scale.x(for: 5) == 200)
        #expect(scale.seconds(at: 200) == 5)
        #expect(scale.seconds(at: -40) == 0)
        #expect(scale.seconds(at: 9000) == 20)
    }

    @Test(arguments: [0.3, 8, 95, 3600, 40_000], [300.0, 900.0, 2400.0])
    func ticksStayReadable(duration: Double, width: Double) {
        let scale = TimelineScale(duration: duration, width: width)
        #expect(scale.x(for: scale.majorStep()) >= 71.9)
        #expect(scale.majorTicks().count <= Int(width / 72) + 1)
        #expect(scale.majorTicks().allSatisfy { $0 <= duration })
    }

    @Test(arguments: [0, -3, Double.nan, Double.infinity])
    func survivesMissingDurations(duration: Double) {
        let scale = TimelineScale(duration: duration, width: 500)
        #expect(scale.x(for: 0) == 0)
        #expect(scale.majorTicks().isEmpty == false)
    }
}
