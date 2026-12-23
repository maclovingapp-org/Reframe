import CoreMedia
import ReframeCore
import SwiftUI

/// Spacing, radii and typography tokens. Everything in the UI is built from these.
enum Space {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    static let xxxl: CGFloat = 48
}

enum Radius {
    static let small: CGFloat = 6
}

/// Sizes of the window: a header with the transport, side panels, the canvas with its timeline, and a bottom
/// bar, separated by black gaps.
enum Metrics {
    static let headerHeight: CGFloat = 52
    static let toolRowHeight: CGFloat = 46
    static let bottomBarHeight: CGFloat = 48
    /// Black gap between panes.
    static let paneGap: CGFloat = 3
    static let controlHeight: CGFloat = 30
    static let controlRadius: CGFloat = 5
    /// Room for the traffic lights at the leading edge of the header.
    static let trafficLightsWidth: CGFloat = 80
    static let sidebarWidth: CGFloat = 240
    static let inspectorWidth: CGFloat = 272
    static let rulerHeight: CGFloat = 46
    static let regionHeight: CGFloat = 76
    static let regionRadius: CGFloat = 4

    // Settings
    static let settingsTopInset: CGFloat = 46
    static let sidebarInset: CGFloat = 12
    static let sidebarRowHeight: CGFloat = 28
    static let sidebarRowRadius: CGFloat = 5
    static let sidebarIconColumn: CGFloat = 18
}

/// Interface type: the system font in a few sizes.
extension Font {
    /// Time and pixel values use fixed-width digits so they don't wobble.
    static let numeric = Font.body.monospacedDigit()
    static let numericSecondary = Font.subheadline.monospacedDigit()
    /// The large time in the header display.
    static let displayTime = Font.system(size: 20).monospacedDigit()
    static let rulerNumber = Font.system(size: 12, weight: .medium).monospacedDigit()
    static let regionName = Font.system(size: 11, weight: .medium)
    static let rowDetail = Font.system(size: 10).monospacedDigit()
}

/// The palette, sampled from the Logic Pro for iPad screenshots the owner supplied. The window is always dark.
extension Color {
    private init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// Gaps between panes, and the window itself.
    static let consoleGap = Color.black
    static let consoleBar = Color(hex: 0x222225)
    static let toolRow = Color(hex: 0x1C1C1E)
    static let consolePane = Color(hex: 0x151517)
    static let consoleRow = Color(hex: 0x262629)
    static let panelFooter = Color(hex: 0x1D1D1F)
    static let canvasBackground = Color(hex: 0x0E0E0F)
    static let hairline = Color(hex: 0x2C2C2F)

    static let controlFill = Color(hex: 0x27262A)
    static let controlHover = Color(hex: 0x36363B)
    static let controlOn = Color(hex: 0x47474D)
    /// Switched-on panes in the bottom bar: light, with a dark icon.
    static let paneOn = Color(hex: 0xAEAEB2)
    static let hoverFill = Color.white.opacity(0.08)

    static let playGreen = Color(hex: 0x029C33)
    static let loopYellow = Color(hex: 0xB89400)
    static let rulerYellow = Color(hex: 0xE1AD01)
    static let gridPurple = Color(hex: 0x983CB9)
    static let levelGreen = Color(hex: 0x31D158)
    static let actionBlue = Color(hex: 0x0A84FF)
    static let alertRed = Color(hex: 0xFF453A)
    static let playheadGray = Color(hex: 0xC5CAD0)

    static let displayFill = Color(hex: 0x0D1012)
    static let displayText = Color(hex: 0xCBE4FF)

    static let regionGreen = Color(hex: 0x1AA231)
    static let regionGold = Color(hex: 0xCAA50F)
    static let regionPurple = Color(hex: 0x5F40D6)
    static let regionBlue = Color(hex: 0x376FAB)
    static let regionTeal = Color(hex: 0x1BA4A4)
}

enum Format {
    /// SMPTE-style timecode HH:MM:SS:FF.
    static func timecode(_ time: CMTime, fps: Double) -> String {
        guard time.isNumeric, time.seconds.isFinite else { return "00:00:00:00" }
        let seconds = max(0, time.seconds)
        let rate = max(1, Int(fps.rounded()))
        let total = Int(seconds)
        let frames = min(rate - 1, Int(((seconds - Double(total)) * fps).rounded(.down)))
        return [total / 3600, (total / 60) % 60, total % 60, frames].map(padded).joined(separator: ":")
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        let total = Int(seconds.rounded())
        return total >= 3600 ? "\(total / 3600):\(padded((total / 60) % 60)):\(padded(total % 60))" : "\(total / 60):\(padded(total % 60))"
    }

    private static func padded(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

    static func frameRate(_ fps: Double) -> String {
        if abs(fps - fps.rounded()) < 0.01 { return "\(Int(fps.rounded())) fps" }
        return "\(fps.formatted(.number.precision(.fractionLength(0...3)))) fps"
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func remaining(_ seconds: TimeInterval?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let f = DateComponentsFormatter()
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .abbreviated
        return f.string(from: seconds).map { "About \($0) remaining" }
    }
}
