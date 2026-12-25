import SwiftUI
import UIKit

/// Carries the PiP controller's single AVSampleBufferDisplayLayer in the
/// SwiftUI hierarchy. The same layer is what iOS shows in the floating PiP
/// window, so it must stay attached to this host view while the app is alive.
struct SubtitlePiPPictureView: UIViewRepresentable {
    @ObservedObject var controller: SubtitlePiPController

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .black
        let display = controller.displayView
        display.removeFromSuperview()
        display.frame = host.bounds
        display.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(display)
        controller.attach()
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let display = controller.displayView
        if display.superview !== uiView {
            display.removeFromSuperview()
            display.frame = uiView.bounds
            display.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            uiView.addSubview(display)
        }
    }
}
