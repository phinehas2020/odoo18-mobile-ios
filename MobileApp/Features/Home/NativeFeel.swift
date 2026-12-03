import SwiftUI
import UIKit

/// Shared touch, motion and status pieces. Presentation only: nothing here reads or writes business data.
enum Haptics {
    enum Kind { case success, warning, error, selection, tap }

    /// Honors the existing Settings toggle (`workplaceHapticsEnabled`, on by default).
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: "workplaceHapticsEnabled") as? Bool ?? true }

    @MainActor static func play(_ kind: Kind) {
        guard isEnabled else { return }
        switch kind {
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .selection: UISelectionFeedbackGenerator().selectionChanged()
        case .tap: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
}

/// A status word on a tinted capsule. Always carries text; color is never the only signal.
struct StatusChip: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = WorkplaceTheme.accent
    var prominent = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small).accessibilityHidden(true) }
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 9).padding(.vertical, 4)
        .foregroundStyle(prominent ? Color.white : tint)
        .background(prominent ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.14)), in: Capsule())
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

/// Cards and tiles sink slightly under the finger, like system controls do.
struct PressableCardStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

private struct SkeletonModifier: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    func body(content: Content) -> some View {
        if active {
            content
                .redacted(reason: .placeholder)
                .opacity(dim ? 0.45 : 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
                .onAppear { dim = !reduceMotion }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            content
        }
    }
}

extension View {
    /// Shows the view's own layout as a pulsing placeholder while first data loads.
    func skeleton(_ active: Bool) -> some View { modifier(SkeletonModifier(active: active)) }

    /// Counts roll to their new value instead of snapping.
    func rollingNumber<V: Equatable>(_ value: V) -> some View {
        contentTransition(.numericText()).animation(.snappy, value: value)
    }
}

/// Placeholder rows shaped like real list content.
struct SkeletonRows: View {
    var count = 4
    var body: some View {
        ForEach(0..<count, id: \.self) { _ in
            VStack(alignment: .leading, spacing: 8) {
                Text("#00000 placeholder").font(.headline)
                Text("Customer name placeholder").font(.subheadline)
                Text("0 items · shipping method").font(.caption)
            }
            .padding(.vertical, 6)
            .skeleton(true)
        }
    }
}

extension FulfillmentOrder {
    /// The server decides when it can; otherwise the same whole-word rule with the default keywords.
    var isPriorityShipping: Bool {
        if let priorityShipping { return priorityShipping }
        let words = (requestedShippingMethod ?? "").lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : " " }
        let text = " " + String(words).split(separator: " ").joined(separator: " ") + " "
        return ["priority", "express", "overnight", "next day", "2 day", "two day", "expedited"]
            .contains { text.contains(" \($0) ") }
    }

    var needsReview: Bool { ["error", "manual_required"].contains(state ?? "") }

    var statusTint: Color {
        if needsReview { return WorkplaceTheme.attention }
        return state == "ready_to_ship" ? WorkplaceTheme.success : WorkplaceTheme.accent
    }

    var statusSymbol: String {
        switch state {
        case "ready_to_ship": return "checkmark.circle.fill"
        case "pickup_pending": return "bag.fill"
        case "processing": return "arrow.triangle.2.circlepath"
        case "error", "manual_required": return "exclamationmark.triangle.fill"
        default: return "clock.fill"
        }
    }
}
