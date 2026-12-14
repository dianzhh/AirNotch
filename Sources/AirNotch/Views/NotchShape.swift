import SwiftUI

/// Smooth top-pinned notch shape with subtle concave top ears and rounded bottom corners.
struct NotchShape: Shape {
    var topEarRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topEarRadius, bottomCornerRadius) }
        set {
            topEarRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let ear = min(topEarRadius, min(w * 0.15, h * 0.45))
        let bot = min(bottomCornerRadius, min((w - 2 * ear) * 0.45, h * 0.5))

        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))

        if ear > 0.5 {
            // Top-left concave ear curving inward into left vertical wall
            p.addQuadCurve(
                to: CGPoint(x: ear, y: ear),
                control: CGPoint(x: ear, y: 0)
            )
        }

        // Left wall down to bottom-left corner
        p.addLine(to: CGPoint(x: ear, y: h - bot))
        p.addQuadCurve(
            to: CGPoint(x: ear + bot, y: h),
            control: CGPoint(x: ear, y: h)
        )

        // Bottom edge to bottom-right corner
        p.addLine(to: CGPoint(x: w - ear - bot, y: h))
        p.addQuadCurve(
            to: CGPoint(x: w - ear, y: h - bot),
            control: CGPoint(x: w - ear, y: h)
        )

        // Right wall up to top-right concave ear
        p.addLine(to: CGPoint(x: w - ear, y: ear))
        if ear > 0.5 {
            p.addQuadCurve(
                to: CGPoint(x: w, y: 0),
                control: CGPoint(x: w - ear, y: 0)
            )
        } else {
            p.addLine(to: CGPoint(x: w, y: 0))
        }

        p.closeSubpath()
        return p
    }
}

/// AppKit button wrapper that cleanly distinguishes Left-Click vs Right-Click inside a non-activating NSPanel.
struct DualClickArea<Content: View>: View {
    let onLeftClick: () -> Void
    let onRightClick: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .overlay(
                RightClickCatcherRepresentable(
                    onLeftClick: onLeftClick,
                    onRightClick: onRightClick
                )
            )
    }
}

private struct RightClickCatcherRepresentable: NSViewRepresentable {
    let onLeftClick: () -> Void
    let onRightClick: () -> Void

    func makeNSView(context: Context) -> RightClickCatcherNSView {
        let v = RightClickCatcherNSView()
        v.onLeftClick = onLeftClick
        v.onRightClick = onRightClick
        return v
    }

    func updateNSView(_ nsView: RightClickCatcherNSView, context: Context) {
        nsView.onLeftClick = onLeftClick
        nsView.onRightClick = onRightClick
    }
}

private final class RightClickCatcherNSView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onRightClick?()
        } else {
            onLeftClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }
}
