import Foundation

/// Maps seconds to points on the timeline and picks readable ruler steps.
public struct TimelineScale: Equatable, Sendable {
    public let duration: Double
    public let width: Double

    /// `duration` is the length shown across `width`.
    public init(duration: Double, width: Double) {
        self.duration = duration.isFinite && duration > 0 ? duration : 1
        self.width = width.isFinite && width > 0 ? width : 1
    }

    public func x(for seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return seconds / duration * width
    }

    public func seconds(at x: Double) -> Double {
        min(max(x / width * duration, 0), duration)
    }

    private static let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]

    /// Seconds between labelled ticks, at least `minimumSpacing` points apart.
    public func majorStep(minimumSpacing: Double = 72) -> Double {
        let needed = minimumSpacing / width * duration
        return Self.steps.first { $0 >= needed } ?? (needed / 3600).rounded(.up) * 3600
    }

    /// Times of the labelled ticks, starting at zero.
    public func majorTicks(minimumSpacing: Double = 72) -> [Double] {
        let step = majorStep(minimumSpacing: minimumSpacing)
        return (0...Int(duration / step)).map { Double($0) * step }
    }
}
