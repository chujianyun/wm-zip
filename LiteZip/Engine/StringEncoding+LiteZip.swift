import Foundation

// MARK: - String.Encoding 扩展：各地区编码

extension String.Encoding {
    /// 把 CFStringEncodings 转成 String.Encoding
    private static func fromCF(_ cf: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cf.rawValue)))
    }

    /// 真正的 GBK / CP936（简体中文 Windows）。写压缩包时使用：
    /// 产出的字节与 Windows 936 代码页严格一致；GBK 无法表示的字符由写入器回退为 UTF-8，
    /// 不会像 GB18030 那样写出 Windows 解不开的四字节序列。
    static let liteZipGBK = fromCF(.GBK_95)
    /// GB18030（GBK 的超集）。仅用于读取/自动识别：
    /// 老版本本应用写出的四字节扩展字符也能正确解码。
    static let liteZipGB18030 = fromCF(.GB_18030_2000)
    /// Big5（繁体中文）
    static let liteZipBig5 = fromCF(.big5)
    /// Shift-JIS（日文）
    static let liteZipShiftJIS = fromCF(.shiftJIS)
    /// EUC-KR（韩文）
    static let liteZipEUCKR = fromCF(.EUC_KR)
}

// MARK: - 路径显示工具

extension String {
    /// 把用户主目录前缀替换为 ~，让界面更简洁
    var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if self == home { return "~" }
        if self.hasPrefix(home + "/") { return "~" + self.dropFirst(home.count) }
        return self
    }
}

extension URL {
    /// 带 ~ 缩写的显示路径
    var displayPath: String { path.displayPath }
}

// MARK: - 字符判定工具（用于编码自动检测打分）

enum UnicodeProbe {
    /// 常见 CJK 与表意文字范围（判为"合理中文/日文/韩文"）
    static func isCJK(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        return (0x4E00...0x9FFF).contains(v)      // CJK 统一表意
            || (0x3400...0x4DBF).contains(v)      // 扩展 A
            || (0x3040...0x30FF).contains(v)      // 日文假名
            || (0xAC00...0xD7A3).contains(v)      // 韩文音节
            || (0xFF00...0xFFEF).contains(v)      // 全角字符
    }
    /// 典型的错误解码产物（CP437/Latin-1 制表符与符号），出现即强烈说明编码不对
    static func isMojibake(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        return (0x00C0...0x00FF).contains(v)      // Latin-1 补充：Î Ä ¼ Ð 等
            || (0x0100...0x017F).contains(v)      // Latin Extended-A
            || (0x2500...0x257F).contains(v)      // 制表符
            || v == 0xFFFD                         // 替换符
    }
    static func isControl(_ s: Unicode.Scalar) -> Bool {
        s.value < 0x20 && s.value != 0x0A && s.value != 0x09
    }
}
