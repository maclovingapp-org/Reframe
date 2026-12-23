import SwiftUI

/// Region colours, dealt out in order as videos are opened.
enum TrackPalette {
    private static let colors: [Color] = [.regionGreen, .regionGold, .regionPurple, .regionBlue, .regionTeal]

    static func color(_ index: Int) -> Color { colors[index % colors.count] }
}
