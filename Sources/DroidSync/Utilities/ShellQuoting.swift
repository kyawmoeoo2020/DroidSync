import Foundation

/// Centralized POSIX shell quoting for paths and user-supplied values that are
/// forwarded to `adb shell`. Keeping this in one place makes the escaping
/// behavior testable and prevents subtle differences between call sites.
public enum ShellQuoting {
    /// Wraps `value` in single quotes and escapes embedded single quotes using
    /// the standard `'\''` sequence.
    public static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
