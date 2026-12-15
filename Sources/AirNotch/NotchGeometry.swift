import AppKit

struct NotchMetrics {
    let screen: NSScreen
    let hasPhysicalNotch: Bool
    let baseWidth: CGFloat
    let baseHeight: CGFloat
    let midX: CGFloat
    let topY: CGFloat

    func collapsedSize(widthOffset: Double, heightOffset: Double) -> NSSize {
        let w = max(110.0, baseWidth + CGFloat(widthOffset))
        let h = max(20.0, baseHeight + CGFloat(heightOffset))
        return NSSize(width: round(w), height: round(h))
    }

    func topCenteredRect(size: NSSize) -> NSRect {
        let x = round(midX - size.width / 2.0)
        let y = round(topY - size.height)
        // Extend 1pt above topY so mouse cursor pressed flush against screen top edge (mouse.y == topY)
        // stays strictly < rect.maxY inside AppKit/CoreGraphics half-open CGRectContainsPoint checks!
        return NSRect(x: x, y: y, width: size.width, height: size.height + NotchGeometry.topOverhang)
    }

    /// Active hover / drag detection trigger zone around the notch ONLY used during an active file drag
    func fileDragApproachZone(collapsedSize: NSSize) -> NSRect {
        let w = max(collapsedSize.width + 180.0, 380.0)
        let h = max(collapsedSize.height + 76.0, 108.0)
        return NSRect(
            x: round(midX - w / 2.0),
            y: round(topY - h),
            width: w,
            height: h + 10.0
        )
    }
}

enum NotchGeometry {
    /// 1pt off-screen top overhang so mouse.y == screen.frame.maxY is strictly inside half-open NSRect (< maxY)
    static let topOverhang: CGFloat = 1.0

    /// Finds the primary notched screen (built-in display) or falls back to main/first screen.
    static func targetScreen() -> NSScreen? {
        if let notched = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            return notched
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    static func currentMetrics() -> NotchMetrics? {
        guard let screen = targetScreen() else { return nil }
        let frame = screen.frame
        let topY = frame.maxY
        let safeTop = screen.safeAreaInsets.top

        if safeTop > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            let notchLeftX = left.maxX
            let notchRightX = right.minX
            let rawWidth = max(140.0, notchRightX - notchLeftX)
            let midX = (notchLeftX + notchRightX) / 2.0
            return NotchMetrics(
                screen: screen,
                hasPhysicalNotch: true,
                baseWidth: rawWidth,
                baseHeight: safeTop,
                midX: midX,
                topY: topY
            )
        }

        // Non-notched external monitor fallback: compact centered top pill
        let menuBarHeight = max(24.0, frame.maxY - screen.visibleFrame.maxY)
        return NotchMetrics(
            screen: screen,
            hasPhysicalNotch: false,
            baseWidth: 180.0,
            baseHeight: min(32.0, menuBarHeight),
            midX: frame.midX,
            topY: topY
        )
    }

    /// Zero-polling on-demand check: returns true when the target screen is in a macOS Fullscreen Space / fullscreen video
    /// (system Menubar auto-hidden off-screen) or covered by a borderless fullscreen frontmost app window.
    static func isTargetScreenInFullscreen() -> Bool {
        guard let screen = targetScreen() else { return false }
        let sf = screen.frame
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
        let myPID = ProcessInfo.processInfo.processIdentifier
        var hasVisibleMenuBarOnScreen = false
        var hasBorderlessFullscreenWindow = false

        // Convert Cocoa screen rect to Quartz top-left origin Y if needed (on primary screen Quartz Y=0 is top)
        let primaryH = NSScreen.screens.first?.frame.height ?? sf.height
        let quartzScreenMinX = sf.minX
        let quartzScreenMaxX = sf.maxX
        let quartzScreenTopY = primaryH - sf.maxY

        for w in list {
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let name = w[kCGWindowName as String] as? String ?? ""
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            let pid = w[kCGWindowOwnerPID as String] as? pid_t ?? 0
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary) else {
                continue
            }

            let overlapsScreenX = rect.midX >= quartzScreenMinX && rect.midX <= quartzScreenMaxX
            if owner == "Window Server" && name == "Menubar" && layer == 24 && overlapsScreenX {
                if rect.origin.y >= quartzScreenTopY - 1.5 && rect.height > 10 {
                    hasVisibleMenuBarOnScreen = true
                }
            }

            if pid == frontPID && pid != myPID && layer == 0 && owner != "Finder" && owner != "Dock" {
                if rect.width >= sf.width - 2 && rect.height >= sf.height - 2 && abs(rect.origin.y - quartzScreenTopY) <= 2 {
                    hasBorderlessFullscreenWindow = true
                }
            }
        }

        return !hasVisibleMenuBarOnScreen || hasBorderlessFullscreenWindow
    }
}
