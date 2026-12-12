import XCTest
@testable import ShareManCore

final class NFSVersionTests: XCTestCase {
    func testReadsWhatUsersType() {
        XCTAssertEqual(NFSVersion(argument: "3"), .v3)
        XCTAssertEqual(NFSVersion(argument: "v3"), .v3)
        XCTAssertEqual(NFSVersion(argument: "NFSv3"), .v3)
        XCTAssertEqual(NFSVersion(argument: "4"), .v4)
        XCTAssertEqual(NFSVersion(argument: "4.0"), .v4)
        XCTAssertEqual(NFSVersion(argument: "nfs4.1"), .v4_1)
        XCTAssertEqual(NFSVersion(argument: "auto"), .automatic)
        XCTAssertNil(NFSVersion(argument: "2"))
        XCTAssertNil(NFSVersion(argument: "4.2"))
    }

    func testMountOptions() {
        XCTAssertNil(NFSVersion.automatic.mountOption)
        XCTAssertEqual(NFSVersion.v3.mountOption, "vers=3")
        XCTAssertEqual(NFSVersion.v4.mountOption, "vers=4.0")
        XCTAssertEqual(NFSVersion.v4_1.mountOption, "vers=4.1")
        XCTAssertEqual(NFSVersion.default, .v3)
    }

    func testNFSConfiguration() {
        XCTAssertFalse(NFSClientConfiguration.setsVersion(in: "#\n# nfs.conf: the NFS configuration file\n#\n"))
        XCTAssertTrue(NFSClientConfiguration.setsVersion(in: "nfs.client.mount.options = vers=4.0\n"))
        XCTAssertTrue(NFSClientConfiguration.setsVersion(in: "nfs.client.mount.options=intr,nfsvers=3"))
        XCTAssertFalse(NFSClientConfiguration.setsVersion(in: "# nfs.client.mount.options = vers=4"))
        XCTAssertFalse(NFSClientConfiguration.setsVersion(in: "nfs.client.mount.options = intr,locallocks"))
        XCTAssertFalse(NFSClientConfiguration.setsVersion(in: "nfs.server.mount.options = vers=4"))
    }

    func testWhenMountNFSIsNeeded() throws {
        let nfs = try XCTUnwrap(URL(string: "nfs://10.0.0.40/mnt/d7"))
        func request(_ version: NFSVersion, _ url: URL = nfs) -> MountRequest {
            var request = MountRequest(url: url)
            request.nfsVersion = version
            return request
        }
        let plain = "#\n# nfs.conf: the NFS configuration file\n#\n"
        let forced = "nfs.client.mount.options = vers=4"
        XCTAssertFalse(NFSMounter.isNeeded(for: request(.automatic), nfsConfiguration: forced))
        XCTAssertFalse(NFSMounter.isNeeded(for: request(.v3), nfsConfiguration: plain))
        XCTAssertFalse(NFSMounter.isNeeded(for: request(.v3), nfsConfiguration: nil))
        XCTAssertTrue(NFSMounter.isNeeded(for: request(.v3), nfsConfiguration: forced))
        XCTAssertTrue(NFSMounter.isNeeded(for: request(.v4), nfsConfiguration: plain))
        XCTAssertTrue(NFSMounter.isNeeded(for: request(.v4_1), nfsConfiguration: nil))
        let smb = try XCTUnwrap(URL(string: "smb://nas/Public"))
        XCTAssertFalse(NFSMounter.isNeeded(for: request(.v4, smb), nfsConfiguration: nil))
    }

    func testSourceAndFolderName() throws {
        let url = try XCTUnwrap(ShareURL.make(kind: .nfs, host: "10.0.0.40", path: "/volume1/Mes films"))
        XCTAssertEqual(NFSMounter.source(of: url), "10.0.0.40:/volume1/Mes films")
        XCTAssertEqual(NFSMounter.folderName(for: url), "Mes films")

        let root = try ShareURL.parse("nfs://10.0.0.40/")
        XCTAssertEqual(NFSMounter.source(of: root), "10.0.0.40:/")
        XCTAssertEqual(NFSMounter.folderName(for: root), "10.0.0.40")

        let v6 = try XCTUnwrap(ShareURL.make(kind: .nfs, host: "fe80::1", path: "/data"))
        XCTAssertEqual(NFSMounter.source(of: v6), "[fe80::1]:/data")
        XCTAssertEqual(NFSMounter.folderName(for: v6), "data")
    }

    func testSameSource() {
        XCTAssertTrue(NFSMounter.sameSource("10.0.0.40:/mnt/d7", "10.0.0.40:/mnt/d7/"))
        XCTAssertTrue(NFSMounter.sameSource("10.0.0.40:/", "10.0.0.40:/"))
        XCTAssertFalse(NFSMounter.sameSource("10.0.0.40:/mnt/d7", "10.0.0.40:/mnt/d5"))
    }

    func testMountNFSErrors() throws {
        let url = try XCTUnwrap(URL(string: "nfs://10.0.0.40/nope"))
        let denied = NFSMounter.failure(
            fromOutput: "mount_nfs: can't mount /nope from 10.0.0.40 onto /Users/kawa/ShareMan/nope: Permission denied\n",
            url: url,
            version: .v4
        )
        guard case let .mountFailed(code, message) = denied else { return XCTFail("\(denied)") }
        XCTAssertEqual(code, 13)
        XCTAssertTrue(message.contains("Accès refusé"), message)
        XCTAssertTrue(message.contains("Permission denied"), message)

        let version = NFSMounter.failure(fromOutput: "mount_nfs: RPC prog. version wrong", url: url, version: .v4_1)
        guard case let .mountFailed(_, versionMessage) = version else { return XCTFail("\(version)") }
        XCTAssertTrue(versionMessage.contains("NFSv4.1"), versionMessage)

        let other = NFSMounter.failure(fromOutput: "mount_nfs: something odd", url: url, version: .v3)
        guard case let .mountFailed(_, otherMessage) = other else { return XCTFail("\(other)") }
        XCTAssertTrue(otherMessage.hasSuffix("en NFSv3 : something odd"), otherMessage)
    }

    func testParsesNfsstat() {
        let output = """
        /Volumes/d7 from 10.0.0.40:/mnt/d7
          -- Original mount options:
             General mount flags: 0x0
             NFS parameters: deadtimeout=45
             File system locations:
               /mnt/d7 @ 10.0.0.40 (10.0.0.40)
          -- Current mount parameters:
             General mount flags: 0x4000018 nodev,nosuid,multilabel
             NFS parameters: vers=3,tcp,port=2049,nomntudp,hard,nointr,noresvport,negnamecache,callback,nonamedattr,noacl,noaclonly,locks,quota,rsize=32768,wsize=32768,readahead=16,dsize=32768,rdirplus,nodumbtimer,timeo=10,maxgroups=16,acregmin=5,acregmax=60,acdirmin=5,acdirmax=60,deadtimeout=45,nomutejukebox,nonfc,sec=sys
             File system locations:
               /mnt/d7 @ 10.0.0.40 (10.0.0.40)
             Status flags: 0x0
        /Users/kawa/ShareMan/POOL2 from 10.0.0.175:/mnt/pve/POOL2
          -- Original mount options:
             General mount flags: 0x0
             NFS parameters: vers=4.0
          -- Current mount parameters:
             General mount flags: 0x4000018 nodev,nosuid,multilabel
             NFS parameters: vers=4.0,tcp,port=2049,hard,nointr,noresvport,callback,negnamecache,nonamedattr,noacl,noaclonly,locks,noquota,sec=sys
        """
        XCTAssertEqual(NFSMountVersions.parse(output), [
            "/Volumes/d7": "3",
            "/Users/kawa/ShareMan/POOL2": "4.0",
        ])
        XCTAssertEqual(NFSMountVersions.parse(output).compactMapValues(NFSVersion.init(reported:)), [
            "/Volumes/d7": .v3,
            "/Users/kawa/ShareMan/POOL2": .v4,
        ])
    }
}
