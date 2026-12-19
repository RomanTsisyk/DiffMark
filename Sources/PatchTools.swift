import Foundation

// MARK: - Patch text

enum PatchText {
    struct Stats { var files = 0, add = 0, del = 0 }

    /// Counts by the hunk headers, so a removed "-- comment" line is not read as a file header.
    static func stats(_ text: String) -> Stats {
        var s = Stats()
        var old = 0, new = 0
        var afterGitLine = false
        text.enumerateLines { line, _ in
            if old > 0 || new > 0 {
                switch line.utf8.first {
                case UInt8(ascii: "+"): new -= 1; s.add += 1
                case UInt8(ascii: "-"): old -= 1; s.del += 1
                case UInt8(ascii: "\\"): break
                default: old -= 1; new -= 1
                }
            } else if line.hasPrefix("@@ -"), let c = hunkCounts(line) {
                (old, new) = c
            } else if line.hasPrefix("diff --git ") {
                s.files += 1
                afterGitLine = true
            } else if line.hasPrefix("+++ ") {
                if !afterGitLine { s.files += 1 }
                afterGitLine = false
            }
        }
        return s
    }

    private static func hunkCounts(_ line: String) -> (Int, Int)? {
        let p = line.split(separator: " ", maxSplits: 3)
        guard p.count >= 3 else { return nil }
        func count(_ s: Substring) -> Int? {
            let n = s.dropFirst().split(separator: ",")
            return n.count > 1 ? Int(n[1]) : (n.isEmpty ? nil : 1)
        }
        guard let a = count(p[1]), let b = count(p[2]) else { return nil }
        return (a, b)
    }

    /// 1 for "a/path b/path" patches, 0 for `git diff --no-prefix`.
    static func stripLevel(_ text: String) -> Int {
        text.range(of: #"(?m)^(diff --git "?([a-z])/.* "?(?!\2)[a-z]/|--- "?a/|\+\+\+ "?b/)"#, options: .regularExpression) != nil ? 1 : 0
    }

    /// Paths that the patch reads, without the prefix. Unsafe paths are left out.
    static func sourcePaths(_ text: String, strip: Int) -> Set<String> {
        var out = Set<String>()
        text.enumerateLines { line, _ in
            var path: String
            if line.hasPrefix("--- ") || line.hasPrefix("+++ ") {
                path = String(line.dropFirst(4).split(separator: "\t").first ?? "")
                if strip == 1, let i = path.firstIndex(of: "/") { path = String(path[path.index(after: i)...]) }
            } else if line.hasPrefix("rename from ") || line.hasPrefix("copy from ") {
                path = String(line[line.range(of: " from ")!.upperBound...])
            } else { return }
            if path.isEmpty || path.hasPrefix("/") || path.hasPrefix("\"") || path.split(separator: "/").contains("..") { return }
            out.insert(path)
        }
        return out
    }
}

// MARK: - Patch series

struct PatchSeries {
    struct Item { let url: URL; let title: String; let stats: PatchText.Stats }

    let folder: URL
    private(set) var items: [Item] = []

    init(folder: URL) {
        self.folder = folder
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        items = all.filter { DocKind.diffExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                guard let (text, _) = try? readText(url) else { return nil }
                let title = MailSubject.from(text: text, kind: .diff, fallback: url.deletingPathExtension().lastPathComponent)
                return Item(url: url, title: title, stats: PatchText.stats(text))
            }
    }

    func payload(selected: URL?) -> [String: Any] {
        ["selected": items.firstIndex { $0.url == selected } ?? 0,
         "items": items.map { ["title": $0.title, "file": $0.url.lastPathComponent,
                               "files": $0.stats.files, "add": $0.stats.add, "del": $0.stats.del] as [String: Any] }]
    }
}

// MARK: - Apply check

/// Runs `git apply --check`. It never writes to the repository: the per-hunk report comes from a temporary copy.
enum ApplyCheck {
    struct Patch { let name: String; let text: String }

    static let git = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"

    private static func run(_ args: [String], in dir: URL) -> (ok: Bool, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = args
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["LC_ALL"] = "C"
        env["GIT_CEILING_DIRECTORIES"] = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (false, "error: \(error.localizedDescription)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self))
    }

    /// Index of the first patch that fails, and the result for the page.
    static func check(_ patches: [Patch], folder: URL) -> (failed: Int?, result: [String: Any]) {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("DiffMark-" + UUID().uuidString)
        let copy = work.appendingPathComponent("copy")
        defer { try? fm.removeItem(at: work) }
        do { try fm.createDirectory(at: copy, withIntermediateDirectories: true) } catch {
            return (nil, ["status": "error", "title": "Cannot create a temporary folder", "detail": error.localizedDescription])
        }

        var root = folder
        let top = run(["rev-parse", "--show-toplevel"], in: folder)
        var place = folder.path
        if top.ok {
            root = URL(fileURLWithPath: top.out.trimmingCharacters(in: .newlines))
            let branch = run(["rev-parse", "--abbrev-ref", "HEAD"], in: root)
            let sha = run(["rev-parse", "--short", "HEAD"], in: root)
            place = root.path
            if branch.ok && sha.ok {
                place += "  (\(branch.out.trimmingCharacters(in: .newlines)), \(sha.out.trimmingCharacters(in: .newlines)), with uncommitted changes as they are on disk)"
            }
        }

        let level = patches.contains { PatchText.stripLevel($0.text) == 1 } ? 1 : 0
        func file(_ range: Range<Int>) -> String {
            let url = work.appendingPathComponent("\(range.lowerBound)-\(range.upperBound).patch")
            let text = patches[range].map { $0.text.hasSuffix("\n") ? $0.text : $0.text + "\n" }.joined()
            try? Data(text.utf8).write(to: url)
            return url.path
        }
        func check(_ count: Int, reverse: Bool = false) -> (ok: Bool, out: String) {
            run(["apply", "--check", "--whitespace=nowarn", "-p\(level)"] + (reverse ? ["-R"] : []) + [file(0..<count)], in: root)
        }

        let many = patches.count > 1
        let all = check(patches.count)
        if all.ok {
            return (nil, ["status": "ok", "title": many ? "All \(patches.count) patches apply, in this order" : "This patch applies", "detail": place])
        }
        if check(patches.count, reverse: true).ok {
            return (nil, ["status": "applied", "title": many ? "These patches are already applied" : "This patch is already applied", "detail": place])
        }

        // The first prefix of the series that fails.
        var low = 1, high = patches.count
        while low < high {
            let mid = (low + high) / 2
            if check(mid).ok { low = mid + 1 } else { high = mid }
        }
        let bad = low - 1
        let output = low == patches.count ? all.out : check(low).out

        var order: [String] = [], messages: [String: String] = [:], other: [String] = []
        func note(_ path: String, _ message: String) {
            if messages[path] == nil { order.append(path) }
            messages[path] = message
        }
        for line in output.components(separatedBy: "\n") where line.hasPrefix("error: ") {
            let s = String(line.dropFirst(7))
            if s.hasPrefix("patch failed: ") { continue }
            if let r = s.range(of: ": patch does not apply", options: [.backwards, .anchored]) { note(String(s[..<r.lowerBound]), "The content does not match.") }
            else if let r = s.range(of: ": No such file or directory", options: [.backwards, .anchored]) { note(String(s[..<r.lowerBound]), "The file does not exist in this folder.") }
            else if let r = s.range(of: ": already exists in working directory", options: [.backwards, .anchored]) { note(String(s[..<r.lowerBound]), "The patch creates this file, but it already exists.") }
            else { other.append(s) }
        }

        let rejects = rejectedHunks(patches, bad: bad, level: level, root: root, copy: copy, before: bad > 0 ? file(0..<bad) : nil, patch: file(bad..<bad + 1))
        let files: [[String: Any]] = order.map { path in
            var message = messages[path]!
            let r = rejects[path]
            if let r, !r.rejected.isEmpty { message = "\(r.rejected.count) of \(r.total) hunks do not match." }
            return ["path": path, "message": message, "rejected": r?.rejected ?? []]
        }

        var detail = place
        if many && bad > 0 { detail = "The first \(bad == 1 ? "patch applies" : "\(bad) patches apply"), then this one fails.\n" + detail }
        if !other.isEmpty { detail = other.joined(separator: "\n") + "\n" + detail }
        let title = many ? "\(patches[bad].name) does not apply" : "This patch does not apply"
        return (bad, ["status": "fail", "title": title, "detail": detail, "files": files])
    }

    private static func rejectedHunks(_ patches: [Patch], bad: Int, level: Int, root: URL, copy: URL,
                                      before: String?, patch: String) -> [String: (rejected: [Int], total: Int)] {
        let fm = FileManager.default
        for p in patches[0...bad] {
            for path in PatchText.sourcePaths(p.text, strip: level) {
                let from = root.appendingPathComponent(path), to = copy.appendingPathComponent(path)
                guard (try? from.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                      !fm.fileExists(atPath: to.path) else { continue }
                try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.copyItem(at: from, to: to)
            }
        }
        if let before, !run(["apply", "--whitespace=nowarn", "-p\(level)", before], in: copy).ok { return [:] }
        let out = run(["apply", "--reject", "--verbose", "--whitespace=nowarn", "-p\(level)", patch], in: copy).out
        var result: [String: (rejected: [Int], total: Int)] = [:]
        var path: String?
        for line in out.components(separatedBy: "\n") {
            if line.hasPrefix("Applying patch "), let r = line.range(of: #" with \d+ rejects?\.\.\.$"#, options: .regularExpression) {
                path = String(line[line.index(line.startIndex, offsetBy: 15)..<r.lowerBound])
                result[path!] = ([], 0)
            } else if let p = path, line.hasPrefix("Rejected hunk #"), let n = Int(line.dropFirst(15).prefix { $0.isNumber }) {
                result[p]!.rejected.append(n)
                result[p]!.total += 1
            } else if let p = path, line.hasPrefix("Hunk #"), line.hasSuffix(" applied cleanly.") {
                result[p]!.total += 1
            }
        }
        return result
    }
}
