import AppKit

/// A connected display as the app tracks it (5.2).
struct DisplayInfo: Identifiable, Equatable, Sendable {
    /// Stable across reconnects and reboots: the display's UUID from Core
    /// Graphics (vendor, model and serial based), or its display number if
    /// none is available.
    let id: String
    let name: String
    /// The display with the menu bar (System Settings' main display).
    let isMain: Bool
    let frame: CGRect
}

@MainActor
enum Displays {
    static func displayNumber(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func id(of screen: NSScreen) -> String {
        guard let number = displayNumber(of: screen) else { return "screen-\(screen.localizedName)" }
        if let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
           let string = CFUUIDCreateString(nil, uuid) as String? {
            return string
        }
        return "display-\(number)"
    }

    static func info(for screen: NSScreen) -> DisplayInfo {
        DisplayInfo(id: id(of: screen), name: screen.localizedName,
                    isMain: screen == NSScreen.screens.first, frame: screen.frame)
    }

    /// Connected displays, the main one first.
    static func current() -> [DisplayInfo] { NSScreen.screens.map(info(for:)) }
}
