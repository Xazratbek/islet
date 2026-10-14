import AppKit

/// Shows a window on the REAL macOS lock screen using the private SkyLight window-server API —
/// the only known way to draw over the secure login window. It creates a window-server *space*
/// pinned to the absolute level Notification Center uses while locked (400) and moves the panel's
/// window into that space, but only while the screen is actually locked; on unlock the window is
/// pulled back so normal spaces behavior is restored.
///
/// Technique adapted from Lakr233/SkyLightWindow (MIT) and jonnyoo/glance. Requires App Sandbox OFF
/// (it is). `init?` returns nil if the private symbols ever disappear, so a future macOS just loses
/// lock-screen visibility instead of crashing. Not App Store-distributable (private API) — fine,
/// this is a personal-use app.
@MainActor
final class SkyLightLockScreen {
    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias SpaceCreateFn = @convention(c) (Int32, Int32, UnsafeRawPointer?) -> UInt64
    private typealias SetLevelFn = @convention(c) (Int32, UInt64, Int32) -> Void
    private typealias ShowSpacesFn = @convention(c) (Int32, CFArray) -> Void
    private typealias AddWindowsFn = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    private typealias RemoveWindowsFn = @convention(c) (Int32, CFArray, CFArray) -> Void

    private let connection: Int32
    private let space: UInt64
    private let addWindowsFn: AddWindowsFn
    private let removeWindowsFn: RemoveWindowsFn

    /// The absolute level Notification Center sits at over the lock screen.
    private static let lockScreenLevel: Int32 = 400

    init?() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW) else {
            return nil
        }
        func sym<T>(_ name: String, as type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: T.self)
        }
        guard let mainConnection = sym("SLSMainConnectionID", as: MainConnFn.self),
              let spaceCreate = sym("SLSSpaceCreate", as: SpaceCreateFn.self),
              let setLevel = sym("SLSSpaceSetAbsoluteLevel", as: SetLevelFn.self),
              let showSpaces = sym("SLSShowSpaces", as: ShowSpacesFn.self),
              let addWindows = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", as: AddWindowsFn.self),
              let removeWindows = sym("SLSRemoveWindowsFromSpaces", as: RemoveWindowsFn.self)
        else { return nil }

        let cid = mainConnection()
        // The second argument (1) is load-bearing; without it Finder draws desktop icons into the space.
        let newSpace = spaceCreate(cid, 1, nil)
        guard newSpace != 0 else { return nil }
        setLevel(cid, newSpace, Self.lockScreenLevel)
        showSpaces(cid, [newSpace] as CFArray)

        connection = cid
        space = newSpace
        addWindowsFn = addWindows
        removeWindowsFn = removeWindows
    }

    /// True only when the screen is genuinely locked, read from the window-server session
    /// (not from the spoofable distributed notifications).
    static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    /// Move the window into the lock-screen space (call only while actually locked).
    func add(_ window: NSWindow) {
        addWindowsFn(connection, space, [window.windowNumber] as CFArray, 7)
    }

    /// Pull the window back out of the lock-screen space (call on unlock).
    func remove(_ window: NSWindow) {
        removeWindowsFn(connection, [window.windowNumber] as CFArray, [space] as CFArray)
    }
}
