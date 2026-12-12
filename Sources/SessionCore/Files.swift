import CSessionStream
#if canImport(Darwin)
import Darwin
#endif
import Foundation

typealias Object = [String: Any]

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var isSessionID: Bool { count == 36 && UUID(uuidString: self)?.uuidString.lowercased() == self }

    func abbreviated(_ limit: Int = 160) -> String {
        let line = prefix(limit * 4).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= limit ? line : String(line.prefix(limit - 1)) + "…"
    }
}

func parseDate(_ value: Any?) -> Date? {
    if let date = value as? Date { return date }
    if let number = value as? NSNumber {
        let epoch = number.doubleValue
        return Date(timeIntervalSince1970: epoch > 10_000_000_000 ? epoch / 1_000 : epoch)
    }
    guard let text = value as? String else { return nil }
    if let epoch = Double(text), epoch.isFinite { return parseDate(NSNumber(value: epoch)) }
    return (try? Date(text, strategy: .iso8601)) ??
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
}

func jsonObject(_ data: Data) throws -> Object {
    guard let value = try JSONSerialization.jsonObject(with: data) as? Object else {
        throw LibraryError("需要 JSON 对象")
    }
    return value
}

extension URL {
    package var diskPath: String {
        #if os(Windows)
        var result = path.replacingOccurrences(of: "/", with: "\\")
        if result.first == "\\", result.dropFirst().dropFirst().first == ":" { result.removeFirst() }
        return result
        #else
        path
        #endif
    }

    func isInside(_ root: URL) -> Bool {
        #if os(Windows)
        let base = root.diskPath
        guard base.count > 3, !base.hasSuffix("\\"), !base.hasPrefix("\\\\") else { return false }
        return diskPath.hasPrefix(base + "\\")
        #else
        return root.path != "/" && path.hasPrefix(root.path + "/")
        #endif
    }
}

struct FileStamp: Equatable, Sendable {
    enum Kind: Sendable { case regular, directory, link, other }
    let device: UInt64
    let inode: UInt64
    let size: Int64
    let modified: Int64
    let changed: Int64
    let kind: Kind

    var date: Date { Date(timeIntervalSince1970: Double(modified) / 1e9) }
    var regular: Bool { kind == .regular }
    var directory: Bool { kind == .directory }

    static func read(_ url: URL) throws -> FileStamp? {
        #if os(Windows)
        var info = SDWindowsStamp()
        let result = sd_windows_stamp(url.diskPath, &info)
        if result == 1 { return nil }
        guard result == 0 else { throw LibraryError("无法检查 \(url.diskPath)（Windows \(-result)）") }
        let kind: Kind = switch info.kind {
        case 1: .regular
        case 2: .directory
        case 3: .link
        default: .other
        }
        return FileStamp(device: info.volume, inode: info.index, size: info.size, modified: info.modified,
                         changed: info.changed, kind: kind)
        #else
        var s = stat()
        guard lstat(url.path, &s) == 0 else {
            if errno == ENOENT { return nil }
            throw LibraryError("无法检查 \(url.path)（\(String(cString: strerror(errno)))）")
        }
        let kind: Kind = switch s.st_mode & S_IFMT {
        case S_IFREG: .regular
        case S_IFDIR: .directory
        case S_IFLNK: .link
        default: .other
        }
        return FileStamp(
            device: UInt64(UInt32(bitPattern: s.st_dev)), inode: s.st_ino, size: s.st_size,
            modified: Int64(s.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(s.st_mtimespec.tv_nsec),
            changed: Int64(s.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(s.st_ctimespec.tv_nsec),
            kind: kind
        )
        #endif
    }

    static func file(_ url: URL) throws -> FileStamp {
        guard let stamp = try read(url), stamp.regular else {
            throw LibraryError("文件不存在或不是常规文件，请刷新\n\(url.path)")
        }
        return stamp
    }
}

// 使用相对文件名保留根目录的写法。URL 枚举会把 /var 改成 /private/var。
func children(of directory: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(atPath: directory.diskPath).map { directory.appending(component: $0) }
}

func files(in root: URL, depth: Int = .max, matching: (URL) -> Bool) throws -> [URL] {
    var found = [URL]()
    func walk(_ dir: URL, _ remaining: Int) throws {
        guard remaining > 0, let info = try FileStamp.read(dir) else { return }
        guard info.directory else { throw LibraryError("无法读取目录或目录是符号链接\n\(dir.path)") }
        for url in try children(of: dir) {
            try Task.checkCancellation()
            guard let stamp = try FileStamp.read(url) else { continue }
            if stamp.directory {
                try walk(url, remaining - 1)
            } else if matching(url) {
                guard stamp.regular else { throw LibraryError("跳过非普通文件\n\(url.path)") }
                found.append(url)
            }
        }
    }
    try walk(root, depth)
    return found.sorted { $0.path < $1.path }
}

// 所有可变路径均由已扫描的目录和完整 UUID 产生。写入前逐层排除符号链接。
func checkPath(_ url: URL, under root: URL) throws {
    guard url.isInside(root),
          !url.pathComponents.contains("..") else {
        throw LibraryError("操作范围超出了会话目录")
    }
    var cursor = url
    // 根目录本身可能位于链接后的路径中，例如 ~/.pi 是链接而 sessions 是实体目录。
    // 只信任初始化时规范化过的显式根目录，检查其余每一级路径。
    while cursor.path != "/" {
        #if os(Windows)
        if cursor.diskPath.count <= 3 && cursor.diskPath.contains(":") { break }
        #endif
        if let stamp = try FileStamp.read(cursor), stamp.kind == .link {
            throw LibraryError("操作路径含有符号链接\n\(cursor.path)")
        }
        let previous = cursor.path
        cursor.deleteLastPathComponent()
        guard cursor.path != previous else { throw LibraryError("无法确认会话路径") }
    }
}

// 跨平台行读取器复用缓冲区，只为需要解析的记录复制字节。
func readLines(
    _ file: URL, endByte: Int? = nil, endOrdinal: Int? = nil,
    containing markers: [String] = [], messagesOnly: Bool = false, compressedLimit: Int = .max,
    _ body: (Data, Int) throws -> Bool
) throws {
    guard let stream = sd_open(file.diskPath, ["zst", "zstd"].contains(file.pathExtension) ? 1 : 0, compressedLimit) else {
        throw LibraryError("无法打开 \(file.path)")
    }
    defer { sd_close(stream) }
    let filter = messagesOnly ? sd_filter_create() : nil
    if messagesOnly && filter == nil { throw LibraryError("无法分配消息解析器") }
    defer { if let filter { sd_filter_destroy(filter) } }
    var length = 0
    var count = 0
    var offset = 0
    while let pointer = sd_next_line(stream, &length) {
        try Task.checkCancellation()
        if let endOrdinal, count >= endOrdinal { break }
        if let endByte, offset >= endByte { break }
        count += 1
        offset += length
        if let endByte, offset > endByte { throw LibraryError("历史记录的字节边界无效") }
        if let filter, sd_filter_keep(filter, pointer, length) == 0 { continue }
        if !markers.isEmpty,
            !markers.contains(where: { marker in
                marker.withCString { sd_contains(pointer, length, $0, marker.utf8.count) != 0 }
            }) { continue }
        #if canImport(ObjectiveC)
        if try !autoreleasepool(invoking: { try body(Data(bytes: pointer, count: length), count) }) { return }
        #else
        if try !body(Data(bytes: pointer, count: length), count) { return }
        #endif
    }
    guard sd_read_failed(stream) == 0 else { throw LibraryError("读取或解压失败\n\(file.path)") }
    if let endByte, endByte != offset { throw LibraryError("缺少部分历史记录") }
    if let endOrdinal, endOrdinal != count { throw LibraryError("历史条数与索引不一致") }
}

func readClaudeRecords(_ url: URL, messagesOnly: Bool = false, _ visit: (Object) throws -> Bool) throws {
    var pending = Data()
    try readLines(url, messagesOnly: messagesOnly) { line, number in
        if line.count <= 2 && line.allSatisfy({ $0 == 10 || $0 == 13 }) { return true }
        // 旧版记录可能在字符串内换行。与原脚本相同，按 U+2028 恢复。
        if !pending.isEmpty, line.starts(with: [123, 34]), let row = try? jsonObject(line) {
            pending.removeAll()
            return try visit(row)
        }
        var bytes = line
        if !pending.isEmpty {
            pending.append(contentsOf: [0xe2, 0x80, 0xa8])
            pending.append(line)
            bytes = pending
        }
        if let row = try? jsonObject(bytes) {
            pending.removeAll()
            return try visit(row)
        }
        while bytes.last == 10 || bytes.last == 13 { bytes.removeLast() }
        guard bytes.first == 123, bytes.last != 125 else {
            throw LibraryError("Claude 第 \(number) 行记录不完整或已损坏\n\(url.lastPathComponent)")
        }
        pending = bytes
        return true
    }
    if !pending.isEmpty { throw LibraryError("Claude 文件末尾不完整，请稍后刷新") }
}
