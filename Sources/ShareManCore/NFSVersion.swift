import Foundation

/// NFS protocol version requested when mounting.
///
/// macOS still has rough edges with NFSv4 (locking, permissions, servers that
/// export only their v4 pseudo-root), so the user picks the version: per server
/// in the app, with `--nfs-version` on the command line.
public enum NFSVersion: String, Codable, CaseIterable, Identifiable, CustomStringConvertible, Sendable {
    /// Let macOS decide: it tries NFSv3 then NFSv2, unless /etc/nfs.conf says otherwise.
    case automatic = "auto"
    case v3 = "3"
    case v4 = "4"
    case v4_1 = "4.1"

    public var id: String { rawValue }

    /// What the command line accepts and shows: "3", "4", "4.1", "auto".
    public var description: String { rawValue }

    /// The version used when nothing was chosen.
    public static let `default`: NFSVersion = .v3

    /// The `vers=` value handed to mount_nfs, `nil` to leave the choice to macOS.
    public var mountOption: String? {
        switch self {
        case .automatic: return nil
        case .v3: return "vers=3"
        case .v4: return "vers=4.0"
        case .v4_1: return "vers=4.1"
        }
    }

    /// Short label for menus and lists.
    public var label: String {
        switch self {
        case .automatic: return "Automatique"
        case .v3: return "NFSv3"
        case .v4: return "NFSv4.0"
        case .v4_1: return "NFSv4.1"
        }
    }

    /// One line on when to pick this version.
    public var advice: String {
        switch self {
        case .automatic: return "Laisse macOS choisir : NFSv3 en principe, sauf réglage contraire dans /etc/nfs.conf."
        case .v3: return "Le plus fiable avec macOS. Recommandé."
        case .v4: return "Pour un serveur qui n'accepte que NFSv4."
        case .v4_1: return "NFSv4.1, si le serveur le propose."
        }
    }

    /// Reads the version macOS reports for a mounted share ("3", "4.0", "4.1").
    public init?(reported raw: String) {
        switch raw {
        case "3": self = .v3
        case "4", "4.0": self = .v4
        case "4.1": self = .v4_1
        default: return nil
        }
    }

    /// Reads what a user typed: "3", "v3", "nfsv3", "4", "4.0", "v4.1", "auto"…
    public init?(argument raw: String) {
        var text = raw.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["nfsv", "nfs", "v"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        switch text {
        case "auto", "automatic", "automatique", "": self = .automatic
        case "3": self = .v3
        case "4", "4.0": self = .v4
        case "4.1": self = .v4_1
        default: return nil
        }
    }
}
