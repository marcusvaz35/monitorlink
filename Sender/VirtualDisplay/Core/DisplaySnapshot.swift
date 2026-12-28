import CoreGraphics

/// Estado do monitor lido do próprio macOS, nunca do que o MonitorLink pediu.
public struct DisplaySnapshot: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let bounds: CGRect
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let isMirrored: Bool

    /// `nil` quando o macOS não lista a tela entre as ativas.
    public init?(displayID: CGDirectDisplayID) {
        guard Self.activeDisplays().contains(displayID),
              let mode = CGDisplayCopyDisplayMode(displayID) else { return nil }
        self.displayID = displayID
        bounds = CGDisplayBounds(displayID)
        pixelWidth = mode.pixelWidth
        pixelHeight = mode.pixelHeight
        refreshRate = mode.refreshRate
        isMirrored = CGDisplayIsInMirrorSet(displayID) != 0
    }

    public static func activeDisplays() -> [CGDirectDisplayID] {
        list(CGGetActiveDisplayList)
    }

    /// Inclui telas espelhadas, que não aparecem como ativas.
    public static func onlineDisplays() -> [CGDirectDisplayID] {
        list(CGGetOnlineDisplayList)
    }

    private static func list(
        _ query: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError
    ) -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard query(32, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}
