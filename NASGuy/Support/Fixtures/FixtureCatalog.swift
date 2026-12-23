#if DEBUG
import Foundation

/// Seed data for fixture mode. The API catalog entries mirror a real DSM 7.2
/// `SYNO.API.Info` response (paths, version ranges, request formats); no
/// production credentials, hostnames, or serials are included.
enum FixtureCatalog {
    static let entries: [(String, String, Int, Int, Bool)] = [
        // name, path, min, max, JSON request format
        ("SYNO.API.Info", "entry.cgi", 1, 1, true),
        ("SYNO.API.Auth", "entry.cgi", 1, 7, false),
        ("SYNO.FileStation.Info", "entry.cgi", 1, 2, true),
        ("SYNO.FileStation.List", "entry.cgi", 1, 2, true),
        ("SYNO.FileStation.Search", "entry.cgi", 1, 2, true),
        ("SYNO.FileStation.CreateFolder", "entry.cgi", 1, 2, true),
        ("SYNO.FileStation.Rename", "entry.cgi", 1, 2, true),
        ("SYNO.FileStation.CopyMove", "entry.cgi", 1, 3, true),
        ("SYNO.FileStation.Delete", "entry.cgi", 1, 2, true),
        ("SYNO.FileStation.Upload", "entry.cgi", 2, 3, true),
        ("SYNO.FileStation.Download", "entry.cgi", 1, 2, true),
        ("SYNO.FileStation.Sharing", "entry.cgi", 1, 3, true),
        ("SYNO.FileStation.Thumb", "entry.cgi", 1, 3, true),
        ("SYNO.FileStation.Compress", "entry.cgi", 1, 3, true),
        ("SYNO.FileStation.Extract", "entry.cgi", 1, 2, true),
        ("SYNO.FileStation.DirSize", "entry.cgi", 1, 2, true),
        ("SYNO.DownloadStation.Info", "DownloadStation/info.cgi", 1, 2, false),
        ("SYNO.DownloadStation.Schedule", "DownloadStation/schedule.cgi", 1, 1, false),
        ("SYNO.DownloadStation.Task", "DownloadStation/task.cgi", 1, 3, false),
        ("SYNO.DownloadStation2.Task", "entry.cgi", 1, 2, true),
        ("SYNO.DownloadStation2.Task.BT", "entry.cgi", 1, 2, true),
        ("SYNO.DownloadStation2.Task.BT.File", "entry.cgi", 1, 2, true),
        ("SYNO.DownloadStation2.Task.BT.Tracker", "entry.cgi", 2, 2, true),
        ("SYNO.DownloadStation2.Task.BT.Peer", "entry.cgi", 2, 2, true),
        ("SYNO.DownloadStation2.Task.Source", "entry.cgi", 1, 2, true),
        ("SYNO.Core.System", "entry.cgi", 1, 3, true),
        ("SYNO.Core.System.Utilization", "entry.cgi", 1, 1, true),
        ("SYNO.DSM.Info", "entry.cgi", 2, 2, true),
        ("SYNO.Storage.CGI.Storage", "entry.cgi", 1, 1, true),
    ]

    static func catalog(includeDownloadStation: Bool) -> JSONValue {
        var result: [String: JSONValue] = [:]
        for (name, path, min, max, json) in entries {
            if !includeDownloadStation, name.hasPrefix("SYNO.DownloadStation") { continue }
            var entry: [String: JSONValue] = ["path": .string(path), "minVersion": .int(Int64(min)), "maxVersion": .int(Int64(max))]
            if json { entry["requestFormat"] = "JSON" }
            result[name] = .object(entry)
        }
        return .object(result)
    }

    static let baseDate = Date(timeIntervalSince1970: 1_788_000_000) // Sep 2026

    struct Seed {
        var path: String
        var isDirectory: Bool
        var size: Int64 = 0
        var ageDays: Double = 0
        var owner = "admin"
    }

    static func files() -> [Seed] {
        var seeds: [Seed] = [
            Seed(path: "/Documents", isDirectory: true, ageDays: 400),
            Seed(path: "/Documents/Contracts", isDirectory: true, ageDays: 40),
            Seed(path: "/Documents/Contracts/Lease 2026.pdf", isDirectory: false, size: 1_482_311, ageDays: 38),
            Seed(path: "/Documents/Contracts/Vendor NDA – signed.pdf", isDirectory: false, size: 402_118, ageDays: 12),
            Seed(path: "/Documents/Q3 “draft” plan.docx", isDirectory: false, size: 88_412, ageDays: 3),
            Seed(path: "/Documents/Résumé 2026.pdf", isDirectory: false, size: 211_004, ageDays: 20),
            Seed(path: "/Documents/Budget 2026.xlsx", isDirectory: false, size: 64_220, ageDays: 1.5),
            Seed(path: "/Documents/Meeting notes.md", isDirectory: false, size: 7_821, ageDays: 0.2),
            Seed(path: "/Documents/Café ☕️ notes.txt", isDirectory: false, size: 2_310, ageDays: 6),
            Seed(path: "/Documents/Report \"final\" v2.txt", isDirectory: false, size: 12_004, ageDays: 9),
            Seed(path: "/Projects", isDirectory: true, ageDays: 300),
            Seed(path: "/Projects/NAS Guy", isDirectory: true, ageDays: 30),
            Seed(path: "/Projects/NAS Guy/Design", isDirectory: true, ageDays: 14),
            Seed(path: "/Projects/NAS Guy/Design/icon-sketch.png", isDirectory: false, size: 1_204_551, ageDays: 14),
            Seed(path: "/Projects/NAS Guy/Design/sidebar-study.png", isDirectory: false, size: 884_120, ageDays: 13),
            Seed(path: "/Projects/NAS Guy/README.md", isDirectory: false, size: 4_410, ageDays: 2),
            Seed(path: "/Projects/NAS Guy/release-notes.txt", isDirectory: false, size: 1_902, ageDays: 1),
            Seed(path: "/Projects/Website Redesign", isDirectory: true, ageDays: 90),
            Seed(path: "/Projects/Website Redesign/hero.jpg", isDirectory: false, size: 2_404_882, ageDays: 88),
            Seed(path: "/Projects/Website Redesign/palette.png", isDirectory: false, size: 120_441, ageDays: 87),
            Seed(path: "/Projects/日本語フォルダ", isDirectory: true, ageDays: 60),
            Seed(path: "/Projects/日本語フォルダ/資料.pdf", isDirectory: false, size: 330_120, ageDays: 59),
            Seed(path: "/Projects/🚀 Launch Plan.key", isDirectory: false, size: 18_220_441, ageDays: 5),
            Seed(path: "/Projects/Empty Folder", isDirectory: true, ageDays: 2),
            Seed(path: "/Projects/Generated Reports", isDirectory: true, ageDays: 10),
            Seed(path: "/Backups", isDirectory: true, ageDays: 500),
            Seed(path: "/Backups/Laptop Archive", isDirectory: true, ageDays: 70),
            Seed(path: "/Backups/database-2026-09-01.sql.gz", isDirectory: false, size: 2_318_004_120, ageDays: 23),
            Seed(path: "/Backups/locked-snapshot.bin", isDirectory: false, size: 40_000_000, ageDays: 23, owner: "root"),
            Seed(path: "/Downloads", isDirectory: true, ageDays: 200),
            Seed(path: "/Downloads/ISOs", isDirectory: true, ageDays: 20),
            Seed(path: "/Downloads/ISOs/debian-12.7.0-amd64-netinst.iso", isDirectory: false, size: 661_651_456, ageDays: 18),
            Seed(path: "/Downloads/firmware-notes.pdf", isDirectory: false, size: 918_220, ageDays: 4),
            Seed(path: "/home", isDirectory: true, ageDays: 600),
            Seed(path: "/home/Trip Photos", isDirectory: true, ageDays: 45),
            Seed(path: "/home/Trip Photos/harbor.jpg", isDirectory: false, size: 3_120_441, ageDays: 45),
            Seed(path: "/home/Trip Photos/ridge.jpg", isDirectory: false, size: 2_870_112, ageDays: 45),
            Seed(path: "/home/Trip Photos/market.jpg", isDirectory: false, size: 3_401_778, ageDays: 44),
            Seed(path: "/home/todo.txt", isDirectory: false, size: 812, ageDays: 0.05),
        ]
        // A large folder to exercise server-side pagination.
        for index in 1...1_250 {
            seeds.append(Seed(path: String(format: "/Projects/Generated Reports/Report %04d.csv", index), isDirectory: false,
                              size: Int64(2_000 + (index * 37) % 9_000), ageDays: Double(index % 30)))
        }
        return seeds
    }
}
#endif
