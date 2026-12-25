import SwiftUI
import UIKit
import ReplayKit

/// A tiny hidden system broadcast picker. The visible SwiftUI button in the
/// home screen increments `trigger`; this wrapper then invokes the picker's
/// internal button so the system "start broadcast" sheet appears.
///
/// The extension identifier must be the host app's bundle identifier plus
/// ".broadcast". Keep it aligned with the DanmuBroadcast target in project.yml.
struct SystemBroadcastPicker: UIViewRepresentable {
    let trigger: Int
    let preferredExtension: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(initialTrigger: trigger)
    }

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 4, height: 4))
        picker.preferredExtension = preferredExtension
        picker.showsMicrophoneButton = false
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        guard trigger != context.coordinator.lastTrigger else { return }
        context.coordinator.lastTrigger = trigger
        DispatchQueue.main.async {
            uiView.layoutIfNeeded()
            if let button = Self.findButton(in: uiView) {
                button.sendActions(for: .touchUpInside)
            }
        }
    }

    private static func findButton(in view: UIView) -> UIButton? {
        if let button = view as? UIButton { return button }
        for subview in view.subviews {
            if let found = findButton(in: subview) { return found }
        }
        return nil
    }

    final class Coordinator {
        var lastTrigger: Int

        init(initialTrigger: Int) {
            lastTrigger = initialTrigger
        }
    }
}
