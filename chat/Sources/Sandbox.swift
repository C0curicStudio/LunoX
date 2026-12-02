import Foundation
import Compression

/// 手机内的 Linux 沙盒（iSH ARM64 + Alpine）。需要单独安装 rootfs，不随 App 打包。
@MainActor @Observable
final class SandboxManager {
    static let shared = SandboxManager()

    enum Status: Equatable {
        case notInstalled
        case installing(String)
        case installed
        case booting
        case ready
        case failed(String)
    }

    var status: Status = .notInstalled

    private var base: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sandbox", isDirectory: true)
    }
    var rootDir: URL { base.appendingPathComponent("alpine-rootfs", isDirectory: true) }

    var installed: Bool {
        FileManager.default.fileExists(atPath: rootDir.appendingPathComponent("meta.db").path)
            && FileManager.default.fileExists(atPath: rootDir.appendingPathComponent("data").path)
    }

    /// App 里自带的系统包（打包进 IPA，首次使用时自动解压安装）。
    static var bundledZip: URL? { Bundle.main.url(forResource: "alpine-rootfs", withExtension: "zip") }
    var available: Bool { installed || Self.bundledZip != nil }

    init() { status = installed ? .installed : .notInstalled }

    func installBundled() async {
        guard !installed, let z = Self.bundledZip else { return }
        await install(from: z)
    }

    // MARK: 安装 / 卸载

    func install(from zip: URL) async {
        let scoped = zip.startAccessingSecurityScopedResource()
        defer { if scoped { zip.stopAccessingSecurityScopedResource() } }
        status = .installing("正在解压…")
        let dest = rootDir
        let tmp = base.appendingPathComponent("incoming-\(UUID().uuidString)", isDirectory: true)
        let result: String? = await Task.detached {
            do {
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                try LunoZIP.extract(zip, to: tmp, stripPrefix: "alpine-rootfs/")
                guard FileManager.default.fileExists(atPath: tmp.appendingPathComponent("meta.db").path) else {
                    throw LLMError(message: "压缩包里没有找到 meta.db，不是有效的沙盒 rootfs")
                }
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                var d = dest; var rv = URLResourceValues(); rv.isExcludedFromBackup = true
                try? d.setResourceValues(rv)
                return nil
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                return error.localizedDescription
            }
        }.value
        if let result { status = .failed("安装失败：\(result)") } else { status = .installed }
    }

    func install(fromURL string: String) async {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.hasPrefix("http") == true else {
            status = .failed("下载地址无效"); return
        }
        status = .installing("正在下载…")
        do {
            let (tmp, resp) = try await URLSession.shared.download(from: url)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { status = .failed("下载失败：HTTP \(h.statusCode)"); return }
            let local = FileManager.default.temporaryDirectory.appendingPathComponent("rootfs-\(UUID().uuidString).zip")
            try FileManager.default.moveItem(at: tmp, to: local)
            await install(from: local)
            try? FileManager.default.removeItem(at: local)
        } catch {
            status = .failed("下载失败：\(error.localizedDescription)")
        }
    }

    func uninstall() {
        try? FileManager.default.removeItem(at: base)
        status = .notInstalled
        // 内核已启动时需要重启 App 才能完全释放
    }

    // MARK: 启动 / 执行

    func ensureReady() async throws {
        if status == .ready { return }
        if !installed { await installBundled() }
        guard installed else { throw LLMError(message: "Linux 沙盒安装失败（设置 › Linux 沙盒）") }
        status = .booting
        let path = rootDir.path
        #if SANDBOX
        let err: Int32 = await Task.detached { ISHKernel.shared.boot(withRootPath: path) }.value
        #else
        let err: Int32 = -1
        #endif
        guard err >= 0 else {
            status = .failed("沙盒内核启动失败（错误码 \(err)）")
            throw LLMError(message: "沙盒内核启动失败（错误码 \(err)）")
        }
        _ = await Self.execute("mkdir -p /etc && printf 'nameserver 1.1.1.1\\nnameserver 8.8.8.8\\n' > /etc/resolv.conf", timeout: 15)
        status = .ready
    }

    nonisolated static func execute(_ command: String, timeout: TimeInterval) async -> (output: String, code: Int32) {
        #if !SANDBOX
        return ("此版本不含沙盒引擎，请安装“沙盒版”IPA", -1)
        #else
        return await Task.detached(priority: .userInitiated) {
            let r = ISHShellExecutor.executeCommandSync(command, timeout: timeout, lineCallback: nil)
            var out = r.output
            if !r.errorOutput.isEmpty { out += (out.isEmpty ? "" : "\n") + r.errorOutput }
            if out.count > 6000 { out = "…（前面的输出已省略）\n" + String(out.suffix(6000)) }
            return (out, r.exitCode)
        }.value
        #endif
    }

    /// 给模型用的工具入口。
    func runTool(_ command: String, timeout: TimeInterval) async -> (text: String, isError: Bool) {
        do { try await ensureReady() } catch { return (error.localizedDescription, true) }
        let r = await Self.execute(command, timeout: min(max(timeout, 5), 180))
        let text = r.output.isEmpty ? "(无输出)" : r.output
        return ("\(text)\n[退出码 \(r.code)]", r.code != 0)
    }
}

// MARK: ZIP（取自 OpenMinis，GPL-3.0）

enum LunoZIP {
    struct Entry {
        let path: String
        let isDirectory: Bool
        let compressedSize: Int
        let uncompressedSize: Int
        let method: UInt16
        let localHeaderOffset: UInt64
    }

    static func extract(_ url: URL, to dest: URL, stripPrefix: String) throws {
        let fm = FileManager.default
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let entries = try readEntries(handle)
        for e in entries {
            var rel = e.path
            if rel.hasPrefix(stripPrefix) { rel = String(rel.dropFirst(stripPrefix.count)) }
            guard !rel.isEmpty, !rel.split(separator: "/").contains("..") else { continue }
            let target = dest.appendingPathComponent(rel)
            if e.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try data(for: e, handle: handle) { try data.write(to: target) }
        }
    }

    private static func u16(_ d: Data, _ o: Int) -> UInt16 { UInt16(d[d.startIndex + o]) | (UInt16(d[d.startIndex + o + 1]) << 8) }
    private static func u32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[d.startIndex + o]) | (UInt32(d[d.startIndex + o + 1]) << 8) | (UInt32(d[d.startIndex + o + 2]) << 16) | (UInt32(d[d.startIndex + o + 3]) << 24)
    }

    private static func readEntries(_ h: FileHandle) throws -> [Entry] {
        h.seekToEndOfFile()
        let size = h.offsetInFile
        let span: UInt64 = min(size, 65557)
        h.seek(toFileOffset: size - span)
        let tail = h.readDataToEndOfFile()
        var eocd = -1
        if tail.count >= 22 {
            for i in stride(from: tail.count - 22, through: 0, by: -1)
            where tail[tail.startIndex + i] == 0x50 && tail[tail.startIndex + i + 1] == 0x4B
                && tail[tail.startIndex + i + 2] == 0x05 && tail[tail.startIndex + i + 3] == 0x06 { eocd = i; break }
        }
        guard eocd >= 0 else { throw LLMError(message: "不是有效的 zip 文件") }
        let rec = tail.subdata(in: (tail.startIndex + eocd)..<(tail.startIndex + eocd + 22))
        let count = Int(u16(rec, 10))
        let cdOffset = UInt64(u32(rec, 16))
        h.seek(toFileOffset: cdOffset)
        var out: [Entry] = []
        for _ in 0..<count {
            let hd = h.readData(ofLength: 46)
            guard hd.count == 46, u32(hd, 0) == 0x02014B50 else { break }
            let nameLen = Int(u16(hd, 28)), extraLen = Int(u16(hd, 30)), commentLen = Int(u16(hd, 32))
            let name = String(data: h.readData(ofLength: nameLen), encoding: .utf8) ?? ""
            h.seek(toFileOffset: h.offsetInFile + UInt64(extraLen + commentLen))
            out.append(Entry(path: name, isDirectory: name.hasSuffix("/"),
                             compressedSize: Int(u32(hd, 20)), uncompressedSize: Int(u32(hd, 24)),
                             method: u16(hd, 10), localHeaderOffset: UInt64(u32(hd, 42))))
        }
        return out
    }

    private static func data(for e: Entry, handle h: FileHandle) throws -> Data? {
        h.seek(toFileOffset: e.localHeaderOffset)
        let lh = h.readData(ofLength: 30)
        guard lh.count == 30 else { return nil }
        h.seek(toFileOffset: h.offsetInFile + UInt64(Int(u16(lh, 26)) + Int(u16(lh, 28))))
        let raw = h.readData(ofLength: e.compressedSize)
        if e.method == 0 { return raw }
        guard e.method == 8 else { throw LLMError(message: "不支持的压缩方式 \(e.method)") }
        guard e.uncompressedSize > 0 else { return Data() }
        var out = Data(count: e.uncompressedSize)
        let n = out.withUnsafeMutableBytes { dst -> Int in
            raw.withUnsafeBytes { src -> Int in
                compression_decode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self), e.uncompressedSize,
                                          src.baseAddress!.assumingMemoryBound(to: UInt8.self), raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 else { throw LLMError(message: "解压失败：\(e.path)") }
        out.count = n
        return out
    }
}
