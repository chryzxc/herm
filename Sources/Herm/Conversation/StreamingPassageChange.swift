import Foundation

struct StreamingPassageChange: Equatable {
    let before: NSRange
    let after: NSRange

    init(old: String, new: String) {
        var prefix = 0
        for (a, b) in zip(old, new) {
            guard a.utf16.elementsEqual(b.utf16) else { break }
            prefix += a.utf16.count
        }
        let limit = min(old.utf16.count, new.utf16.count) - prefix
        var suffix = 0
        if limit > 0 {
            for (a, b) in zip(old.reversed(), new.reversed()) {
                guard a.utf16.elementsEqual(b.utf16), suffix + a.utf16.count <= limit else { break }
                suffix += a.utf16.count
            }
        }
        before = NSRange(location: prefix, length: old.utf16.count - prefix - suffix)
        after = NSRange(location: prefix, length: new.utf16.count - prefix - suffix)
    }

    func preserving(_ selection: NSRange) -> NSRange? {
        if NSMaxRange(selection) <= before.location { return selection }
        guard selection.location >= NSMaxRange(before) else { return nil }
        return NSRange(location: selection.location + after.length - before.length, length: selection.length)
    }
}
