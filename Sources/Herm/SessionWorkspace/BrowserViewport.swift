import Foundation

/// The stored value is the preview width in CSS pixels. Auto and Desktop follow panel height.
enum BrowserViewport: Int, CaseIterable, Identifiable {
    case fit = 0
    case phone = 390
    case phoneLandscape = 844
    case tablet = 768
    case tabletLandscape = 1024
    case desktop = 1280
    case wide = 1440

    var id: Int { rawValue }

    var deviceSize: CGSize? {
        switch self {
        case .phone: CGSize(width: 390, height: 844)
        case .phoneLandscape: CGSize(width: 844, height: 390)
        case .tablet: CGSize(width: 768, height: 1024)
        case .tabletLandscape: CGSize(width: 1024, height: 768)
        case .fit, .desktop, .wide: nil
        }
    }

    func previewSize(in panel: CGSize) -> CGSize {
        if let deviceSize { return deviceSize }
        if self == .fit { return panel }
        let width = CGFloat(rawValue)
        return CGSize(width: width, height: panel.height * max(1, width / panel.width))
    }

    var label: String {
        if let deviceSize { return "\(rawValue) × \(Int(deviceSize.height))" }
        return self == .fit ? "Auto" : "\(rawValue)"
    }

    var title: String {
        switch self {
        case .fit: "Auto · Fit Panel"
        case .phone, .phoneLandscape: "Phone · \(label)"
        case .tablet, .tabletLandscape: "Tablet · \(label)"
        case .desktop, .wide: "Desktop · \(label)"
        }
    }

    var icon: Ph {
        switch self {
        case .fit: .devices
        case .phone, .phoneLandscape: .deviceMobile
        case .tablet, .tabletLandscape: .deviceTablet
        case .desktop, .wide: .desktop
        }
    }
}
