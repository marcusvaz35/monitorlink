import CoreGraphics

public enum DisplayResolution: String, CaseIterable, Identifiable, Sendable {
    case fullHD
    case quadHD

    public var id: String { rawValue }

    public var pixelSize: CGSize {
        switch self {
        case .fullHD: return CGSize(width: 1920, height: 1080)
        case .quadHD: return CGSize(width: 2560, height: 1440)
        }
    }

    public var label: String {
        "\(Int(pixelSize.width)) × \(Int(pixelSize.height))"
    }
}
