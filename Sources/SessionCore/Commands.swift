import CSessionStream
import Foundation

func installedTool(_ name: String) -> URL? {
    #if os(Windows)
    let environment = ProcessInfo.processInfo.environment
    let systemPath = environment.first { $0.key.lowercased() == "path" }?.value ?? ""
    var directories = systemPath.split(separator: ";").map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
    if name == "codex" {
        let home = environment["USERPROFILE"] ?? FileManager.default.homeDirectoryForCurrentUser.diskPath
        directories.append(home + "\\.codex\\bin")
        if let roaming = environment["APPDATA"] {
            let module = roaming + "\\npm\\node_modules\\@openai\\codex"
            let native = "\\vendor\\x86_64-pc-windows-msvc\\codex"
            directories += [module + native, module + "\\node_modules\\@openai\\codex-win32-x64" + native]
        }
    }
    for directory in directories where directory.firstMatch(of: /^[A-Za-z]:[\\\/]/) != nil {
        let file = URL(filePath: directory).appending(component: name + ".exe")
        if (try? FileStamp.file(file)) != nil { return file }
    }
    return nil
    #else
    let paths = ["/opt/homebrew/bin", "/usr/local/bin", FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin").path]
        + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    return paths.filter { $0.hasPrefix("/") }.map { URL(filePath: $0).appending(path: name) }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    #endif
}

func codexExecutable() -> URL? { installedTool("codex") }

struct CommandResult {
    let status: Int32
    let output: String
}

func runCommand(_ executable: URL, _ args: [String], locations: Locations) throws -> CommandResult {
    let process = Process()
    process.executableURL = executable
    process.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["HOME"] = locations.home.diskPath
    env["CODEX_HOME"] = locations.codex.diskPath
    #if os(Windows)
    env["USERPROFILE"] = locations.home.diskPath
    #else
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
    #endif
    process.environment = env
    process.currentDirectoryURL = locations.home
    process.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()
    return CommandResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
}

func writeLocks(on urls: Set<URL>, locations: Locations) throws -> [String] {
    #if os(Windows)
    var blocked = [String]()
    for file in urls {
        let status = sd_windows_busy(file.diskPath)
        if status != 0 {
            blocked.append("文件正在使用或无法确认占用（Windows \(status)），请先关闭相关客户端。\n\(file.diskPath)")
        }
    }
    return blocked.sorted()
    #else
    let files = urls.map(\.path).sorted()
    var blocked = Set<String>()
    // 分批避免大量关联文件超过系统的命令行长度上限。
    for start in stride(from: 0, to: files.count, by: 100) {
        let end = min(start + 100, files.count)
        let result = try runCommand(URL(filePath: "/usr/sbin/lsof"),
                                    ["-nP", "-Fpcfa"] + files[start..<end], locations: locations)
        guard (0...1).contains(result.status), !result.output.contains("lsof:") else {
            throw LibraryError("无法核实文件写入占用，请关闭相关客户端并重试。\n" + String(result.output.prefix(240)))
        }
        var name = ""
        var pid = ""
        for line in result.output.split(separator: "\n") {
            if line.first == "p" { pid = String(line.dropFirst()) }
            if line.first == "c" { name = String(line.dropFirst()) }
            if line == "au" || line == "aw" {
                blocked.insert("\(name)（PID \(pid)）正在写入会话文件。请先正常退出对应客户端。")
            }
        }
    }
    return blocked.sorted()
    #endif
}
