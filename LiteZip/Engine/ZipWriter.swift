import Foundation
import Compression

// MARK: - CRC32（ZIP 校验用，标准多项式 0xEDB88320）

struct CRC32Calculator {
    private static let table: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            t[i] = c
        }
        return t
    }()
    private var value: UInt32 = 0xFFFFFFFF

    mutating func update(_ data: Data) {
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            guard let base = buf.baseAddress else { return }
            update(base.assumingMemoryBound(to: UInt8.self), count: buf.count)
        }
    }

    mutating func update(_ ptr: UnsafePointer<UInt8>, count: Int) {
        for i in 0..<count {
            value = CRC32Calculator.table[Int((value ^ UInt32(ptr[i])) & 0xFF)] ^ (value >> 8)
        }
    }

    var checksum: UInt32 { value ^ 0xFFFFFFFF }
    static func of(_ data: Data) -> UInt32 { var c = CRC32Calculator(); c.update(data); return c.checksum }
}

// MARK: - Data 小端写入辅助

extension Data {
    mutating func appendU16(_ v: UInt16) { var x = v.littleEndian; append(Data(bytes: &x, count: 2)) }
    mutating func appendU32(_ v: UInt32) { var x = v.littleEndian; append(Data(bytes: &x, count: 4)) }
}

// MARK: - Raw Deflate（Apple Compression 框架，输出即 RFC1951 裸流）

enum Deflate {
    /// 返回 raw deflate 数据；若压缩后反而更大则返回 nil（调用方改用 STORE）。
    static func compress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let srcSize = data.count
        let capacity = srcSize + srcSize / 10 + 64
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { dst.deallocate() }
        let written = data.withUnsafeBytes { (sb: UnsafeRawBufferPointer) -> Int in
            guard let s = sb.baseAddress else { return 0 }
            return compression_encode_buffer(dst, capacity, s.assumingMemoryBound(to: UInt8.self),
                                             srcSize, nil, COMPRESSION_ZLIB)
        }
        guard written > 0, written < srcSize else { return nil }
        return Data(bytes: dst, count: written)
    }
}

// MARK: - DOS 日期时间

private func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone.current
    let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let year = max(1980, c.year ?? 1980)
    let time = UInt16(((c.hour ?? 0) << 11) | ((c.minute ?? 0) << 5) | ((c.second ?? 0) / 2))
    let day = UInt16(((min(year, 2107) - 1980) << 9) | ((c.month ?? 1) << 5) | (c.day ?? 1))
    return (time, day)
}

// MARK: - ZIP 写入器（流式 64KB 分块写入，O(1) 内存占用）

/// 自研 ZIP 写入器：核心价值是**精确控制文件名字节与 UTF-8 标志位**，
/// 从而能生成各系统都能正确解出中文名的压缩包：
/// - 纯 ASCII 名：与 GitHub / 系统自带压缩同款写法，不置任何标志位；
/// - 非 ASCII UTF-8 名：置 bit 11（EFS）标志位，macOS / Linux / iOS / Win10+ 均按 UTF-8 解码；
/// - 传统编码名（如 GBK）：不置标志位，并附带 Info-ZIP Unicode Path 扩展字段（0x7075），
///   让 7-Zip / WinRAR 等也能还原原始文件名；
/// - 传统编码无法表示的字符（emoji、生僻字）：该条目自动回退 UTF-8，绝不写成 "?"。
/// 每个条目都附加 UT 时间戳扩展字段（0x5455），与参考压缩包保持一致。
final class ZipWriter {
    enum ZipError: LocalizedError {
        case tooLarge(String)
        case tooManyEntries
        case unreadableFile(String, String)
        case streamFailure(String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .tooLarge(let n):             return "文件或归档过大，超出 32-bit ZIP 4GB 限制：\(n)"
            case .tooManyEntries:              return "文件数量超过 32-bit ZIP 上限（65535 项）"
            case .unreadableFile(let n, let d): return "无法读取文件「\(n)」：\(d)"
            case .streamFailure(let n):        return "流式压缩失败：\(n)"
            case .cancelled:                   return "已取消"
            }
        }
    }

    private struct CDRecord {
        let nameBytes: [UInt8]
        let extraBytes: Data
        let flag: UInt16
        let method: UInt16
        let crc: UInt32
        let compSize: UInt32
        let uncompSize: UInt32
        let time: UInt16
        let date: UInt16
        let offset: UInt32
        let extAttr: UInt32
    }

    private static let chunkSize = 64 * 1024

    struct FinishSummary {
        let bytesWritten: UInt64
        let entryCount: Int
    }

    private let handle: FileHandle
    private let encoding: String.Encoding
    private let forceStore: Bool
    private var records: [CDRecord] = []
    private var offset: UInt64 = 0
    private var isClosed = false

    /// - Parameters:
    ///   - encoding: 文件名编码。为 .utf8 时置 bit 11 标志位；否则写对应字节且不置标志位。
    ///   - level: 压缩等级。.fast 时仅打包不压缩（STORE），.standard 使用流式 Deflate。
    init(url: URL, encoding: String.Encoding, level: CompressionLevel = .standard) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: nil)
        self.handle = try FileHandle(forWritingTo: url)
        self.encoding = encoding
        self.forceStore = (level == .fast)
    }

    deinit {
        abortAndClose()
    }

    /// 取消或异常退出时显式关闭文件描述符，避免删除临时目录时句柄占用。
    func abortAndClose() {
        guard !isClosed else { return }
        isClosed = true
        try? handle.close()
    }

    /// 内存数据写入（适用于小数据与单元测试）
    func addFile(path: String, data: Data, modDate: Date, permissions: UInt16) throws {
        try addEntry(path: path, isDirectory: false, data: data, modDate: modDate, permissions: permissions)
    }

    /// 流式读取磁盘文件并分块计算 CRC32 + Deflate（64KB 缓冲，大文件不暴涨内存；无收益自动回退 STORE）
    func addFile(path: String,
                 fileURL: URL,
                 modDate: Date,
                 permissions: UInt16,
                 onReadBytes: ((Int64) -> Void)? = nil,
                 isCancelled: (() -> Bool)? = nil) throws {
        guard records.count < Int(UInt16.max) else { throw ZipError.tooManyEntries }
        guard offset <= UInt32.max else { throw ZipError.tooLarge(path) }

        let readHandle: FileHandle
        do {
            readHandle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw ZipError.unreadableFile(path, error.localizedDescription)
        }
        defer { try? readHandle.close() }

        let fileSize = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { UInt64($0) } ?? 0
        guard fileSize <= UInt32.max else { throw ZipError.tooLarge(path) }

        let encoded = encodeName(path)
        let nameBytes = encoded.bytes
        let extraBytes = Self.extraFields(modDate: modDate, unicodeExtra: encoded.unicodeExtra)
        let flag: UInt16 = encoded.isUTF8 ? 0x0800 : 0x0000
        let (time, date) = dosDateTime(modDate)
        let extAttr: UInt32 = (UInt32(permissions) << 16)

        let entryOffset = offset
        // 先写入占位 Local File Header，流式写完 payload 后回填 method/crc/compSize/uncompSize
        let placeholderLFH = makeLFH(flag: flag, method: 0, time: time, date: date,
                                     crc: 0, compSize: 0, uncompSize: 0,
                                     nameBytes: nameBytes, extraBytes: extraBytes)
        try write(placeholderLFH)
        let payloadStart = offset

        var method: UInt16 = 0
        var crcCalc = CRC32Calculator()
        var totalUncomp: UInt64 = 0
        var totalComp: UInt64 = 0

        if fileSize == 0 {
            method = 0
        } else if forceStore {
            method = 0
            try streamStore(from: readHandle, path: path,
                            crcCalc: &crcCalc, totalRead: &totalUncomp,
                            onReadBytes: onReadBytes, isCancelled: isCancelled)
            totalComp = totalUncomp
        } else {
            // 尝试流式 Deflate；若压缩输出 >= 原文件体积，立即截断并回退 STORE
            let deflated = try streamDeflate(from: readHandle, path: path,
                                             expectedSize: fileSize,
                                             crcCalc: &crcCalc,
                                             totalUncomp: &totalUncomp,
                                             totalComp: &totalComp,
                                             onReadBytes: onReadBytes,
                                             isCancelled: isCancelled)
            if deflated {
                method = 8
            } else {
                // 截断已写出的膨胀流并回退 STORE
                try handle.truncate(atOffset: payloadStart)
                try handle.seek(toOffset: payloadStart)
                offset = payloadStart
                try readHandle.seek(toOffset: 0)
                crcCalc = CRC32Calculator()
                totalUncomp = 0
                method = 0
                // 回退重读时不重复上报已计入的进度字节
                try streamStore(from: readHandle, path: path,
                                crcCalc: &crcCalc, totalRead: &totalUncomp,
                                onReadBytes: nil, isCancelled: isCancelled)
                totalComp = totalUncomp
                if fileSize > 0 {
                    // 补齐之前中途中断未上报的剩余字节
                    onReadBytes?(0)
                }
            }
        }

        guard totalUncomp <= UInt32.max, totalComp <= UInt32.max, offset <= UInt32.max else {
            throw ZipError.tooLarge(path)
        }

        let crc = crcCalc.checksum
        let compSize32 = UInt32(totalComp)
        let uncompSize32 = UInt32(totalUncomp)

        // 回填 Local File Header 中的 method(offset+8) 与 crc/compSize/uncompSize(offset+14)
        var patch = Data(capacity: 18)
        patch.appendU16(method)
        patch.appendU16(time)
        patch.appendU16(date)
        patch.appendU32(crc)
        patch.appendU32(compSize32)
        patch.appendU32(uncompSize32)
        try handle.seek(toOffset: entryOffset + 8)
        try handle.write(contentsOf: patch)
        try handle.seek(toOffset: offset)

        records.append(CDRecord(nameBytes: nameBytes, extraBytes: extraBytes, flag: flag, method: method,
                                crc: crc, compSize: compSize32, uncompSize: uncompSize32,
                                time: time, date: date, offset: UInt32(entryOffset), extAttr: extAttr))
    }

    func addDirectory(path: String, modDate: Date, permissions: UInt16) throws {
        let p = path.hasSuffix("/") ? path : path + "/"
        try addEntry(path: p, isDirectory: true, data: Data(), modDate: modDate, permissions: permissions)
    }

    private struct EncodedName {
        let bytes: [UInt8]
        /// 是否需要在通用标志位里置 bit 11（EFS）。纯 ASCII 名不置，和 GitHub 压缩包一致。
        let isUTF8: Bool
        /// 传统编码条目附带的 0x7075 Unicode Path 扩展字段（UTF-8 条目为空）。
        let unicodeExtra: Data
    }

    private func makeLFH(flag: UInt16, method: UInt16, time: UInt16, date: UInt16,
                         crc: UInt32, compSize: UInt32, uncompSize: UInt32,
                         nameBytes: [UInt8], extraBytes: Data) -> Data {
        var lfh = Data(capacity: 30 + nameBytes.count + extraBytes.count)
        lfh.appendU32(0x04034b50)
        lfh.appendU16(20)                       // version needed (2.0)
        lfh.appendU16(flag)
        lfh.appendU16(method)
        lfh.appendU16(time)
        lfh.appendU16(date)
        lfh.appendU32(crc)
        lfh.appendU32(compSize)
        lfh.appendU32(uncompSize)
        lfh.appendU16(UInt16(nameBytes.count))
        lfh.appendU16(UInt16(extraBytes.count))
        lfh.append(Data(nameBytes))
        lfh.append(extraBytes)
        return lfh
    }

    private func streamStore(from readHandle: FileHandle,
                             path: String,
                             crcCalc: inout CRC32Calculator,
                             totalRead: inout UInt64,
                             onReadBytes: ((Int64) -> Void)?,
                             isCancelled: (() -> Bool)?) throws {
        while true {
            if isCancelled?() == true { throw ZipError.cancelled }
            let chunk: Data?
            do {
                chunk = try readHandle.read(upToCount: Self.chunkSize)
            } catch {
                throw ZipError.unreadableFile(path, error.localizedDescription)
            }
            guard let data = chunk, !data.isEmpty else { break }
            crcCalc.update(data)
            try write(data)
            totalRead += UInt64(data.count)
            onReadBytes?(Int64(data.count))
        }
    }

    /// 返回 true 表示成功以 Deflate 写入且体积严格小于原文件；返回 false 表示无压缩收益应回退 STORE。
    private func streamDeflate(from readHandle: FileHandle,
                               path: String,
                               expectedSize: UInt64,
                               crcCalc: inout CRC32Calculator,
                               totalUncomp: inout UInt64,
                               totalComp: inout UInt64,
                               onReadBytes: ((Int64) -> Void)?,
                               isCancelled: (() -> Bool)?) throws -> Bool {
        let dummyPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyPtr.deallocate() }
        var stream = compression_stream(dst_ptr: dummyPtr, dst_size: 0,
                                        src_ptr: dummyPtr, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError.streamFailure(path)
        }
        defer { compression_stream_destroy(&stream) }

        let dstCap = Self.chunkSize
        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCap)
        defer { dstBuf.deallocate() }

        var finished = false
        while !finished {
            if isCancelled?() == true { throw ZipError.cancelled }
            let chunk: Data?
            do {
                chunk = try readHandle.read(upToCount: Self.chunkSize)
            } catch {
                throw ZipError.unreadableFile(path, error.localizedDescription)
            }
            let data = chunk ?? Data()
            let isEOF = data.isEmpty
            if !isEOF {
                crcCalc.update(data)
                totalUncomp += UInt64(data.count)
                onReadBytes?(Int64(data.count))
            }

            let flags = isEOF ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let ok: Bool = try data.withUnsafeBytes { (rawBuf: UnsafeRawBufferPointer) in
                stream.src_ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) ?? UnsafePointer(dummyPtr)
                stream.src_size = rawBuf.count

                while true {
                    stream.dst_ptr = dstBuf
                    stream.dst_size = dstCap
                    let status = compression_stream_process(&stream, flags)
                    let produced = dstCap - stream.dst_size
                    if produced > 0 {
                        totalComp += UInt64(produced)
                        if totalComp >= expectedSize {
                            // 压缩无体积收益，立即中止并回退 STORE
                            return false
                        }
                        try write(Data(bytes: dstBuf, count: produced))
                    }
                    switch status {
                    case COMPRESSION_STATUS_OK:
                        if stream.src_size == 0 && !isEOF {
                            return true
                        }
                        if stream.src_size == 0 && isEOF && produced == 0 {
                            finished = true
                            return true
                        }
                    case COMPRESSION_STATUS_END:
                        finished = true
                        return true
                    default:
                        throw ZipError.streamFailure(path)
                    }
                }
            }
            if !ok {
                return false
            }
        }
        return totalComp > 0 && totalComp < totalUncomp
    }

    private func addEntry(path: String, isDirectory: Bool, data: Data, modDate: Date, permissions: UInt16) throws {
        guard records.count < Int(UInt16.max) else { throw ZipError.tooManyEntries }
        let encoded = encodeName(path)
        let nameBytes = encoded.bytes
        let extraBytes = Self.extraFields(modDate: modDate, unicodeExtra: encoded.unicodeExtra)
        guard UInt64(data.count) <= UInt32.max, offset <= UInt32.max else { throw ZipError.tooLarge(path) }

        let flag: UInt16 = encoded.isUTF8 ? 0x0800 : 0x0000
        let (time, date) = dosDateTime(modDate)
        // 外部属性：高 16 位存 Unix 权限；目录额外置 0x10
        let extAttr: UInt32 = (UInt32(permissions) << 16) | (isDirectory ? 0x10 : 0)

        var method: UInt16 = 0        // 0 = STORE
        var crc: UInt32 = 0
        var payload = Data()
        let uncompSize = UInt32(data.count)

        if !isDirectory && !data.isEmpty {
            crc = CRC32Calculator.of(data)
            if !forceStore, let def = Deflate.compress(data) {
                method = 8            // 8 = DEFLATE
                payload = def
            } else {
                method = 0            // 0 = STORE（极速模式或压缩无收益）
                payload = data
            }
        }
        let compSize = UInt32(payload.count)
        let entryOffset = UInt32(offset)

        let lfh = makeLFH(flag: flag, method: method, time: time, date: date,
                          crc: crc, compSize: compSize, uncompSize: uncompSize,
                          nameBytes: nameBytes, extraBytes: extraBytes)
        try write(lfh)
        if !payload.isEmpty { try write(payload) }

        records.append(CDRecord(nameBytes: nameBytes, extraBytes: extraBytes, flag: flag, method: method, crc: crc,
                                compSize: compSize, uncompSize: uncompSize, time: time, date: date,
                                offset: entryOffset, extAttr: extAttr))
    }

    @discardableResult
    func finish() throws -> FinishSummary {
        guard offset <= UInt32.max else { throw ZipError.tooLarge("Central Directory") }
        let cdStart = UInt32(offset)
        var cd = Data()
        for e in records {
            var h = Data(capacity: 46 + e.nameBytes.count + e.extraBytes.count)
            h.appendU32(0x02014b50)
            h.appendU16(0x031E)                 // version made by: Unix, 3.0
            h.appendU16(20)                     // version needed
            h.appendU16(e.flag)
            h.appendU16(e.method)
            h.appendU16(e.time)
            h.appendU16(e.date)
            h.appendU32(e.crc)
            h.appendU32(e.compSize)
            h.appendU32(e.uncompSize)
            h.appendU16(UInt16(e.nameBytes.count))
            h.appendU16(UInt16(e.extraBytes.count))
            h.appendU16(0)                      // comment length
            h.appendU16(0)                      // disk number start
            h.appendU16(0)                      // internal attrs
            h.appendU32(e.extAttr)
            h.appendU32(e.offset)
            h.append(Data(e.nameBytes))
            h.append(e.extraBytes)
            cd.append(h)
        }
        try write(cd)
        let cdSize = UInt32(offset) - cdStart

        var eocd = Data(capacity: 22)
        eocd.appendU32(0x06054b50)
        eocd.appendU16(0)                       // this disk
        eocd.appendU16(0)                       // disk with CD
        eocd.appendU16(UInt16(records.count))
        eocd.appendU16(UInt16(records.count))
        eocd.appendU32(cdSize)
        eocd.appendU32(cdStart)
        eocd.appendU16(0)                       // comment length
        try write(eocd)
        try handle.synchronize()
        isClosed = true
        try handle.close()
        return FinishSummary(bytesWritten: offset, entryCount: records.count)
    }

    private func write(_ d: Data) throws {
        try handle.write(contentsOf: d)
        offset += UInt64(d.count)
    }

    /// 编码文件名：优先用配置的编码，无法表示时逐条回退 UTF-8（而非写成 "?"）。
    /// 纯 ASCII 名不置 UTF-8 标志位——参考压缩包（GitHub 生成）正是这种写法，
    /// 老解压工具不会因多余的标志位做特殊处理。
    private func encodeName(_ path: String) -> EncodedName {
        if encoding == .utf8 {
            let bytes = Array(path.utf8)
            let isASCII = bytes.allSatisfy { $0 < 0x80 }
            return EncodedName(bytes: bytes, isUTF8: !isASCII, unicodeExtra: Data())
        }
        if let d = path.data(using: encoding) {
            let bytes = [UInt8](d)
            return EncodedName(bytes: bytes,
                               isUTF8: false,
                               unicodeExtra: Self.unicodePathExtra(nameBytes: bytes, path: path))
        }
        return EncodedName(bytes: Array(path.utf8), isUTF8: true, unicodeExtra: Data())
    }

    /// 组装扩展字段：UT 时间戳（0x5455）与可选的 Unicode Path（0x7075）。
    private static func extraFields(modDate: Date, unicodeExtra: Data) -> Data {
        var extra = Data(capacity: 9 + unicodeExtra.count)
        extra.appendU16(0x5455)
        extra.appendU16(5)
        extra.append(1)                                     // flags：含修改时间
        let epoch = max(0, min(Double(UInt32.max), modDate.timeIntervalSince1970))
        extra.appendU32(UInt32(epoch))
        extra.append(unicodeExtra)
        return extra
    }

    /// Info-ZIP Unicode Path 扩展字段（0x7075）：携带 UTF-8 原始文件名。
    /// 传统编码的压缩包在支持该字段的工具（7-Zip / WinRAR / unzip 6+）里也能正确显示中文。
    private static func unicodePathExtra(nameBytes: [UInt8], path: String) -> Data {
        let utf8 = Array(path.utf8)
        guard utf8 != nameBytes else { return Data() }
        var extra = Data(capacity: 9 + utf8.count)
        extra.appendU16(0x7075)
        extra.appendU16(UInt16(5 + utf8.count))
        extra.append(1)                                     // version
        extra.appendU32(CRC32Calculator.of(Data(nameBytes)))
        extra.append(contentsOf: utf8)
        return extra
    }
}
