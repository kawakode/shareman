import Foundation

/// Mounts NFS shares with `/sbin/mount_nfs`, for when a version must be forced.
///
/// NetFS (what Finder uses) gives no way to choose the NFS version: an option
/// in the URL is taken for a host name and ignored. `mount_nfs -o vers=N`
/// does, and needs no root privileges as long as the mount point belongs to
/// the user. /Volumes belongs to root, so these shares go to ~/ShareMan.
public enum NFSMounter {
    public static let mountNFSPath = "/sbin/mount_nfs"

    /// Where shares mounted with a forced version go when no folder was given.
    public static var defaultParent: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("ShareMan", isDirectory: true)
    }

    /// Whether the request needs `mount_nfs` rather than NetFS.
    static func isNeeded(for request: MountRequest, nfsConfiguration: String?) -> Bool {
        guard request.url.scheme?.lowercased() == "nfs" else { return false }
        switch request.nfsVersion {
        case .automatic:
            return false
        case .v3:
            // NetFS mounts in NFSv3, unless /etc/nfs.conf asks for another version.
            return nfsConfiguration.map(NFSClientConfiguration.setsVersion(in:)) ?? false
        case .v4, .v4_1:
            return true
        }
    }

    /// "host:/path", the form `mount_nfs` takes.
    static func source(of url: URL) -> String? {
        guard var host = url.host, !host.isEmpty else { return nil }
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        let path = url.path.isEmpty ? "/" : url.path
        return "\(host):\(path)"
    }

    /// Folder name for the share: the last component of the export, or the host for "/".
    static func folderName(for url: URL) -> String {
        let last = url.path.split(separator: "/").last.map(String.init)
        let name = last ?? url.host ?? "NFS"
        return name.replacingOccurrences(of: ":", with: "-")
    }

    /// Mounts the share and returns its mount point.
    static func mountSync(_ request: MountRequest) throws -> [String] {
        #if os(macOS)
        let url = request.url
        guard let source = source(of: url) else { throw ShareManError.invalidTarget(url.absoluteString) }
        let version = request.nfsVersion

        if let existing = MountedShares.list().first(where: { $0.kind == .nfs && sameSource($0.source, source) }) {
            throw ShareManError.mountFailed(
                code: ShareMounter.alreadyMountedStatus,
                message: ShareMounter.describe(status: ShareMounter.alreadyMountedStatus, url: url) + " (\(existing.mountPoint))"
            )
        }

        let fileManager = FileManager.default
        let directory: URL
        var created = false
        if let mountPoint = request.mountPoint {
            directory = URL(fileURLWithPath: (mountPoint as NSString).expandingTildeInPath, isDirectory: true)
            if !fileManager.fileExists(atPath: directory.path) {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                created = true
            }
        } else {
            try fileManager.createDirectory(at: defaultParent, withIntermediateDirectories: true)
            directory = freeFolder(named: folderName(for: url), in: defaultParent)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
            created = true
        }

        var options: [String] = []
        if let vers = version.mountOption { options.append(vers) }
        if request.readOnly { options.append("rdonly") }
        var arguments: [String] = []
        if !options.isEmpty { arguments += ["-o", options.joined(separator: ",")] }
        arguments += [source, directory.path]

        let result: CommandResult
        do {
            result = try CommandRunner.runSync(mountNFSPath, arguments, timeout: 90)
        } catch ShareManError.commandTimedOut {
            if created { removeIfEmpty(directory) }
            throw ShareManError.mountFailed(code: 60, message: ShareMounter.describe(status: 60, url: url))
        }
        guard result.status == 0 else {
            if created { removeIfEmpty(directory) }
            let output = (result.stderr.isEmpty ? result.stdout : result.stderr)
            throw failure(fromOutput: output, url: url, version: version)
        }
        return [directory.path]
        #else
        throw ShareManError.unsupportedPlatform
        #endif
    }

    /// Removes the folder left by an unmount, when ShareMan made it.
    static func cleanUp(mountPoint path: String) {
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let parent = defaultParent.standardizedFileURL.path
        guard url.deletingLastPathComponent().path == parent else { return }
        removeIfEmpty(url)
    }

    private static func removeIfEmpty(_ directory: URL) {
        let fileManager = FileManager.default
        guard !MountedShares.isMountPoint(directory.path),
              let content = try? fileManager.contentsOfDirectory(atPath: directory.path),
              content.allSatisfy({ $0 == ".DS_Store" })
        else { return }
        try? fileManager.removeItem(at: directory)
    }

    /// A folder in `parent` that is neither in use nor holding files.
    private static func freeFolder(named name: String, in parent: URL) -> URL {
        let fileManager = FileManager.default
        var candidate = parent.appendingPathComponent(name, isDirectory: true)
        var index = 2
        while fileManager.fileExists(atPath: candidate.path) {
            if !MountedShares.isMountPoint(candidate.path),
               let content = try? fileManager.contentsOfDirectory(atPath: candidate.path), content.isEmpty {
                try? fileManager.removeItem(at: candidate)
                break
            }
            candidate = parent.appendingPathComponent("\(name) \(index)", isDirectory: true)
            index += 1
        }
        return candidate
    }

    static func sameSource(_ lhs: String, _ rhs: String) -> Bool {
        func normalized(_ value: String) -> String {
            var value = value.lowercased()
            while value.count > 1, value.hasSuffix("/"), !value.hasSuffix(":/") { value.removeLast() }
            return value
        }
        return normalized(lhs) == normalized(rhs)
    }

    /// Turns `mount_nfs`'s error into the same messages as a NetFS failure.
    static func failure(fromOutput output: String, url: URL, version: NFSVersion) -> ShareManError {
        let detail = output
            .split(whereSeparator: \.isNewline)
            .map { $0.replacingOccurrences(of: "mount_nfs: ", with: "") }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = detail.lowercased()
        let code: Int32
        if lowered.contains("version") && (lowered.contains("rpc") || lowered.contains("mismatch") || lowered.contains("wrong")) {
            let message = "Le serveur refuse \(version.label) pour \(url.absoluteString). Choisis une autre version de NFS."
            return .mountFailed(code: 43, message: message + (detail.isEmpty ? "" : " (\(detail))"))
        } else if lowered.contains("permission denied") || lowered.contains("operation not permitted") {
            code = 13
        } else if lowered.contains("no such file") {
            code = 2
        } else if lowered.contains("timed out") {
            code = 60
        } else if lowered.contains("connection refused") {
            code = 61
        } else if lowered.contains("host is down") || lowered.contains("no route to host") || lowered.contains("unknown host") {
            code = 65
        } else if lowered.contains("authentication") {
            code = 80
        } else {
            let message = "Échec du montage de \(url.absoluteString) en \(version.label)"
            return .mountFailed(code: 1, message: message + (detail.isEmpty ? "." : " : \(detail)"))
        }
        let message = ShareMounter.describe(status: code, url: url)
        return .mountFailed(code: code, message: detail.isEmpty ? message : "\(message)\n(\(detail))")
    }
}

/// Reads /etc/nfs.conf, where macOS keeps the default NFS client options.
public enum NFSClientConfiguration {
    public static let path = "/etc/nfs.conf"

    public static func read() -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }

    /// Whether `nfs.client.mount.options` names a version, which NetFS then follows.
    public static func setsVersion(in configuration: String) -> Bool {
        for rawLine in configuration.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces) == "nfs.client.mount.options"
            else { continue }
            let options = parts[1].split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces).lowercased()
            }
            if options.contains(where: {
                $0.hasPrefix("vers=") || $0.hasPrefix("nfsvers=") || ["nfsv2", "nfsv3", "nfsv4"].contains($0)
            }) {
                return true
            }
        }
        return false
    }
}

/// The NFS version of each mounted share, as `nfsstat -m` reports it.
public enum NFSMountVersions {
    /// Mount point → version ("3", "4.0"…).
    public static func current() async -> [String: String] {
        #if os(macOS)
        guard let result = try? await CommandRunner.run("/usr/bin/nfsstat", ["-m"], timeout: 5),
              result.status == 0
        else { return [:] }
        return parse(result.stdout)
        #else
        return [:]
        #endif
    }

    /// Parses `nfsstat -m`: a "<mount point> from <source>" line per share,
    /// then its parameters. The last "NFS parameters" line is the current one.
    public static func parse(_ output: String) -> [String: String] {
        var versions: [String: String] = [:]
        var mountPoint: String?
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if let first = line.first, !first.isWhitespace, let from = line.range(of: " from ", options: .backwards) {
                mountPoint = String(line[..<from.lowerBound])
                continue
            }
            guard let mountPoint,
                  let parameters = line.range(of: "NFS parameters:")
            else { continue }
            let options = line[parameters.upperBound...].split(separator: ",")
            for option in options {
                let trimmed = option.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("vers=") {
                    versions[mountPoint] = String(trimmed.dropFirst("vers=".count))
                }
            }
        }
        return versions
    }
}
