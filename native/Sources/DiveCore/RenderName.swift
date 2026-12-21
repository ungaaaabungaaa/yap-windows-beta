import Foundation

/// The folder name for `--render-ui=<name>`: letters, digits, dot, dash and underscore only, never "." or "..".
public enum RenderName {
    public struct Refused: Error, CustomStringConvertible {
        public let description: String
        init(_ text: String) { description = text }
    }

    public static func valid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }

    /// True when `path` is a real folder (not a link) owned by this user and closed to others.
    public static func ownedFolder(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid() && info.st_mode & 0o077 == 0
    }

    /// Makes `base` (0700, owned by this user, not a link) and a fresh empty `base/name`, and returns that folder.
    /// An old `base/name` is removed first; if it is a link, only the link goes, never what it points to.
    public static func prepare(base: URL, name: String) throws -> URL {
        guard valid(name) else { throw Refused("Use --render-ui=<name> with letters, digits, dot, dash or underscore.") }
        let base = base.standardizedFileURL
        // mkdir does not follow a link at the last step; lstat below refuses one that is already there.
        if mkdir(base.path, 0o700) != 0 && errno != EEXIST { throw Refused("Could not create \(base.path).") }
        guard ownedFolder(base.path) else { throw Refused("Refusing \(base.path): it must be a folder you own, not a link, with mode 0700.") }
        let folder = base.appendingPathComponent(name, isDirectory: true).standardizedFileURL
        guard folder.deletingLastPathComponent().path == base.path, folder.lastPathComponent == name else {
            throw Refused("Refusing to write outside \(base.path).")
        }
        try? FileManager.default.removeItem(at: folder)
        guard mkdir(folder.path, 0o700) == 0, ownedFolder(folder.path) else { throw Refused("Could not create \(folder.path).") }
        return folder
    }
}
