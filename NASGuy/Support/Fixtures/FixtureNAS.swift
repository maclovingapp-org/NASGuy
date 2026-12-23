#if DEBUG
import AppKit
import Foundation

/// A deterministic, in-memory Synology NAS used by fixture mode and tests.
///
/// It speaks the Synology Web API at the HTTP layer: requests arrive as the
/// real encoder produced them and responses are real envelopes, so the
/// production decoders, session pool, services, and stores all run
/// unmodified. It is compiled only into DEBUG builds.
actor FixtureNAS {
    // MARK: Identity

    static let password = "nasguy"
    static let otpCode = "123456"
    static let deviceToken = "fixture-trusted-device"
    static let selfSignedHost = "selfsigned.nas.test"
    static let unreachableHost = "unreachable.nas.test"
    static let certificate = CertificateInfo(
        subject: "selfsigned.nas.test", issuer: "Synology Inc. CA (Synology Inc.)",
        validFrom: Date(timeIntervalSince1970: 1_780_000_000), validUntil: Date(timeIntervalSince1970: 1_811_000_000),
        sha256Fingerprint: "3F:A2:91:0C:5B:77:E4:18:C2:6D:0A:9E:41:BB:73:25:8C:F0:16:D9:2A:4E:67:B3:05:C8:91:7D:E2:3A:6F:14",
        requestedHost: "selfsigned.nas.test", hostnameMatches: true, isSelfSigned: false)

    let mode: FixtureMode
    var latency: Duration

    init(mode: FixtureMode, latency: Duration = .milliseconds(35)) {
        self.mode = mode
        self.latency = latency
        for seed in FixtureCatalog.files() {
            nodes[seed.path] = Node(path: seed.path, isDirectory: seed.isDirectory, size: seed.size,
                                    modified: FixtureCatalog.baseDate.addingTimeInterval(-seed.ageDays * 86_400), owner: seed.owner)
        }
        tasks = FixtureNAS.seedTasks(mode: mode)
    }

    // MARK: State

    struct Node: Sendable {
        var path: String
        var isDirectory: Bool
        var size: Int64
        var modified: Date
        var owner: String
    }

    private struct SessionInfo {
        var account: String
        var context: String
    }

    private struct BackgroundTask {
        enum Kind { case copy, move, delete, search, compress, extract, size }
        var kind: Kind
        var paths: [String]
        var destination: String?
        var overwrite: Bool?
        var polls = 0
        var pattern = ""
        var finished = false
        var failed: [String] = []
    }

    private struct DownloadTaskState {
        var id: String
        var title: String
        var type: String
        var status: JSONValue
        var size: Int64
        var downloaded: Int64
        var uploaded: Int64
        var rate: Int64
        var upRate: Int64
        var destination: String
        var uri: String
        var created: Date
        var completed: Date?
        var errorDetail: String?
        var peers: Int?
        var seeders: Int?
    }

    private var nodes: [String: Node] = [:]
    private var sessions: [String: SessionInfo] = [:]
    private var backgroundTasks: [String: BackgroundTask] = [:]
    private var tasks: [DownloadTaskState]
    private var counter = 0
    private var utilizationTick = 0
    private var restartingUntil: Date?
    private var poweredOff = false
    private(set) var powerRequests: [String] = []
    private(set) var loginCount = 0
    private(set) var requestLog: [String] = []

    // MARK: Test controls

    func expireAllSessions() { sessions.removeAll() }
    func setLatency(_ value: Duration) { latency = value }
    func node(at path: String) -> Node? { nodes[path] }
    func taskCount() -> Int { tasks.count }
    func downloadTaskStatus(id: String) -> String? { tasks.first { $0.id == id }?.status.string }

    var isReachable: Bool {
        if mode == .offline || poweredOff { return false }
        if let until = restartingUntil {
            if Date() < until { return false }
            restartingUntil = nil
        }
        return true
    }

    // MARK: Dispatch

    func handle(host: String, path: String, params rawParams: [String: String]) async -> JSONValue {
        try? await Task.sleep(for: latency)
        // DSM JSON-decodes parameters for JSON-format APIs; mirror that so
        // quoted strings ("size") are read as their values.
        let params = rawParams.mapValues { $0.hasPrefix("[") ? $0 : Self.decodeString($0) }
        let api = params["api"] ?? ""
        let method = params["method"] ?? ""
        requestLog.append("\(api).\(method)")
        if api == "SYNO.API.Info" {
            return success(catalogResponse(query: params["query"] ?? "all"))
        }
        if api == "SYNO.API.Auth" {
            return method == "logout" ? logout(params) : login(params)
        }
        guard let sid = params["_sid"], let session = sessions[sid] else { return failure(119) }
        let isAdmin = session.account != "viewer"
        switch api {
        case "SYNO.FileStation.List": return fileList(method: method, params: params)
        case "SYNO.FileStation.CreateFolder": return createFolder(params)
        case "SYNO.FileStation.Rename": return rename(params)
        case "SYNO.FileStation.CopyMove", "SYNO.FileStation.Delete", "SYNO.FileStation.Compress", "SYNO.FileStation.Extract",
             "SYNO.FileStation.DirSize": return background(api: api, method: method, params: params)
        case "SYNO.FileStation.Search": return search(method: method, params: params)
        case "SYNO.FileStation.Sharing": return sharing(params)
        case "SYNO.DownloadStation.Task":
            guard mode != .limitedPermissions else { return failure(102) }
            return downloadTask(method: method, params: params)
        case "SYNO.DownloadStation2.Task.BT", "SYNO.DownloadStation2.Task.BT.File",
             "SYNO.DownloadStation2.Task.BT.Tracker", "SYNO.DownloadStation2.Task.BT.Peer":
            guard mode != .limitedPermissions else { return failure(102) }
            return torrentDetail(api: api, method: method, params: params)
        case "SYNO.DownloadStation.Info":
            if method == "setserverconfig" {
                for (key, value) in params where key.hasSuffix("_max_download") || key.hasSuffix("_max_upload") { speedLimits[key] = Int64(value) ?? 0 }
                if let folder = params["default_destination"] { defaultDestination = folder }
                return success(.null)
            }
            return success(.object(["default_destination": .string(defaultDestination), "is_manager": .bool(isAdmin), "version_string": "4.0.1-4718"]
                .merging(speedLimits.mapValues { .int($0) }) { first, _ in first }))
        case "SYNO.DownloadStation.Schedule":
            if method == "setconfig" { scheduleEnabled = params["enabled"] == "true"; return success(.null) }
            return success(["enabled": .bool(scheduleEnabled), "emule_enabled": false])
        case "SYNO.Core.System":
            guard isAdmin else { return failure(105) }
            if method == "reboot" || method == "shutdown" { return power(method) }
            return success(systemInfo())
        case "SYNO.DSM.Info":
            return success(dsmInfo())
        case "SYNO.Core.System.Utilization":
            guard isAdmin else { return failure(105) }
            return success(utilization())
        case "SYNO.Storage.CGI.Storage":
            guard isAdmin else { return failure(105) }
            return success(storage())
        default:
            return failure(102)
        }
    }

    private func success(_ data: JSONValue) -> JSONValue { ["success": true, "data": data] }

    private func failure(_ code: Int, paths: [String] = [], nested: Int? = nil) -> JSONValue {
        var error: [String: JSONValue] = ["code": .int(Int64(code))]
        if !paths.isEmpty { error["errors"] = .array(paths.map { ["code": .int(Int64(nested ?? code)), "path": .string($0)] }) }
        return ["success": false, "error": .object(error)]
    }

    private func catalogResponse(query: String) -> JSONValue {
        let full = FixtureCatalog.catalog(includeDownloadStation: mode != .limitedPermissions)
        guard query != "all", let object = full.object else { return full }
        let wanted = Set(query.split(separator: ",").map(String.init))
        return .object(object.filter { wanted.contains($0.key) })
    }

    // MARK: Auth

    private func login(_ params: [String: String]) -> JSONValue {
        loginCount += 1
        let account = params["account"] ?? ""
        let password = params["passwd"] ?? ""
        switch account {
        case "locked": return failure(407)
        case "disabled": return failure(401)
        case "expired": return failure(410)
        case "admin", "viewer", "otp":
            guard password == Self.password else { return failure(400) }
        default:
            return failure(400)
        }
        var deviceID: String?
        if account == "otp" {
            let trusted = params["device_id"] == Self.deviceToken
            if !trusted {
                guard let code = params["otp_code"], !code.isEmpty else { return failure(403) }
                guard code == Self.otpCode else { return failure(404) }
                if params["enable_device_token"] == "yes" { deviceID = Self.deviceToken }
            }
        }
        counter += 1
        let sid = "fixture-sid-\(counter)"
        sessions[sid] = SessionInfo(account: account, context: params["session"] ?? "")
        var data: [String: JSONValue] = ["sid": .string(sid), "synotoken": .string("fixture-token-\(counter)"), "is_portal_port": false]
        if let deviceID { data["did"] = .string(deviceID) }
        return success(.object(data))
    }

    private func logout(_ params: [String: String]) -> JSONValue {
        if let sid = params["_sid"] { sessions[sid] = nil }
        return success(.null)
    }

    // MARK: File Station

    private func children(of folder: String) -> [Node] {
        nodes.values.filter { $0.path != folder && RemotePath.parent(of: $0.path) == folder && $0.path != "/" }
    }

    private func entry(_ node: Node, share: Bool = false) -> JSONValue {
        let mtime = Int64(node.modified.timeIntervalSince1970)
        let ext = (node.path as NSString).pathExtension.uppercased()
        return [
            "isdir": .bool(node.isDirectory),
            "name": .string(RemotePath.lastComponent(node.path)),
            "path": .string(node.path),
            "additional": [
                "volume_status": share ? ["freespace": .int(volumeBytes.total - volumeBytes.used), "totalspace": .int(volumeBytes.total), "readonly": false] : .null,
                "real_path": .string("/volume1" + node.path),
                // DSM sometimes sends sizes as strings; mirror that variance.
                "size": node.size % 2 == 0 ? .int(node.size) : .string(String(node.size)),
                "owner": ["user": .string(node.owner), "group": "users", "uid": 1026, "gid": 100],
                "time": ["mtime": .int(mtime), "crtime": .int(mtime - 86_400), "atime": .int(mtime), "ctime": .int(mtime)],
                "perm": ["posix": node.isDirectory ? 777 : 644, "is_acl_mode": true],
                "type": .string(node.isDirectory ? "" : ext),
            ],
        ]
    }

    private func sorted(_ items: [Node], params: [String: String]) -> [Node] {
        let ascending = (params["sort_direction"] ?? "asc") != "desc"
        let key = params["sort_by"] ?? "name"
        let result = items.sorted { lhs, rhs in
            let ordered: Bool
            switch key {
            case "size": ordered = lhs.size == rhs.size ? lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending : lhs.size < rhs.size
            case "mtime", "crtime": ordered = lhs.modified == rhs.modified ? lhs.path < rhs.path : lhs.modified < rhs.modified
            case "type":
                let l = (lhs.path as NSString).pathExtension, r = (rhs.path as NSString).pathExtension
                ordered = l == r ? lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending : l < r
            case "user": ordered = lhs.owner == rhs.owner ? lhs.path < rhs.path : lhs.owner < rhs.owner
            default: ordered = RemotePath.lastComponent(lhs.path).localizedStandardCompare(RemotePath.lastComponent(rhs.path)) == .orderedAscending
            }
            return ordered
        }
        return ascending ? result : result.reversed()
    }

    private func fileList(method: String, params: [String: String]) -> JSONValue {
        let offset = Int(params["offset"] ?? "0") ?? 0
        let limit = Int(params["limit"] ?? "0") ?? 0
        switch method {
        case "list_share":
            let shares = sorted(children(of: "/"), params: params)
            let page = Array(shares.dropFirst(offset).prefix(limit > 0 ? limit : shares.count))
            return success(["shares": .array(page.map { entry($0, share: true) }), "total": .int(Int64(shares.count)), "offset": .int(Int64(offset))])
        case "list":
            guard let folder = params["folder_path"].map(Self.decodeString), let node = nodes[folder], node.isDirectory else {
                return failure(408)
            }
            var items = children(of: folder)
            switch params["filetype"].map(Self.decodeString) {
            case "dir": items = items.filter(\.isDirectory)
            case "file": items = items.filter { !$0.isDirectory }
            default: break
            }
            items = sorted(items, params: params)
            let page = Array(items.dropFirst(offset).prefix(limit > 0 ? limit : items.count))
            return success(["files": .array(page.map { entry($0) }), "total": .int(Int64(items.count)), "offset": .int(Int64(offset))])
        case "getinfo":
            let paths = Self.decodeList(params["path"] ?? "")
            return success(["files": .array(paths.map { path in
                if let node = nodes[path] { return entry(node) }
                return ["code": 408, "path": .string(path)]
            })])
        default:
            return failure(103)
        }
    }

    private func createFolder(_ params: [String: String]) -> JSONValue {
        let parent = Self.decodeList(params["folder_path"] ?? "").first ?? ""
        let name = Self.decodeList(params["name"] ?? "").first ?? ""
        guard nodes[parent]?.isDirectory == true || params["force_parent"] == "true" else { return failure(408) }
        guard !name.isEmpty, !name.contains("/") else { return failure(418) }
        let path = RemotePath.join(parent, name)
        if nodes[path] != nil { return failure(1100, paths: [path], nested: 414) }
        nodes[path] = Node(path: path, isDirectory: true, size: 0, modified: .now, owner: "admin")
        return success(["folders": [["isdir": true, "name": .string(name), "path": .string(path)]]])
    }

    private func rename(_ params: [String: String]) -> JSONValue {
        let path = Self.decodeList(params["path"] ?? "").first ?? ""
        let name = Self.decodeList(params["name"] ?? "").first ?? ""
        guard let node = nodes[path] else { return failure(408) }
        guard !name.isEmpty, !name.contains("/") else { return failure(418) }
        let newPath = RemotePath.join(RemotePath.parent(of: path), name)
        if nodes[newPath] != nil { return failure(414, paths: [newPath]) }
        move(node.path, to: newPath)
        return success(["files": [entry(nodes[newPath]!)]])
    }

    private func move(_ path: String, to newPath: String) {
        for (key, var value) in nodes where RemotePath.isWithin(key, ancestor: path) {
            nodes[key] = nil
            value.path = newPath + key.dropFirst(path.count)
            nodes[value.path] = value
        }
    }

    private func copy(_ path: String, to newPath: String) {
        for (key, var value) in nodes where RemotePath.isWithin(key, ancestor: path) {
            value.path = newPath + key.dropFirst(path.count)
            nodes[value.path] = value
        }
    }

    private func remove(_ path: String) {
        for key in nodes.keys where RemotePath.isWithin(key, ancestor: path) { nodes[key] = nil }
    }

    private func background(api: String, method: String, params: [String: String]) -> JSONValue {
        switch method {
        case "start":
            counter += 1
            let id = "FixtureTask\(counter)"
            let paths = api.hasSuffix("Extract") ? [Self.decodeString(params["file_path"] ?? "")] : Self.decodeList(params["path"] ?? "")
            guard paths.allSatisfy({ nodes[$0] != nil }) else { return failure(408, paths: paths.filter { nodes[$0] == nil }) }
            if api.hasSuffix("Delete") {
                backgroundTasks[id] = BackgroundTask(kind: .delete, paths: paths)
            } else if api.hasSuffix("DirSize") {
                backgroundTasks[id] = BackgroundTask(kind: .size, paths: paths)
            } else if api.hasSuffix("Compress") {
                backgroundTasks[id] = BackgroundTask(kind: .compress, paths: paths, destination: Self.decodeString(params["dest_file_path"] ?? ""))
            } else if api.hasSuffix("Extract") {
                backgroundTasks[id] = BackgroundTask(kind: .extract, paths: paths, destination: Self.decodeString(params["dest_folder_path"] ?? ""))
            } else {
                let destination = params["dest_folder_path"].map(Self.decodeString) ?? ""
                guard nodes[destination]?.isDirectory == true else { return failure(408, paths: [destination]) }
                let overwrite = params["overwrite"].map { $0 == "true" }
                backgroundTasks[id] = BackgroundTask(kind: params["remove_src"] == "true" ? .move : .copy, paths: paths,
                                                     destination: destination, overwrite: overwrite)
            }
            return success(["taskid": .string(id)])
        case "status":
            let id = params["taskid"].map(Self.decodeString) ?? ""
            guard var task = backgroundTasks[id] else { return failure(599) }
            if let destination = task.destination, task.overwrite == nil, [.copy, .move].contains(task.kind) {
                let conflicts = task.paths.map { RemotePath.join(destination, RemotePath.lastComponent($0)) }.filter { nodes[$0] != nil }
                if !conflicts.isEmpty {
                    backgroundTasks[id] = nil
                    return failure(1003, paths: conflicts)
                }
            }
            task.polls += 1
            let total = Int64(task.paths.count * 1_000_000)
            if task.polls >= 3 {
                if !task.finished { apply(&task) }
                task.finished = true
            }
            backgroundTasks[id] = task
            var data: [String: JSONValue] = [
                "finished": .bool(task.finished),
                "progress": .double(min(1, Double(task.polls) / 3)),
                "processed_size": .int(total * Int64(min(task.polls, 3)) / 3),
                "total": .int(total),
                "processed_num": .int(Int64(min(task.polls, 3))),
            ]
            if task.kind == .size {
                let inside = nodes.values.filter { node in task.paths.contains { node.path != $0 && RemotePath.isWithin(node.path, ancestor: $0) } }
                data["total_size"] = .int(inside.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) })
                data["num_file"] = .int(Int64(inside.count { !$0.isDirectory }))
                data["num_dir"] = .int(Int64(inside.count { $0.isDirectory }))
            }
            if !task.failed.isEmpty {
                data["errors"] = .array(task.failed.map { ["code": 407, "path": .string($0)] })
            }
            return success(.object(data))
        case "stop":
            backgroundTasks[params["taskid"].map(Self.decodeString) ?? ""] = nil
            return success(.null)
        default:
            return failure(103)
        }
    }

    private func apply(_ task: inout BackgroundTask) {
        switch task.kind {
        case .delete:
            for path in task.paths {
                if path.contains("locked") { task.failed.append(path); continue }
                remove(path)
            }
        case .copy, .move:
            guard let destination = task.destination else { return }
            for path in task.paths {
                let target = RemotePath.join(destination, RemotePath.lastComponent(path))
                if nodes[target] != nil {
                    if task.overwrite == false { continue }
                    remove(target)
                }
                task.kind == .move ? move(path, to: target) : copy(path, to: target)
            }
        case .compress:
            guard let archive = task.destination else { return }
            nodes[archive] = Node(path: archive, isDirectory: false, size: 1_200_000, modified: .now, owner: "admin")
        case .extract:
            guard let destination = task.destination, let archive = task.paths.first else { return }
            let name = (RemotePath.lastComponent(archive) as NSString).deletingPathExtension
            let folder = RemotePath.join(destination, name)
            nodes[folder] = Node(path: folder, isDirectory: true, size: 0, modified: .now, owner: "admin")
        case .search, .size:
            break
        }
    }

    private func search(method: String, params: [String: String]) -> JSONValue {
        switch method {
        case "start":
            counter += 1
            let id = "FixtureSearch\(counter)"
            let folders = Self.decodeList(params["folder_path"] ?? "")
            backgroundTasks[id] = BackgroundTask(kind: .search, paths: folders, pattern: Self.decodeString(params["pattern"] ?? ""))
            return success(["taskid": .string(id), "has_not_index_share": false])
        case "list":
            let id = params["taskid"].map(Self.decodeString) ?? ""
            guard var task = backgroundTasks[id] else { return failure(599) }
            task.polls += 1
            backgroundTasks[id] = task
            let needle = task.pattern.replacingOccurrences(of: "*", with: "").lowercased()
            let matches = nodes.values.filter { node in
                task.paths.contains { RemotePath.isWithin(node.path, ancestor: $0) && node.path != $0 }
                    && RemotePath.lastComponent(node.path).lowercased().contains(needle)
            }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            let offset = Int(params["offset"] ?? "0") ?? 0
            let limit = Int(params["limit"] ?? "100") ?? 100
            let page = Array(matches.dropFirst(offset).prefix(limit))
            return success(["files": .array(page.map { entry($0) }), "total": .int(Int64(matches.count)),
                            "offset": .int(Int64(offset)), "finished": .bool(task.polls >= 2)])
        case "stop", "clean":
            if method == "clean" { backgroundTasks[params["taskid"].map(Self.decodeString) ?? ""] = nil }
            return success(.null)
        default:
            return failure(103)
        }
    }

    private func sharing(_ params: [String: String]) -> JSONValue {
        let paths = Self.decodeList(params["path"] ?? "")
        let links: [JSONValue] = paths.map { path in
            counter += 1
            guard nodes[path] != nil else { return ["error": 408, "path": .string(path)] }
            var link: [String: JSONValue] = [
                "id": .string("FixtureLink\(counter)"),
                "url": .string("https://gofile.me/fixture/Link\(counter)"),
                "path": .string(path),
                "name": .string(RemotePath.lastComponent(path)),
                "has_password": .bool(!(params["password"] ?? "").isEmpty),
                "error": 0,
            ]
            if let expiry = params["date_expired"] { link["date_expired"] = .string(Self.decodeString(expiry)) }
            return .object(link)
        }
        return success(["links": .array(links)])
    }

    // MARK: Transfers

    /// Content of a fixture file (deterministic bytes; large files are capped
    /// so fixture downloads stay quick).
    func downloadPayload(params: [String: String]) -> (length: Int64, isImage: Bool)? {
        let path = Self.decodeList(params["path"] ?? "").first ?? ""
        guard let node = nodes[path] else { return nil }
        if node.isDirectory { return (4_096, false) }
        return (min(node.size, 12 * 1024 * 1024), false)
    }

    func thumbnailExists(path: String) -> Bool { nodes[path] != nil }

    func acceptUpload(folder: String, filename: String, length: Int64, overwrite: String?) -> JSONValue {
        let path = RemotePath.join(folder, filename)
        if nodes[path] != nil {
            switch overwrite {
            case "true": break
            case "false": return success(["skip": true])
            default: return failure(1805, paths: [path])
            }
        }
        var current = ""
        for component in folder.split(separator: "/") {
            current += "/" + component
            if nodes[current] == nil { nodes[current] = Node(path: current, isDirectory: true, size: 0, modified: .now, owner: "admin") }
        }
        nodes[path] = Node(path: path, isDirectory: false, size: length, modified: .now, owner: "admin")
        return success(["blSkip": false, "file": .string(filename)])
    }

    // MARK: Download Station

    private static func seedTasks(mode: FixtureMode) -> [DownloadTaskState] {
        let now = FixtureCatalog.baseDate
        var result: [DownloadTaskState] = [
            DownloadTaskState(id: "dbid_101", title: "ubuntu-24.04.1-desktop-amd64.iso", type: "bt", status: "downloading",
                              size: 6_203_355_136, downloaded: 2_605_409_157, uploaded: 180_112_004, rate: 8_806_400, upRate: 122_880,
                              destination: "Downloads/ISOs", uri: "magnet:?xt=urn:btih:fixture", created: now.addingTimeInterval(-7_200),
                              peers: 34, seeders: 21),
            DownloadTaskState(id: "dbid_102", title: "debian-12.7.0-amd64-netinst.iso", type: "https", status: "finished",
                              size: 661_651_456, downloaded: 661_651_456, uploaded: 0, rate: 0, upRate: 0,
                              destination: "Downloads/ISOs", uri: "https://example.com/debian.iso", created: now.addingTimeInterval(-86_400 * 2),
                              completed: now.addingTimeInterval(-86_000 * 2)),
            DownloadTaskState(id: "dbid_103", title: "Fedora-Workstation-Live-x86_64-41.iso", type: "bt", status: .int(3),
                              size: 2_295_595_008, downloaded: 413_207_101, uploaded: 20_110_220, rate: 0, upRate: 0,
                              destination: "Downloads/ISOs", uri: "magnet:?xt=urn:btih:fixture2", created: now.addingTimeInterval(-40_000),
                              peers: 0, seeders: 0),
            DownloadTaskState(id: "dbid_104", title: "project-archive-2025.tar.gz", type: "ftp", status: "waiting",
                              size: 0, downloaded: 0, uploaded: 0, rate: 0, upRate: 0,
                              destination: "Backups", uri: "ftp://files.example.com/archive.tar.gz", created: now.addingTimeInterval(-600)),
            DownloadTaskState(id: "dbid_105", title: "linuxmint-22-cinnamon-64bit.iso", type: "bt", status: "seeding",
                              size: 2_902_458_368, downloaded: 2_902_458_368, uploaded: 1_440_220_117, rate: 0, upRate: 412_000,
                              destination: "Downloads/ISOs", uri: "magnet:?xt=urn:btih:fixture3", created: now.addingTimeInterval(-86_400 * 5),
                              completed: now.addingTimeInterval(-86_400 * 4), peers: 8, seeders: 2),
            DownloadTaskState(id: "dbid_108", title: "Modern Family (2009) Season 1-11 S01-S11 (1080p Mixed x265 HEVC 10bit AAC 5.1 Silence)", type: "bt",
                              status: "downloading", size: 187_000_000_000, downloaded: 2_684_354_560, uploaded: 0, rate: 14_050_000, upRate: 0,
                              destination: "Downloads/Torrent", uri: "Modern Family (2009) Season 1-11.torrent", created: now.addingTimeInterval(-1_800),
                              peers: 16, seeders: 7),
        ]
        if mode == .warnings {
            result.append(DownloadTaskState(id: "dbid_106", title: "conference-recording-final.mp4", type: "https", status: "error",
                                            size: 1_802_441_000, downloaded: 120_000_000, uploaded: 0, rate: 0, upRate: 0,
                                            destination: "Downloads", uri: "https://example.com/rec.mp4", created: now.addingTimeInterval(-3_000),
                                            errorDetail: "broken_link"))
            result.append(DownloadTaskState(id: "dbid_107", title: "nightly-build.dmg", type: "http", status: "future_status_value",
                                            size: 402_000_000, downloaded: 10_000_000, uploaded: 0, rate: 0, upRate: 0,
                                            destination: "Downloads", uri: "http://example.com/nightly.dmg", created: now.addingTimeInterval(-900)))
        }
        if UserDefaults.standard.bool(forKey: "NASGuyListing") {
            let names = ["dbid_101": "harbor-timelapse-4k.mov", "dbid_102": "field-recordings.zip", "dbid_103": "map-tiles-north.tar",
                         "dbid_104": "studio-archive.tar.gz", "dbid_105": "open-textures-pack.zip", "dbid_108": "Coastline Photo Library"]
            for index in result.indices {
                result[index].title = names[result[index].id] ?? result[index].title
                result[index].destination = result[index].destination.replacingOccurrences(of: "ISOs", with: "Media")
            }
        }
        return result
    }

    private func downloadTask(method: String, params: [String: String]) -> JSONValue {
        switch method {
        case "list":
            advanceTasks()
            let limit = Int(params["limit"] ?? "-1") ?? -1
            let page = limit > 0 ? Array(tasks.prefix(limit)) : tasks
            return success(["tasks": .array(page.map(taskEntry)), "total": .int(Int64(tasks.count)), "offset": 0])
        case "create":
            guard let uri = params["uri"], !uri.isEmpty else { return failure(400) }
            counter += 1
            let title = URL(string: uri)?.lastPathComponent.nilIfEmpty ?? "New download"
            let type = uri.hasPrefix("magnet:") ? "bt" : (URL(string: uri)?.scheme ?? "http")
            tasks.append(DownloadTaskState(id: "dbid_\(200 + counter)", title: uri.hasPrefix("magnet:") ? "Magnet download \(counter)" : title,
                                           type: type, status: "waiting", size: 750_000_000, downloaded: 0, uploaded: 0,
                                           rate: 4_200_000, upRate: 0, destination: params["destination"] ?? "Downloads", uri: uri, created: .now))
            return success(.null)
        case "edit":
            let ids = (params["id"] ?? "").split(separator: ",").map(String.init)
            for index in tasks.indices where ids.contains(tasks[index].id) { tasks[index].destination = params["destination"] ?? tasks[index].destination }
            return success(.array(ids.map { ["id": .string($0), "error": 0] }))
        case "pause", "resume", "delete":
            let ids = (params["id"] ?? "").split(separator: ",").map(String.init)
            var results: [JSONValue] = []
            for id in ids {
                guard let index = tasks.firstIndex(where: { $0.id == id }) else {
                    results.append(["id": .string(id), "error": 404]); continue
                }
                switch method {
                case "pause": tasks[index].status = "paused"
                case "resume": tasks[index].status = tasks[index].downloaded >= tasks[index].size && tasks[index].size > 0 ? "seeding" : "downloading"
                    if tasks[index].rate == 0 { tasks[index].rate = 3_100_000 }
                default: tasks.remove(at: index)
                }
                results.append(["id": .string(id), "error": 0])
            }
            return success(.array(results))
        default:
            return failure(103)
        }
    }

    func acceptTorrent(filename: String, destination: String?) -> JSONValue {
        counter += 1
        tasks.append(DownloadTaskState(id: "dbid_\(300 + counter)", title: (filename as NSString).deletingPathExtension, type: "bt",
                                       status: "waiting", size: 1_200_000_000, downloaded: 0, uploaded: 0, rate: 5_000_000, upRate: 50_000,
                                       destination: destination ?? "Downloads", uri: "", created: .now, peers: 5, seeders: 3))
        return success(.null)
    }

    /// Advances with every task list request, so reported speeds wander like a real swarm's.
    private var rateTick = 0
    private var speedLimits: [String: Int64] = ["bt_max_download": 0, "bt_max_upload": 0, "http_max_download": 0]
    private var defaultDestination = "Downloads"
    private var scheduleEnabled = false

    /// A task's speed at the current tick: its base rate, rising and dipping by
    /// up to about a quarter, differently for every task.
    private func liveRate(_ base: Int64, id: String) -> Int64 {
        guard base > 0 else { return 0 }
        let phase = Double(id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % 97)
        let t = Double(rateTick)
        let wobble = 1 + 0.16 * sin(t * 0.7 + phase) + 0.08 * sin(t * 1.9 + phase * 0.5) + 0.04 * sin(t * 4.3 + phase * 0.3)
        return Int64(Double(base) * wobble)
    }

    private func advanceTasks() {
        rateTick += 1
        for index in tasks.indices {
            let status = tasks[index].status.string ?? ""
            if status == "waiting", tasks[index].rate > 0 { tasks[index].status = "downloading"; continue }
            guard status == "downloading" else { continue }
            tasks[index].downloaded = min(tasks[index].size, tasks[index].downloaded + tasks[index].rate)
            tasks[index].uploaded += tasks[index].upRate
            if tasks[index].downloaded >= tasks[index].size, tasks[index].size > 0 {
                tasks[index].status = tasks[index].type == "bt" ? "seeding" : "finished"
                tasks[index].completed = .now
            }
        }
    }

    private func taskEntry(_ task: DownloadTaskState) -> JSONValue {
        let active = task.status.string == "downloading"
        var detail: [String: JSONValue] = [
            "destination": .string(task.destination), "uri": .string(task.uri),
            "create_time": .string(String(Int64(task.created.timeIntervalSince1970))),
            "completed_time": task.completed.map { .int(Int64($0.timeIntervalSince1970)) } ?? .int(0),
            "priority": "auto",
        ]
        if task.type == "bt", task.size > 0 {
            let pieces = Int64((Double(task.size) / 4_194_304).rounded(.up))
            detail["total_pieces"] = .int(pieces)
            detail["seedelapsed"] = .int(task.status.string == "seeding" ? 86_400 + 3_600 * 3 : 0)
        }
        if let peers = task.peers { detail["connected_peers"] = .int(Int64(peers)); detail["total_peers"] = .int(Int64(peers + 12)) }
        if let seeders = task.seeders { detail["connected_seeders"] = .int(Int64(seeders)); detail["connected_leechers"] = .int(Int64(max(0, (task.peers ?? 0) - seeders))) }
        var entry: [String: JSONValue] = [
            "id": .string(task.id), "title": .string(task.title), "type": .string(task.type), "status": task.status,
            "size": .string(String(task.size)), "username": "admin",
            "additional": [
                "detail": .object(detail),
                "transfer": [
                    "size_downloaded": .string(String(task.downloaded)), "size_uploaded": .string(String(task.uploaded)),
                    "downloaded_pieces": .int(task.size > 0 ? Int64(Double(task.downloaded) / 4_194_304) : 0),
                    "speed_download": .int(active ? liveRate(task.rate, id: task.id) : 0),
                    "speed_upload": .int(active || task.status.string == "seeding" ? liveRate(task.upRate, id: task.id + "up") : 0),
                ],
                "file": .array(Self.files(for: task)),
            ],
        ]
        if let errorDetail = task.errorDetail { entry["status_extra"] = ["error_detail": .string(errorDetail)] }
        return .object(entry)
    }

    /// A task's files: one for single-file torrents, a whole TV series (one
    /// file per episode, plus extras) for the big multi-file one.
    private static func files(for task: DownloadTaskState) -> [JSONValue] {
        guard task.type == "bt" else { return [] }
        guard task.id == "dbid_108" else {
            return [["filename": .string(task.title), "size": .string(String(task.size)),
                     "size_downloaded": .string(String(task.downloaded)), "priority": "normal"]]
        }
        if UserDefaults.standard.bool(forKey: "NASGuyListing") {
            let each = task.size / 120
            return (1...120).map { number in
                ["filename": .string(String(format: "Harbor/coast-%03d.tif", number)), "size": .string(String(each)),
                 "size_downloaded": .string(number < 3 ? String(each) : "0"), "priority": "normal"]
            }
        }
        let episodes = [24, 24, 24, 24, 24, 24, 22, 22, 22, 22, 18]
        var names: [String] = []
        for (season, count) in episodes.enumerated() {
            let folder = "Season \(season + 1)"
            for episode in 1...count {
                names.append(String(format: "%@/Modern Family S%02dE%02d 1080p x265 10bit AAC 5.1 Silence.mkv", folder, season + 1, episode))
            }
            names.append("\(folder)/Subs/English.srt")
        }
        names += ["Extras/Gag Reel S01.mkv", "Extras/Deleted Scenes S03.mkv", "Extras/Cast Interviews.mkv", "Info.nfo", "Cover.jpg"]
        let each = task.size / Int64(names.count)
        var remaining = task.downloaded
        return names.enumerated().map { index, name in
            let size = name.hasSuffix(".mkv") ? each : 48_000
            let done = min(size, max(0, remaining)); remaining -= done
            let priority = name.hasPrefix("Extras") ? "low" : (name.hasPrefix("Season 1/") ? "high" : "normal")
            return ["filename": .string(name), "size": .string(String(size)), "size_downloaded": .string(String(done)),
                    "priority": .string(priority), "wanted": .bool(!name.hasSuffix(".nfo")), "index": .int(Int64(index))]
        }
    }

    // MARK: Torrent details (Download Station 2)

    /// Per-task edits made through the BT APIs.
    private var fileOverrides: [String: [Int: (wanted: Bool?, priority: String?)]] = [:]
    private var trackerLists: [String: [String]] = [:]
    private var torrentSettings: [String: [String: JSONValue]] = [:]

    private static let defaultTrackers = ["udp://tracker.opentrackr.org:1337/announce", "udp://open.demonii.com:1337/announce",
                                          "https://tracker.example.org/announce"]

    private func torrentDetail(api: String, method: String, params: [String: String]) -> JSONValue {
        let id = params["task_id"] ?? ""
        guard let task = tasks.first(where: { $0.id == id }), task.type == "bt" else { return failure(1906) }
        if api == "SYNO.DownloadStation2.Task.BT" {
            if method == "set" {
                var stored = torrentSettings[id] ?? [:]
                for key in ["max_download_rate", "max_upload_rate", "max_peers", "seeding_ratio", "seeding_interval"] {
                    if let raw = params[key], let value = Int64(raw) { stored[key] = .int(value) }
                }
                torrentSettings[id] = stored
                return success(.null)
            }
            var values: [String: JSONValue] = ["destination": .string(task.destination), "max_download_rate": 0, "max_upload_rate": 0,
                                               "max_peers": 100, "seeding_ratio": 100, "seeding_interval": 0, "priority": "auto"]
            for (key, value) in torrentSettings[id] ?? [:] { values[key] = value }
            return success(["task": .object(values)])
        }
        // Like DSM, the lists only answer while a task is downloading or seeding.
        let status = task.status.string ?? ""
        guard status == "downloading" || status == "seeding" else { return failure(1913) }
        switch (api, method) {
        case ("SYNO.DownloadStation2.Task.BT.File", "list"):
            let all = Self.files(for: task).enumerated().map { position, entry -> JSONValue in
                let index = entry["index"]?.int ?? position
                let override = fileOverrides[id]?[index]
                return ["index": .int(Int64(index)), "name": entry["filename"] ?? "", "size": .int(entry["size"]?.int64 ?? 0),
                        "size_downloaded": .int(entry["size_downloaded"]?.int64 ?? 0),
                        "priority": .string(override?.priority ?? entry["priority"]?.string ?? "normal"),
                        "wanted": .bool(override?.wanted ?? entry["wanted"]?.bool ?? true)]
            }
            let offset = Int(params["offset"] ?? "0") ?? 0
            let limit = Int(params["limit"] ?? "-1") ?? -1
            let page = Array(all.dropFirst(offset).prefix(limit > 0 ? limit : all.count))
            return success(["items": .array(page), "total": .int(Int64(all.count)), "offset": .int(Int64(offset))])
        case ("SYNO.DownloadStation2.Task.BT.File", "set"):
            let indexes = (try? JSONValue.parse(Data((params["index"] ?? "[]").utf8)))?.array?.compactMap(\.int) ?? []
            guard !indexes.isEmpty else { return failure(101) }
            var overrides = fileOverrides[id] ?? [:]
            for index in indexes {
                var entry = overrides[index] ?? (nil, nil)
                if let wanted = params["wanted"] { entry.wanted = wanted == "true" }
                if let priority = params["priority"] { entry.priority = priority }
                overrides[index] = entry
            }
            fileOverrides[id] = overrides
            return success(.null)
        case ("SYNO.DownloadStation2.Task.BT.Tracker", "list"):
            let urls = trackerLists[id] ?? Self.defaultTrackers
            let items: [JSONValue] = urls.enumerated().map { index, url in
                let working = !url.contains("demonii")
                return ["url": .string(url), "status": .string(working ? "Success" : "Connection timed out"),
                        "update_timer": .int(Int64(working ? 1_740 - index * 300 : 120)),
                        "seeds": .int(working ? Int64(42 + index * 9) : -1), "peers": .int(working ? Int64(17 + index * 4) : -1)]
            }
            return success(["items": .array(items), "total": .int(Int64(items.count))])
        case ("SYNO.DownloadStation2.Task.BT.Tracker", "add"):
            let added = Self.decodeList(params["tracker"] ?? "[]")
            var urls = trackerLists[id] ?? Self.defaultTrackers
            for url in added where !urls.contains(url) { urls.append(url) }
            trackerLists[id] = urls
            return success(.null)
        case ("SYNO.DownloadStation2.Task.BT.Tracker", "delete"):
            let removed = Set(Self.decodeList(params["tracker"] ?? "[]"))
            trackerLists[id] = (trackerLists[id] ?? Self.defaultTrackers).filter { !removed.contains($0) }
            return success(.null)
        case ("SYNO.DownloadStation2.Task.BT.Peer", "list"):
            let clients = ["qBittorrent/4.6.5", "Transmission 4.0.6", "libtorrent (Rasterbar) 2.0.10", "μTorrent 3.6.0", "Deluge 2.1.1"]
            let count = task.peers ?? 6
            let items: [JSONValue] = (0..<count).map { index in
                let progress = Double((index * 37 + 11) % 100) / 100
                return ["address": .string("203.0.113.\(10 + index * 7):\(51_000 + index * 13)"), "client": .string(clients[index % clients.count]),
                        "progress": .double(progress),
                        "speed_download": .int(status == "downloading" ? Int64(liveRate(task.rate / Int64(max(count, 1)), id: "\(id)p\(index)")) : 0),
                        "speed_upload": .int(Int64(liveRate(task.upRate / Int64(max(count, 1)), id: "\(id)u\(index)")))]
            }
            return success(["items": .array(items), "total": .int(Int64(items.count))])
        default:
            return failure(103)
        }
    }

    /// A small but valid `.torrent` for a task, so the info hash can be computed.
    func torrentSource(id: String) -> Data? {
        guard let task = tasks.first(where: { $0.id == id }), task.type == "bt" else { return nil }
        func string(_ text: String) -> String { "\(text.utf8.count):\(text)" }
        let announce = Self.defaultTrackers[0]
        let body = "d8:announce\(string(announce))13:announce-listll\(string(Self.defaultTrackers[0]))el\(string(Self.defaultTrackers[2]))ee"
            + "4:infod6:lengthi\(task.size)e4:name\(string(task.title))12:piece lengthi4194304e6:pieces20:ABCDEFGHIJKLMNOPQRSTee"
        return Data(body.utf8)
    }

    // MARK: System

    private func systemInfo() -> JSONValue {
        [
            "model": "DS923+", "serial": "FIXTURE00123", "firmware_ver": "DSM 7.2.2-72806 Update 3",
            "up_time": "342:55:12", "sys_temp": .int(mode == .warnings ? 63 : 41), "temperature_warning": .bool(mode == .warnings),
            "ram_size": 8192, "cpu_vendor": "AMD", "cpu_family": "Ryzen", "cpu_series": "R1600", "cpu_cores": "2",
        ]
    }

    private func dsmInfo() -> JSONValue {
        ["model": "DS923+", "ram": 8192, "serial": "FIXTURE00123", "temperature": .int(mode == .warnings ? 63 : 41),
         "temperature_warn": .bool(mode == .warnings), "uptime": 1_234_512, "version": "72806", "version_string": "DSM 7.2.2-72806 Update 3"]
    }

    private func utilization() -> JSONValue {
        utilizationTick += 1
        let t = Double(utilizationTick)
        let user = 11 + 7 * sin(t / 4) + Double(utilizationTick % 5)
        let system = 4 + 2 * cos(t / 6)
        let realUsage = Int64(46 + 5 * sin(t / 11))
        return [
            "cpu": ["user_load": .int(Int64(user)), "system_load": .int(Int64(system)), "other_load": 1, "1min_load": 42],
            "memory": ["total_real": 8_010_000, "avail_real": .int(8_010_000 - 8_010_000 * realUsage / 100), "real_usage": .int(realUsage),
                       "memory_size": 8_388_608],
            "network": [["device": "total", "rx": .int(Int64(18_500_000 + 5_000_000 * sin(t / 3))), "tx": .int(Int64(5_200_000 + 2_100_000 * cos(t / 5)))]],
            "disk": ["total": ["read_byte": .int(Int64(21_000_000 + 9_000_000 * sin(t / 4))), "write_byte": .int(Int64(14_000_000 + 6_000_000 * cos(t / 3))),
                               "utilization": 12]],
        ]
    }

    /// Volume 1, where every shared folder is.
    private var volumeBytes: (total: Int64, used: Int64) {
        let total: Int64 = 21_800_000_000_000
        return (total, mode == .warnings ? total * 91 / 100 : total * 57 / 100)
    }

    private func storage() -> JSONValue {
        let tb: Int64 = 1_000_000_000_000
        let disks: [JSONValue] = (1...4).map { index in
            let warning = mode == .warnings && index == 3
            return [
                "id": .string("sata\(index)"), "name": .string("Drive \(index)"), "longName": .string("Drive \(index)"),
                "model": "WD80EFPX-68C4ZN0", "vendor": "WDC", "size_total": .string(String(8 * tb)),
                "temp": .int(Int64(34 + index + (warning ? 9 : 0))), "status": "normal", "overview_status": .string(warning ? "warning" : "normal"),
                "smart_status": .string(warning ? "warning" : "normal"), "isSsd": false, "used_by": "reuse_1", "num_id": .int(Int64(index)),
            ]
        }
        let (total, used) = volumeBytes
        return [
            "disks": .array(disks),
            "storagePools": [[
                "id": "reuse_1", "num_id": 1, "raidType": "shr_with_1_disk_protect", "device_type": "shr",
                "status": .string(mode == .warnings ? "degraded" : "normal"),
                "size": ["total": .string(String(total + 200_000_000_000)), "used": .string(String(total))],
                "disks": ["sata1", "sata2", "sata3", "sata4"],
            ]],
            "volumes": [[
                "id": "volume_1", "num_id": 1, "vol_path": "/volume1", "status": "normal", "fs_type": "btrfs",
                "size": ["total": .string(String(total)), "used": .string(String(used))], "pool_path": "reuse_1",
            ]],
        ]
    }

    private func power(_ method: String) -> JSONValue {
        powerRequests.append(method)
        sessions.removeAll()
        if method == "reboot" {
            restartingUntil = Date().addingTimeInterval(8)
        } else {
            poweredOff = true
        }
        return success(.null)
    }

    // MARK: Parameter decoding

    /// Decodes a parameter the way DSM does for JSON-format APIs: JSON string
    /// literals are unquoted; anything else is taken literally.
    static func decodeString(_ raw: String) -> String {
        if raw.hasPrefix("\""), let value = try? JSONValue.parse(Data(raw.utf8)), let text = value.string { return text }
        return raw
    }

    /// Decodes a JSON array, a JSON string, or a v1 comma list with `\` escapes.
    static func decodeList(_ raw: String) -> [String] {
        if raw.hasPrefix("["), let value = try? JSONValue.parse(Data(raw.utf8)), let items = value.array {
            return items.compactMap(\.string)
        }
        let text = decodeString(raw)
        var items: [String] = []
        var current = ""
        var escaping = false
        for character in text {
            if escaping { current.append(character); escaping = false; continue }
            if character == "\\" { escaping = true; continue }
            if character == "," { items.append(current); current = ""; continue }
            current.append(character)
        }
        items.append(current)
        return items.filter { !$0.isEmpty }
    }

    /// A small deterministic PNG used as a fixture thumbnail.
    static func thumbnailPNG(seed: String) -> Data {
        let size = 64
        let hash = seed.unicodeScalars.reduce(UInt32(5381)) { ($0 << 5) &+ $0 &+ $1.value }
        let hue = CGFloat(hash % 360) / 360
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSColor(calibratedHue: hue, saturation: 0.35, brightness: 0.75, alpha: 1).setFill()
            rect.fill()
            NSColor(calibratedHue: hue, saturation: 0.5, brightness: 0.5, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 12, y: 8, width: 40, height: 28)).fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return Data() }
        return png
    }
}
#endif
