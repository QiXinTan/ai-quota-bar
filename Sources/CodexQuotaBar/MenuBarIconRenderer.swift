import AppKit
import Foundation

enum MenuBarStyle: String, CaseIterable {
    case iconAndPercent
    case iconOnly
    case percentOnly

    var title: String {
        switch self {
        case .iconAndPercent: "图标+数字"
        case .iconOnly: "仅图标"
        case .percentOnly: "仅数字"
        }
    }
}

struct MenuBarRenderState: Equatable {
    let style: MenuBarStyle
    /// 0...1 remaining fraction for the 5-hour session bar (nil if unavailable).
    let fiveHourRemaining: Double?
    /// 0...1 remaining fraction for the weekly bar (nil if unavailable).
    let weeklyRemaining: Double?
    /// Primary displayed bar fraction (0...1), respecting remaining vs used display.
    let fiveHourFill: Double?
    let weeklyFill: Double?
    /// Compact label text, e.g. "92" or "—".
    let percentText: String
    let isStale: Bool
    let isLoading: Bool
    let accessibilityLabel: String
    let tooltip: String
}

/// Inspired by CodexBar's dual-bar menu bar icon renderer:
/// Top thicker bar = 5h session quota, bottom thinner bar = weekly quota.
/// Uses adaptive menu bar colors when healthy, amber/red when remaining quota is low,
/// and reduced opacity when displaying cached/stale readings instead of flashing "—".
@MainActor
enum MenuBarIconRenderer {
    static func apply(_ state: MenuBarRenderState, to button: NSStatusBarButton) {
        button.setAccessibilityLabel(state.accessibilityLabel)
        button.toolTip = state.tooltip

        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        switch state.style {
        case .iconOnly:
            button.image = renderDualBarIcon(state: state)
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")
        case .percentOnly:
            button.image = nil
            button.imagePosition = .noImage
            button.attributedTitle = styledTitle(state.percentText, font: font, state: state, leadingSpace: false)
        case .iconAndPercent:
            button.image = renderDualBarIcon(state: state)
            button.imagePosition = .imageLeading
            button.attributedTitle = styledTitle(state.percentText, font: font, state: state, leadingSpace: true)
        }
    }

    private static func styledTitle(
        _ text: String,
        font: NSFont,
        state: MenuBarRenderState,
        leadingSpace: Bool
    ) -> NSAttributedString {
        let prefix = leadingSpace ? "\u{2009}" : ""
        let alpha: CGFloat = state.isStale ? 0.62 : 1.0
        let color = textAccentColor(for: state).withAlphaComponent(alpha)
        return NSAttributedString(
            string: prefix + text,
            attributes: [
                .font: font,
                .foregroundColor: color,
            ]
        )
    }

    private static func textAccentColor(for state: MenuBarRenderState) -> NSColor {
        let lowest = [state.fiveHourRemaining, state.weeklyRemaining].compactMap { $0 }.min()
        guard let lowest else { return .labelColor }
        if lowest <= 0.15 { return .systemRed }
        if lowest <= 0.30 { return .systemOrange }
        return .labelColor
    }

    private static func barColor(remaining: Double?, stale: Bool) -> NSColor {
        let alpha: CGFloat = stale ? 0.55 : 0.96
        guard let remaining else { return NSColor.labelColor.withAlphaComponent(0.28) }
        if remaining <= 0.15 { return NSColor.systemRed.withAlphaComponent(alpha) }
        if remaining <= 0.35 { return NSColor.systemOrange.withAlphaComponent(alpha) }
        return NSColor.labelColor.withAlphaComponent(alpha)
    }

    private static func renderDualBarIcon(state: MenuBarRenderState) -> NSImage {
        let size = NSSize(width: 13.5, height: 11)
        let image = NSImage(size: size, flipped: false) { _ in
            let width: CGFloat = 12.5
            let x: CGFloat = 0.5

            // Top bar (5h window, compact crisp capsule)
            let topRect = NSRect(x: x, y: 5.8, width: width, height: 3.3)
            drawBar(
                in: topRect,
                fillFraction: state.fiveHourFill,
                remainingFraction: state.fiveHourRemaining,
                stale: state.isStale
            )

            // Bottom bar (Weekly window, slim secondary rail)
            let bottomRect = NSRect(x: x, y: 1.8, width: width, height: 2.1)
            drawBar(
                in: bottomRect,
                fillFraction: state.weeklyFill,
                remainingFraction: state.weeklyRemaining,
                stale: state.isStale
            )
            return true
        }
        // Only mark as template when using monochrome healthy palette so warning colors remain vivid.
        let lowest = [state.fiveHourRemaining, state.weeklyRemaining].compactMap { $0 }.min()
        let hasColorAlert = lowest.map { $0 <= 0.35 } ?? false
        image.isTemplate = !hasColorAlert && !state.isStale
        return image
    }

    private static func drawBar(
        in rect: NSRect,
        fillFraction: Double?,
        remainingFraction: Double?,
        stale: Bool
    ) {
        let radius = rect.height / 2
        let trackPath = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(stale ? 0.16 : 0.24).setFill()
        trackPath.fill()

        guard let fillFraction else { return }
        let clamped = CGFloat(max(0, min(1, fillFraction)))
        guard clamped > 0.005 else { return }
        let fillWidth = max(rect.height, rect.width * clamped)
        let fillRect = NSRect(x: rect.minX, y: rect.minY, width: min(rect.width, fillWidth), height: rect.height)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
        barColor(remaining: remainingFraction, stale: stale).setFill()
        fillPath.fill()
    }
}
