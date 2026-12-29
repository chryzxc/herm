import CoreGraphics
import Foundation

struct BrowserPreviewMetrics: Equatable {
    let css: CGSize
    let scale: CGFloat

    init(css: CGSize, panel: CGSize, factor: CGFloat) {
        self.css = css
        scale = min(1, panel.width / max(1, css.width), panel.height / max(1, css.height)) * factor
    }

    var label: String {
        "\(Int(css.width.rounded())) × \(Int(css.height.rounded())) CSS px · \(Int((scale * 100).rounded()))%"
    }
}

struct BrowserPreviewHistory: Equatable {
    private(set) var width = 0
    private(set) var recent: [Int] = []
    private(set) var factor: CGFloat = 1
    private var original: (width: Int, factor: CGFloat)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.width == rhs.width && lhs.recent == rhs.recent && lhs.factor == rhs.factor
            && lhs.original?.width == rhs.original?.width && lhs.original?.factor == rhs.original?.factor
    }

    mutating func choose(_ value: Int) {
        if original == nil { original = (width, factor) }
        width = value
        guard value > 0 else { return }
        recent = [value] + recent.filter { $0 != value }.prefix(2)
    }

    mutating func scale(to value: CGFloat) {
        if original == nil { original = (width, factor) }
        factor = value
    }

    mutating func restore() {
        width = original?.width ?? 0
        factor = original?.factor ?? 1
        original = nil
    }
}

enum BrowserCapturePolicy {
    static func allows(_ url: URL?) -> Bool {
        guard let url, ["https", "http", "file"].contains(url.scheme), url.user == nil, url.password == nil,
            url.query == nil, url.fragment == nil
        else { return false }
        let address = (url.absoluteString.removingPercentEncoding ?? url.absoluteString).lowercased()
        return ![
            "auth", "login", "log-in", "signin", "sign-in", "password", "account", "checkout", "token",
            "payment", "register", "verify", "sso", "oauth",
        ].contains { address.contains($0) }
    }
}
