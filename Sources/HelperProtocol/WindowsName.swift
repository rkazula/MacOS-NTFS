import Foundation

public enum NameProblem: Equatable, Sendable {
    case empty, forbiddenCharacter(Character), trailingDotOrSpace, reserved, tooLong
}

/// The naming rules Windows enforces; a name that breaks them cannot be opened there.
public enum WindowsName {
    static let forbidden: Set<Character> = ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"]
    static let reserved: Set<String> = {
        var s: Set<String> = ["CON", "PRN", "AUX", "NUL"]
        for i in 1...9 { s.insert("COM\(i)"); s.insert("LPT\(i)") }
        return s
    }()

    /// Checks one file or folder name (not a path).
    public static func problem(in name: String) -> NameProblem? {
        if name.isEmpty { return .empty }
        for c in name {
            if forbidden.contains(c) { return .forbiddenCharacter(c) }
            if c.unicodeScalars.contains(where: { $0.value < 0x20 }) { return .forbiddenCharacter(c) }
        }
        if name.hasSuffix(".") || name.hasSuffix(" ") { return .trailingDotOrSpace }
        let base = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
        if reserved.contains(base.trimmingCharacters(in: .whitespaces).uppercased()) { return .reserved }
        if name.utf16.count > 255 { return .tooLong }
        return nil
    }

    /// Checks every component of an absolute volume path such as "/Photos/a.jpg".
    public static func problem(inPath path: String) -> NameProblem? {
        guard path.hasPrefix("/"), path.count > 1 else { return .empty }
        for part in path.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            if let p = problem(in: String(part)) { return p }
        }
        return nil
    }

    /// Finder bookkeeping files that mean nothing outside macOS.
    public static func isMacJunk(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._")
    }

    public static func isValidLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.utf16.count <= 32 else { return false }
        return !label.contains { forbidden.contains($0) || $0.unicodeScalars.contains { $0.value < 0x20 } }
    }
}
