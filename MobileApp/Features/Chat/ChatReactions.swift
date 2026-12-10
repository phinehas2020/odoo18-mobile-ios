import SwiftUI
import UIKit

/// Lays chips out left to right and wraps to the next line when the row is full.
struct ChatFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = arrange(subviews, width: bounds.width)
        for (subview, origin) in zip(subviews, placed.origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), origins)
    }
}

/// Lets a table cell be as wide as its text, up to a limit, and wrap beyond it. Unlike
/// `frame(maxWidth:)`, it reports the wrapped height when the table asks for its natural size,
/// so rows with long cells do not run into each other.
struct ChatCappedWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let cell = subviews.first else { return .zero }
        return cell.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? limit, limit), height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// The reactions under a message: one chip per emoji with its count, then a chip to add another.
struct ChatReactionBar: View {
    let reactions: [ChatReaction]
    /// Tapping a reaction shows who it is from.
    let show: (String) -> Void
    let addReaction: () -> Void
    @ScaledMetric(relativeTo: .footnote) private var chipHeight: CGFloat = 30

    var body: some View {
        ChatFlowLayout(spacing: 6) {
            ForEach(reactions) { reaction in
                Button { show(reaction.emoji) } label: {
                    HStack(spacing: 5) {
                        Text(reaction.emoji).font(.subheadline)
                        Text("\(reaction.count)")
                            .font(.footnote.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(reaction.mine ? WorkplaceTheme.accent : Color.secondary)
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: chipHeight)
                    .background(reaction.mine ? WorkplaceTheme.accent.opacity(0.14) : Color(uiColor: .secondarySystemFill), in: Capsule())
                    .overlay { Capsule().strokeBorder(reaction.mine ? WorkplaceTheme.accent.opacity(0.55) : Color.clear, lineWidth: 1) }
                    .contentShape(Capsule())
                }
                .buttonStyle(ChatChipStyle())
                .accessibilityLabel(label(for: reaction))
                .accessibilityHint("Shows who reacted")
                .accessibilityAddTraits(reaction.mine ? .isSelected : [])
            }
            Button(action: addReaction) {
                Image(systemName: "face.smiling")
                    .symbolVariant(.none)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: chipHeight)
                    .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(ChatChipStyle())
            .accessibilityLabel("Add a reaction")
        }
        .animation(.snappy(duration: 0.2), value: reactions)
    }

    private func label(for reaction: ChatReaction) -> String {
        let who = reaction.names.isEmpty ? "" : ", " + reaction.names.joined(separator: ", ")
        return "\(reaction.emoji), \(reaction.count)\(who)"
    }
}

struct ChatChipStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// Emoji drawn as pictures, for the row of quick reactions in a message's menu. Menus tint plain
/// text and symbols; a full-color image is shown as it is.
enum ChatEmojiImage {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(_ emoji: String, side: CGFloat = 30) -> UIImage {
        if let hit = cache.object(forKey: emoji as NSString) { return hit }
        let font = UIFont.systemFont(ofSize: side * 0.82)
        let text = emoji as NSString
        let size = text.size(withAttributes: [.font: font])
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: [.font: font])
        }.withRenderingMode(.alwaysOriginal)
        cache.setObject(image, forKey: emoji as NSString)
        return image
    }
}

/// Brings up the system emoji keyboard to pick any emoji as a reaction, with its search, skin
/// tones and recently used. It is an invisible text field: the first emoji typed is the choice.
struct ChatEmojiKeyboard: UIViewRepresentable {
    @Binding var isActive: Bool
    let onPick: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EmojiField {
        let field = EmojiField()
        field.delegate = context.coordinator
        field.tintColor = .clear
        field.textColor = .clear
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.isAccessibilityElement = false
        field.inputAccessoryView = context.coordinator.makeBar()
        return field
    }

    func updateUIView(_ field: EmojiField, context: Context) {
        context.coordinator.parent = self
        if isActive, !field.isFirstResponder {
            DispatchQueue.main.async { if self.isActive, field.window != nil { field.becomeFirstResponder() } }
        } else if !isActive, field.isFirstResponder {
            DispatchQueue.main.async { field.resignFirstResponder() }
        }
    }

    /// A text field that always opens on the emoji keyboard.
    final class EmojiField: UITextField {
        override var textInputContextIdentifier: String? { "chat.reaction" }
        override var textInputMode: UITextInputMode? {
            UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
        }
        override func caretRect(for position: UITextPosition) -> CGRect { .zero }
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ChatEmojiKeyboard
        init(_ parent: ChatEmojiKeyboard) { self.parent = parent }

        func makeBar() -> UIView {
            let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
            let title = UILabel()
            title.text = "Choose a reaction"
            title.font = .preferredFont(forTextStyle: .subheadline)
            title.textColor = .secondaryLabel
            title.adjustsFontForContentSizeCategory = true
            bar.items = [
                UIBarButtonItem(customView: title),
                UIBarButtonItem(systemItem: .flexibleSpace),
                UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.parent.isActive = false }),
            ]
            bar.sizeToFit()
            return bar
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            if let emoji = ChatReaction.emoji(in: string) {
                parent.onPick(emoji)
                parent.isActive = false
            }
            return false   // nothing is ever kept in the field
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if parent.isActive { parent.isActive = false }
        }
    }
}

/// Three dots that pulse in turn while an assistant is preparing its reply.
struct ChatTypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var dot: CGFloat = 7

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: dot * 0.6) {
                ForEach(0..<3, id: \.self) { index in
                    let phase = reduceMotion ? 0.5 : (sin((time * 1.6 - Double(index) * 0.18) * 2 * .pi) + 1) / 2
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: dot, height: dot)
                        .opacity(0.35 + 0.65 * phase)
                        .scaleEffect(0.8 + 0.2 * phase)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemFill), in: Capsule())
        .accessibilityHidden(true)
    }
}


/// Who reacted to a message, one emoji at a time, with a way to add or take back my own.
struct ChatReactionSheet: View {
    let reactions: [ChatReaction]
    let myName: String?
    @Binding var emoji: String
    let toggle: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var current: ChatReaction? { reactions.first { $0.emoji == emoji } ?? reactions.first }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(reactions) { reaction in
                            let selected = reaction.emoji == current?.emoji
                            Button { emoji = reaction.emoji } label: {
                                HStack(spacing: 5) {
                                    Text(reaction.emoji).font(.title3)
                                    Text("\(reaction.count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                                        .foregroundStyle(selected ? WorkplaceTheme.accent : Color.secondary)
                                }
                                .padding(.horizontal, 12).frame(minHeight: 40)
                                .background(selected ? WorkplaceTheme.accent.opacity(0.14) : Color(uiColor: .secondarySystemFill), in: Capsule())
                                .overlay { Capsule().strokeBorder(selected ? WorkplaceTheme.accent.opacity(0.55) : Color.clear, lineWidth: 1) }
                                .contentShape(Capsule())
                            }
                            .buttonStyle(ChatChipStyle())
                            .accessibilityLabel("\(reaction.emoji), \(reaction.count)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("reactions.tab.\(reaction.emoji)")
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }
                Divider()
                if let current {
                    List {
                        ForEach(Array(current.people(myName: myName).enumerated()), id: \.offset) { _, name in
                            HStack(spacing: 12) {
                                Text(current.emoji).font(.title3)
                                Text(name).font(.body)
                                Spacer(minLength: 0)
                            }
                            .accessibilityElement(children: .combine)
                        }
                        Section {
                            Button { toggle(current.emoji) } label: {
                                Label(current.mine ? "Remove my \(current.emoji)" : "React with \(current.emoji) too",
                                      systemImage: current.mine ? "minus.circle" : "plus.circle")
                            }
                            .tint(current.mine ? WorkplaceTheme.danger : WorkplaceTheme.accent)
                            .accessibilityIdentifier("reactions.toggle")
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Reactions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onChange(of: reactions.isEmpty) { _, empty in if empty { dismiss() } }
    }
}
