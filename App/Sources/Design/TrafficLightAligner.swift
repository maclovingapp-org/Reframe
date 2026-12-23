import SwiftUI

/// Centres the window's real traffic lights in the taller console header.
struct TrafficLightAligner: NSViewRepresentable {
    var barHeight: CGFloat = Metrics.headerHeight

    func makeNSView(context: Context) -> AlignerView { AlignerView(barHeight: barHeight) }
    func updateNSView(_ view: AlignerView, context: Context) { view.align() }

    final class AlignerView: NSView {
        private let barHeight: CGFloat

        init(barHeight: CGFloat) {
            self.barHeight = barHeight
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            // AppKit puts the buttons back whenever it lays out the title bar.
            for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                         NSWindow.didExitFullScreenNotification, NSWindow.didChangeBackingPropertiesNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(align), name: name, object: window)
            }
            align()
        }

        override func layout() {
            super.layout()
            align()
        }

        @objc func align() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window.standardWindowButton(type), let bar = button.superview else { continue }
                let center = bar.isFlipped ? barHeight / 2 : bar.bounds.height - barHeight / 2
                // Never past the title bar's edge, where the button would stop taking clicks.
                let y = min(max(center - button.frame.height / 2, 0), bar.bounds.height - button.frame.height)
                if abs(button.frame.origin.y - y) > 0.5 { button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: y)) }
            }
        }
    }
}
