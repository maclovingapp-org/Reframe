import MaclovingOnboarding
import SwiftUI

/// Reframe's first-run onboarding, drawn by the shared Macloving template. Reframe needs no
/// permissions (videos are opened through the Open panel or by dropping them), so it is three
/// short pages: what it does, how a crop works, and how to start.
@OnboardingBuilder
func reframeOnboardingPages() -> [OnboardingPage] {
    OnboardingPage.welcome(
        title: MaclovingOnboarding.welcomeTitle,
        message: "Crop a video to any shape and export a new file. Your original is never changed.",
        items: [
            OnboardingItem(symbol: "film.stack", title: "Opens almost any video",
                           detail: "MP4, MOV, MKV, WebM, AVI, MXF and more."),
            OnboardingItem(symbol: "lock.shield", title: "Stays on your Mac",
                           detail: "Videos are processed here and never uploaded."),
        ]
    )
    OnboardingPage.features(
        title: "Crop in three steps",
        symbol: OnboardingSymbol("crop"),
        items: [
            OnboardingItem(symbol: "plus.rectangle.on.rectangle", title: "Open a video",
                           detail: "Drop it on the window or press ⌘O. Add several to crop them in one batch."),
            OnboardingItem(symbol: "aspectratio", title: "Pick a shape",
                           detail: "Drag the handles, or choose a ratio such as 1:1, 9:16 or 16:9 in the inspector."),
            OnboardingItem(symbol: "square.and.arrow.up", title: "Export",
                           detail: "Press ⌘E and choose MP4, MOV or MKV, the codec and the size."),
        ]
    )
    OnboardingPage.done(
        title: "Ready to crop",
        message: "Press ⌘1 to see the whole frame and ⌘2 to see only what you keep.",
        items: [
            OnboardingItem(symbol: "gearshape", title: "Export defaults are in Settings",
                           detail: "Choose your usual format, codec and quality once."),
            OnboardingItem(symbol: "questionmark.circle", title: "See this again from Help",
                           detail: "Help › \(MaclovingOnboarding.welcomeTitle)."),
        ],
        finishTitle: "Start Cropping"
    )
}
