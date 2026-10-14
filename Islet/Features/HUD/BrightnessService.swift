import AppKit
import CoreGraphics

/// Built-in display brightness (DisplayServices) and keyboard backlight (CoreBrightness).
/// Both are private frameworks, loaded dynamically so a missing symbol only disables the feature.
@MainActor
final class BrightnessService {
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias GetKeyboard = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetKeyboard = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private let getBrightness: GetBrightness?
    private let setBrightness: SetBrightness?
    private let keyboardClient: NSObject?
    private let keyboardID: UInt64

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
        getBrightness = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetBrightness.self) }
        setBrightness = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetBrightness.self) }

        var client: NSObject?
        var identifier: UInt64 = 0
        if let bundle = Bundle(path: "/System/Library/PrivateFrameworks/CoreBrightness.framework"), bundle.load(),
           let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
            let instance = type.init()
            let selector = NSSelectorFromString("copyKeyboardBacklightIDs")
            if instance.responds(to: selector),
               let ids = instance.perform(selector)?.takeRetainedValue() as? [NSNumber],
               let first = ids.first {
                client = instance
                identifier = first.uint64Value
            }
        }
        keyboardClient = client
        keyboardID = identifier
    }

    private var builtinDisplay: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    var displayBrightness: Float? {
        guard let getBrightness, let display = builtinDisplay else { return nil }
        var value: Float = 0
        return getBrightness(display, &value) == 0 ? value : nil
    }

    func setDisplayBrightness(_ value: Float) {
        guard let setBrightness, let display = builtinDisplay else { return }
        _ = setBrightness(display, min(max(value, 0), 1))
    }

    var keyboardBrightness: Float? {
        guard let client = keyboardClient else { return nil }
        let selector = NSSelectorFromString("brightnessForKeyboard:")
        guard client.responds(to: selector) else { return nil }
        let function = unsafeBitCast(client.method(for: selector), to: GetKeyboard.self)
        return function(client, selector, keyboardID)
    }

    func setKeyboardBrightness(_ value: Float) {
        guard let client = keyboardClient else { return }
        let selector = NSSelectorFromString("setBrightness:forKeyboard:")
        guard client.responds(to: selector) else { return }
        let function = unsafeBitCast(client.method(for: selector), to: SetKeyboard.self)
        _ = function(client, selector, min(max(value, 0), 1), keyboardID)
    }
}
