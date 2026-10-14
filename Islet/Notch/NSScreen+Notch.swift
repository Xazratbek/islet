import AppKit

extension NSScreen {
    var hasNotch: Bool { safeAreaInsets.top > 0 }

    /// Hardware notch size, or a virtual notch matching the menu bar height on displays without one.
    var notchSize: CGSize {
        if hasNotch, let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea {
            return CGSize(width: frame.width - left.width - right.width, height: safeAreaInsets.top)
        }
        let menuBarHeight = frame.maxY - visibleFrame.maxY
        return CGSize(width: 200, height: max(menuBarHeight, 24))
    }

    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
