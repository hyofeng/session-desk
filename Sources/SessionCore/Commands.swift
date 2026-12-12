import Foundation

func codexExecutable() -> URL? {
    let paths = ["/opt/homebrew/bin", "/usr/local/bin", FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin").path]
        + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    return paths.filter { $0.hasPrefix("/") }.map { URL(filePath: $0).appending(path: "codex") }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }
}

struct CommandResult {
    let status: Int32
    let output: String
}

func runCommand(_ executable: URL, _ args: [String], locations: Locations) throws -> CommandResult {
    let process = Process()
    process.executableURL = executable
    process.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["HOME"] = locations.home.path
    env["CODEX_HOME"] = locations.codex.path
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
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
}
