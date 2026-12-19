import Foundation

// MARK: - 应用模式

enum AppMode: String, CaseIterable, Identifiable, Codable {
    case compress, extract
    var id: String { rawValue }
    var title: String {
        switch self {
        case .compress: return "压缩文件"
        case .extract:  return "解压文件"
        }
    }
}

// MARK: - 文件名编码选项

/// 文件名编码。
/// - 压缩：默认（自动）写 UTF-8（非 ASCII 名置 UTF-8 标志位），macOS / Linux / iOS / Win10+ 解压都不乱码；
///   GBK 仅作为「旧版 Windows」兼容选项保留。
/// - 解压：自动识别传统编码，修复来自 Windows / 各地区的乱码文件名。
enum EncodingOption: String, CaseIterable, Identifiable, Codable {
    case auto        // 智能：压缩用通用 UTF-8（非 ASCII 名带 EFS 标志位），解压自动识别
    case windows     // GBK / CP936（仅面向旧版简体中文 Windows）
    case utf8        // UTF-8（跨系统通用）
    case big5        // 繁体中文
    case shiftJIS    // 日文
    case eucKR       // 韩文

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto:     return "自动 · 推荐"
        case .windows:  return "GBK / 旧版中文 Windows"
        case .utf8:     return "UTF-8（通用）"
        case .big5:     return "Big5 / 繁体中文"
        case .shiftJIS: return "Shift-JIS / 日文"
        case .eucKR:    return "EUC-KR / 韩文"
        }
    }

    /// 概要用短名
    var shortName: String {
        switch self {
        case .auto:     return "自动"
        case .windows:  return "GBK"
        case .utf8:     return "UTF-8"
        case .big5:     return "Big5"
        case .shiftJIS: return "Shift-JIS"
        case .eucKR:    return "EUC-KR"
        }
    }

    /// 读取压缩包时用的编码；`.auto` 返回 nil，由引擎自动检测。
    /// GBK 用 GB18030 实现（超集，兼容老版本本应用写出的四字节字符）。
    var stringEncoding: String.Encoding? {
        switch self {
        case .auto:     return nil
        case .windows:  return .liteZipGB18030
        case .utf8:     return .utf8
        case .big5:     return .liteZipBig5
        case .shiftJIS: return .liteZipShiftJIS
        case .eucKR:    return .liteZipEUCKR
        }
    }

    /// 压缩时写入文件名的编码。
    /// `.auto` 固定 UTF-8 + UTF-8 标志位（跨系统最稳）；`.windows` 用严格 GBK（CP936），
    /// 无法表示的字符由写入器逐条回退 UTF-8，不会再写出任何系统都解不开的字节。
    var writeEncoding: String.Encoding {
        switch self {
        case .auto:    return .utf8
        case .windows: return .liteZipGBK
        default:       return stringEncoding ?? .utf8
        }
    }
}

// MARK: - 压缩等级（真实两档策略，兼容旧版 "best" 配置自动迁移为 standard）

enum CompressionLevel: String, CaseIterable, Identifiable, Codable {
    case standard
    case fast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "标准压缩（推荐）"
        case .fast:     return "仅打包不压缩（极速）"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "standard"
        switch raw {
        case "fast": self = .fast
        default:     self = .standard // 包含旧版 "best" 自动迁移
        }
    }
}

// MARK: - 重名处理

enum ConflictPolicy: String, CaseIterable, Identifiable, Codable {
    case rename, overwrite, skip
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rename:    return "自动重命名（推荐）"
        case .overwrite: return "覆盖已有文件"
        case .skip:      return "跳过不解压"
        }
    }
}

// MARK: - 待压缩条目

struct CompressItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let isDirectory: Bool
    var byteSize: Int64?       // 文件夹异步统计完成前为 nil
    let isJunk: Bool           // .DS_Store / ._ 等，将被自动排除

    var name: String { url.lastPathComponent }
    /// 所在文件夹（用于智能保存路径判断），显示时把家目录替换为 ~
    var folder: String { url.deletingLastPathComponent().path.displayPath }
}

// MARK: - 智能保存方案（压缩）

struct OutputPlan: Equatable {
    let saveDirectory: URL     // 压缩包最终所在目录
    let sameFolder: Bool       // true=源文件夹；false=默认目录（跨文件夹）
    let folderCount: Int       // 涉及的不同源文件夹数量
    let isCustomOverride: Bool // true=用户本次手动指定了目录

    var displayPath: String { saveDirectory.path.displayPath }
}

// MARK: - 智能解压目标方案（防套娃）

struct ExtractPlan: Equatable {
    let extractRoot: URL           // ZipEngine.extract 的实际写入根目录
    let revealURL: URL             // 解压完成后打开/定位的文件夹路径
    let willCreateSubfolder: Bool  // true=新建同名目录；false=单顶层目录直出
    let singleRootName: String?    // 单顶层目录名（直出模式非空）
    let isCustomOverride: Bool     // true=用户本次手动指定了目标目录

    var displayPath: String { revealURL.path.displayPath }
}

// MARK: - 解压预览条目

struct ExtractEntry: Identifiable {
    let id = UUID()
    let garbledPath: String    // 系统默认解码（可能乱码），用于对照展示
    let fixedPath: String      // 按识别编码正确解码后的路径
    let isDirectory: Bool
    let byteSize: UInt64
    let isJunk: Bool
    var needsFix: Bool { garbledPath != fixedPath }
}

// MARK: - 解压条目统计

struct ExtractStats: Equatable {
    let fileCount: Int
    let directoryCount: Int
    let skippedJunkCount: Int
    let totalBytes: UInt64

    var countSummary: String {
        if directoryCount > 0 {
            return "\(fileCount) 个文件、\(directoryCount) 个文件夹"
        }
        return "\(fileCount) 个文件"
    }
}

// MARK: - 解压检测结果

struct DetectionResult {
    let option: EncodingOption
    let label: String          // 例如 "GBK（简体中文）"
    let confidence: String     // "自动识别" / "手动指定"
}
