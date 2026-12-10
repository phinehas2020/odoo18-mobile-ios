import SwiftUI
import UIKit

/// The message box. A real `UITextView`, because SwiftUI's multi-line `TextField` can put text
/// back after it is cleared: the keyboard finishes an autocorrection or dictation a moment after
/// Send and writes the old text into the field again. Here the text view is the single owner of
/// what is typed, and clearing it also resets the keyboard.
struct ChatComposerField: UIViewRepresentable {
    @Binding var text: String
    var maxLines = 6
    /// Change this to put the cursor in the box, at the end of the text, and open the keyboard.
    var focusRequest = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.showsVerticalScrollIndicator = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.text = text
        view.accessibilityIdentifier = "chat.composer"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async {
                view.becomeFirstResponder()
                view.selectedRange = NSRange(location: (view.text as NSString).length, length: 0)
            }
        }
        guard view.text != text else { return }
        // The screen changed the text: sent, or a saved draft restored. Replacing it here also
        // drops whatever the keyboard was still about to insert.
        context.coordinator.applying = true
        if view.markedTextRange != nil { view.unmarkText() }
        view.text = text
        view.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        context.coordinator.applying = false
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let line = uiView.font?.lineHeight ?? 22
        let padding = uiView.textContainerInset.top + uiView.textContainerInset.bottom
        let tallest = ceil(line * CGFloat(maxLines) + padding)
        let scrolls = fitted > tallest + 0.5
        if uiView.isScrollEnabled != scrolls {
            // Past the last line the box stops growing and scrolls instead.
            DispatchQueue.main.async { uiView.isScrollEnabled = scrolls }
        }
        return CGSize(width: width, height: min(max(ceil(fitted), ceil(line + padding)), tallest))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ChatComposerField
        var applying = false
        var focusRequest = 0
        init(_ parent: ChatComposerField) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            // While the screen is replacing the text, nothing the keyboard reports may undo it.
            guard !applying else { return }
            if parent.text != textView.text { parent.text = textView.text }
            textView.invalidateIntrinsicContentSize()
        }
    }
}
