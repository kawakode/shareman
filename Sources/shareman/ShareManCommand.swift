import ArgumentParser
import Foundation
import ShareManCore

@main
struct ShareManCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "shareman",
        abstract: "Découvre les partages NFS et SMB du réseau local et les monte sur macOS.",
        version: ShareManVersion.current,
        subcommands: [Scan.self, Shares.self, Mount.self, Mounts.self, Unmount.self, Favorite.self],
        defaultSubcommand: Scan.self
    )
}

// MARK: - Shared options

struct ProtocolOptions: ParsableArguments {
    @Flag(name: .customLong("nfs"), help: "Uniquement NFS.")
    var nfsOnly = false

    @Flag(name: .customLong("smb"), help: "Uniquement SMB.")
    var smbOnly = false

    var protocols: Set<ShareProtocol> {
        switch (nfsOnly, smbOnly) {
        case (true, false): return [.nfs]
        case (false, true): return [.smb]
        default: return [.nfs, .smb]
        }
    }
}

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    print(String(decoding: data, as: UTF8.self))
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

// MARK: - scan

struct Scan: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Cherche les serveurs NFS et SMB (Bonjour + scan du sous-réseau) et liste leurs partages."
    )

    @OptionGroup var protocolOptions: ProtocolOptions

    @Option(name: .customLong("subnet"), help: "Sous-réseau à scanner (ex. 192.168.1.0/24). Répétable. Par défaut : celui de chaque interface active.")
    var subnets: [String] = []

    @Flag(name: .customLong("no-bonjour"), help: "Ne pas écouter les annonces Bonjour.")
    var noBonjour = false

    @Flag(name: .customLong("no-portscan"), help: "Ne pas scanner les ports du sous-réseau.")
    var noPortScan = false

    @Flag(name: .customLong("no-shares"), help: "Ne pas lister les exports / partages de chaque serveur.")
    var noShares = false

    @Flag(name: [.customShort("d"), .customLong("deep")], help: "Scan NFS approfondi : sous-réseau entier (jusqu'à /20), délais plus longs et requêtes RPC au portmapper (port 111, UDP et TCP).")
    var deep = false

    @Option(help: "Délai de connexion par adresse, en secondes.")
    var timeout: Double = 0.6

    @Option(name: .customLong("bonjour-time"), help: "Durée d'écoute Bonjour, en secondes.")
    var bonjourTime: Double = 3

    @Flag(name: [.customShort("v"), .customLong("verbose")], help: "Afficher des détails de diagnostic.")
    var verbose = false

    @Flag(help: "Sortie JSON.")
    var json = false

    func validate() throws {
        guard timeout > 0 else {
            throw ValidationError("--timeout doit être supérieur à 0.")
        }
        guard bonjourTime >= 0 else {
            throw ValidationError("--bonjour-time ne peut pas être négatif.")
        }
    }

    func run() async throws {
        var options = ScanOptions()
        options.protocols = protocolOptions.protocols
        options.useBonjour = !noBonjour
        options.usePortScan = !noPortScan
        options.connectTimeout = timeout
        options.deepNFS = deep
        options.bonjourDuration = bonjourTime
        if !subnets.isEmpty {
            options.subnets = try subnets.map { raw in
                guard let subnet = IPv4Subnet(cidr: raw) else {
                    throw ValidationError("Sous-réseau invalide : \(raw)")
                }
                return subnet
            }
        }

        if !json {
            let scanned = NetworkScanner.subnetsToScan(options)
            let what = options.protocols.sorted().map(\.displayName).joined(separator: " + ")
            var sources: [String] = []
            if options.useBonjour { sources.append("Bonjour") }
            if options.usePortScan {
                sources.append(scanned.isEmpty ? "aucun sous-réseau" : scanned.map(\.description).joined(separator: ", "))
            }
            if deep { sources.append("RPC port 111") }
            let mode = deep ? " en mode approfondi" : ""
            print("Recherche des serveurs \(what)\(mode) (\(sources.joined(separator: ", ")))…")
        }

        let result = await NetworkScanner.run(options: options)
        let servers = result.servers
        // Warnings go to stderr, so they never spoil the JSON on stdout.
        result.warnings.forEach { printError("Attention : \($0)") }
        if verbose { printError(result.diagnostics) }
        let protocols = options.protocols
        let listShares = !noShares
        let report = await withTaskGroup(of: ServerReport.self) { group in
            for server in servers {
                group.addTask { await ServerReport.build(for: server, protocols: protocols, listShares: listShares) }
            }
            var reports: [ServerReport] = []
            for await report in group { reports.append(report) }
            // Keep the scanner's order (NFS servers first).
            return servers.compactMap { server in reports.first { $0.server == server } }
        }

        if json {
            try printJSON(report)
            return
        }
        guard !report.isEmpty else {
            print("\nAucun serveur trouvé." + (deep ? "" : " Essaie « shareman scan --deep » pour un scan NFS approfondi."))
            return
        }
        print("")
        for entry in report {
            entry.printHuman()
        }
    }
}

struct ServerReport: Encodable, Sendable {
    struct Listing: Encodable, Sendable {
        let kind: ShareProtocol
        let shares: [NetworkShare]
        let error: String?
    }

    let server: DiscoveredServer
    let listings: [Listing]

    static func build(for server: DiscoveredServer, protocols: Set<ShareProtocol>, listShares: Bool) async -> ServerReport {
        guard listShares else { return ServerReport(server: server, listings: []) }
        var listings: [Listing] = []
        for kind in server.sortedProtocols where protocols.contains(kind) {
            do {
                let shares = try await ShareLister.shares(of: server.address, kind: kind)
                listings.append(Listing(kind: kind, shares: shares, error: nil))
            } catch {
                listings.append(Listing(kind: kind, shares: [], error: error.localizedDescription))
            }
        }
        return ServerReport(server: server, listings: listings)
    }

    func printHuman() {
        let protocols = server.sortedProtocols.map(\.displayName).joined(separator: ", ")
        var title = "● \(server.displayName)"
        if server.bonjourName != nil { title += " (\(server.address))" }
        print("\(title) — \(protocols)")
        for listing in listings {
            if let error = listing.error {
                let hint = listing.kind == .smb ? " (essaie « shareman shares \(server.address) --smb --user <nom> »)" : ""
                print("    \(listing.kind.displayName) : impossible de lister les partages\(hint)")
                print("        \(error.replacingOccurrences(of: "\n", with: " "))")
                continue
            }
            if listing.shares.isEmpty {
                print("    \(listing.kind.displayName) : aucun partage visible")
                continue
            }
            for share in listing.shares {
                printShare(share)
            }
        }
        print("")
    }
}

func printShare(_ share: NetworkShare, indent: String = "    ") {
    let url = share.url?.absoluteString ?? "\(share.server):\(share.path)"
    var line = "\(indent)\(share.kind.displayName)  \(url)"
    if !share.allowedClients.isEmpty {
        line += "   [\(share.allowedClients.joined(separator: ", "))]"
    }
    if let comment = share.comment {
        line += "   — \(comment)"
    }
    print(line)
}

// MARK: - shares

struct Shares: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Liste les exports NFS et les partages SMB d'un serveur."
    )

    @Argument(help: "Nom ou adresse IP du serveur.")
    var host: String

    @OptionGroup var protocolOptions: ProtocolOptions

    @Option(help: "Utilisateur SMB (sinon, accès invité).")
    var user: String?

    @Flag(name: .customLong("hidden"), help: "Inclure les partages SMB cachés (IPC$, C$…).")
    var includeHidden = false

    @Flag(help: "Sortie JSON.")
    var json = false

    func run() async throws {
        var all: [NetworkShare] = []
        var failures = 0
        var kinds = protocolOptions.protocols.sorted()
        // Without --nfs or --smb, only ask for what the server offers: an
        // NFS-only server is not reported as an SMB failure.
        if kinds.count > 1, let answering = await NetworkScanner.protocols(answeringOn: host) {
            kinds = kinds.filter { answering.contains($0) }
        }
        for kind in kinds {
            do {
                switch kind {
                case .nfs:
                    all += try await ShareLister.nfsExports(host: host)
                case .smb:
                    all += try await ShareLister.smbShares(
                        host: host,
                        user: user,
                        interactive: user != nil && !json,
                        includeHidden: includeHidden
                    )
                }
            } catch {
                failures += 1
                printError("\(kind.displayName) : \(error.localizedDescription)")
            }
        }
        if json {
            try printJSON(all)
        } else if all.isEmpty {
            print("Aucun partage trouvé sur \(host).")
        } else {
            all.forEach { printShare($0, indent: "") }
        }
        if all.isEmpty && failures > 0 { throw ExitCode.failure }
    }
}

// MARK: - mount

struct Mount: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Monte un partage NFS ou SMB.",
        discussion: """
        Formes acceptées :
          nfs://nas/volume1/media     nas:/volume1/media
          smb://nas/Public            //nas/Public        smb://bob@nas/Public

        Version NFS (--nfs-version) : 3 (par défaut, le plus fiable avec macOS),
        4, 4.1, ou auto pour laisser macOS choisir.
        """
    )

    @Argument(help: "Partage à monter.")
    var target: String

    @Option(help: "Utilisateur (SMB).")
    var user: String?

    @Flag(name: .customLong("ask-password"), help: "Demander le mot de passe dans le terminal.")
    var askPassword = false

    @Flag(help: "Connexion SMB en invité.")
    var guest = false

    @Option(name: .customLong("at"), help: "Dossier de montage (créé si besoin). Par défaut : /Volumes, ou ~/ShareMan en NFSv4.")
    var mountPoint: String?

    @Flag(name: .customLong("read-only"), help: "Monter en lecture seule.")
    var readOnly = false

    @Flag(name: .customLong("ui"), help: "Laisser macOS afficher ses propres fenêtres (mot de passe, erreurs).")
    var allowUI = false

    @Option(
        name: .customLong("nfs-version"),
        help: ArgumentHelp("Version NFS : 3, 4, 4.1 ou auto.", valueName: "version"),
        transform: { raw in
            guard let version = NFSVersion(argument: raw) else {
                throw ValidationError("Version NFS inconnue : « \(raw) ». Valeurs possibles : 3, 4, 4.1, auto.")
            }
            return version
        }
    )
    var nfsVersion: NFSVersion = .default

    func run() async throws {
        let url = try ShareURL.parse(target, user: user)
        var request = MountRequest(url: url, user: user ?? url.user)
        request.guest = guest
        request.mountPoint = mountPoint
        request.readOnly = readOnly
        request.allowUI = allowUI
        request.nfsVersion = nfsVersion
        if askPassword {
            guard let raw = getpass("Mot de passe : ") else { throw ExitCode.failure }
            request.password = String(cString: raw)
        }

        let isNFS = url.scheme?.lowercased() == "nfs"
        print("Montage de \(url.absoluteString)" + (isNFS ? " (\(nfsVersion.label))…" : "…"))
        // Before any error, which goes unbuffered to stderr, even through a pipe.
        fflush(stdout)
        do {
            let mountPoints = try await ShareMounter.mount(request)
            if mountPoints.isEmpty {
                print("Monté.")
            } else {
                mountPoints.forEach { print("Monté sur \($0)") }
            }
        } catch {
            printError(error.localizedDescription)
            if case let ShareManError.mountFailed(code, _) = error, let advice = hint(forStatus: code, url: url) {
                printError(advice)
            }
            throw ExitCode.failure
        }
    }

    /// What to try next on the command line, for the failures that have an obvious next step.
    private func hint(forStatus status: Int32, url: URL) -> String? {
        let isNFS = url.scheme?.lowercased() == "nfs"
        let host = url.host ?? "<hôte>"
        switch status {
        case 2 where isNFS: // ENOENT
            return "Liste les exports avec « shareman shares \(host) --nfs »."
        case ShareMounter.alreadyMountedStatus:
            return "Vois « shareman mounts »."
        case 80 where !isNFS && user == nil && !guest: // EAUTH
            return "Si le serveur demande un compte, relance avec --user (et --ask-password), ou avec --guest."
        case let code where code < 0 && code != ShareMounter.userCancelledStatus && !isNFS && user == nil:
            return "Si le serveur demande un compte, relance avec --user (et --ask-password)."
        case let code where isNFS && code != ShareMounter.userCancelledStatus:
            return otherNFSVersionTip
        default:
            return nil
        }
    }

    /// A server may refuse one NFS version and accept the other.
    private var otherNFSVersionTip: String? {
        switch nfsVersion {
        case .v4, .v4_1:
            return "Le serveur accepte peut-être mieux NFSv3 : relance avec --nfs-version 3."
        case .v3, .automatic:
            return "Si le serveur n'accepte que NFSv4, relance avec --nfs-version 4."
        }
    }
}

// MARK: - mounts

struct Mounts: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Liste les partages NFS et SMB actuellement montés."
    )

    @Flag(help: "Sortie JSON.")
    var json = false

    func run() async throws {
        let versions = await NFSMountVersions.current()
        let mounted = MountedShares.list().map { share -> MountedShare in
            var share = share
            if share.kind == .nfs { share.nfsVersion = versions[share.mountPoint] }
            return share
        }
        if json {
            try printJSON(mounted)
            return
        }
        guard !mounted.isEmpty else {
            print("Aucun partage réseau monté.")
            return
        }
        for share in mounted {
            let kind = share.nfsVersion.map { "NFSv\($0)" } ?? share.kind.displayName
            print("\(kind)  \(share.source)  →  \(share.mountPoint)")
        }
    }
}

// MARK: - unmount

struct Unmount: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Démonte un partage réseau."
    )

    @Argument(help: "Point de montage (ex. /Volumes/media).")
    var path: String

    @Flag(help: "Forcer le démontage même si des fichiers sont ouverts.")
    var force = false

    func run() async throws {
        do {
            try await ShareMounter.unmount(path: path, force: force)
            print("Démonté : \(path)")
        } catch {
            printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}

// MARK: - favorite

struct Favorite: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Gère les favoris de la barre latérale du Finder.",
        discussion: """
        Exemples :
          shareman favorite add /Volumes/media
          shareman favorite remove /Volumes/media
          shareman favorite list
        """,
        subcommands: [Add.self, Remove.self, List.self],
        defaultSubcommand: List.self
    )

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Ajoute un dossier (par exemple un partage monté) aux favoris du Finder."
        )

        @Argument(help: "Dossier à ajouter (ex. /Volumes/media).")
        var path: String

        func run() throws {
            do {
                switch try FinderFavorites.add(path: path) {
                case .added: print("Ajouté aux favoris du Finder : \(path)")
                case .alreadyPresent: print("Déjà dans les favoris du Finder : \(path)")
                }
            } catch {
                printError(error.localizedDescription)
                if case FinderFavoritesError.refused = error {
                    printError(FinderFavoritesError.manualHint)
                    printError("Pour sélectionner le dossier dans le Finder : open -R \"\(path)\"")
                }
                throw ExitCode.failure
            }
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Retire un dossier des favoris du Finder."
        )

        @Argument(help: "Dossier à retirer (ex. /Volumes/media).")
        var path: String

        func run() throws {
            do {
                if try FinderFavorites.remove(path: path) {
                    print("Retiré des favoris du Finder : \(path)")
                } else {
                    print("Ce dossier n'est pas dans les favoris du Finder : \(path)")
                }
            } catch {
                printError(error.localizedDescription)
                throw ExitCode.failure
            }
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Liste les favoris du Finder accessibles en ce moment."
        )

        @Flag(help: "Sortie JSON.")
        var json = false

        @Flag(name: [.customShort("v"), .customLong("verbose")], help: "Afficher le nombre total d'éléments, accessibles ou non.")
        var verbose = false

        func run() throws {
            let paths = FinderFavorites.paths()
            if verbose {
                let total = FinderFavorites.itemCount().map(String.init) ?? "liste illisible"
                printError("Favoris : \(total) élément(s), \(paths.count) accessible(s).")
            }
            if json {
                try printJSON(paths)
            } else if paths.isEmpty {
                print("Aucun favori lisible dans la barre latérale du Finder.")
            } else {
                paths.forEach { print($0) }
            }
        }
    }
}
