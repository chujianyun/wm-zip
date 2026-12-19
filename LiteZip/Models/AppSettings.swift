import Foundation

/// 应用设置（持久化到 UserDefaults）。对应界面里的「设置」面板。
struct AppSettings: Codable {
    // 压缩
    /// 标准（Deflate）压缩，生成与 GitHub / 系统自带压缩同款的标准 ZIP。
    var level: CompressionLevel = .standard
    /// 默认（自动）压缩即 UTF-8 文件名，Windows / Mac 均能正确显示中文。
    var defaultEncoding: EncodingOption = .auto
    // 保存位置
    var defaultSaveDir: String = "~/Desktop/压缩包输出"
    var autoOpenFolder: Bool = true      // 完成后自动打开文件夹（压缩选中压缩包 / 解压打开目录）
    // 智能清理
    var excludeJunk: Bool = true
    // 解压
    var conflictPolicy: ConflictPolicy = .rename
    var ignoreJunkOnExtract: Bool = true
    /// 解压智能防套娃：包内仅单个顶层文件夹时直出，不额外套一层同名目录。
    var smartNoNesting: Bool = true

    enum CodingKeys: String, CodingKey {
        case level, defaultEncoding, defaultSaveDir, autoOpenFolder, excludeJunk
        case conflictPolicy, ignoreJunkOnExtract, smartNoNesting
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = (try? c.decodeIfPresent(CompressionLevel.self, forKey: .level)) ?? .standard
        defaultEncoding = (try? c.decodeIfPresent(EncodingOption.self, forKey: .defaultEncoding)) ?? .auto
        defaultSaveDir = (try? c.decodeIfPresent(String.self, forKey: .defaultSaveDir)) ?? "~/Desktop/压缩包输出"
        autoOpenFolder = (try? c.decodeIfPresent(Bool.self, forKey: .autoOpenFolder)) ?? true
        excludeJunk = (try? c.decodeIfPresent(Bool.self, forKey: .excludeJunk)) ?? true
        conflictPolicy = (try? c.decodeIfPresent(ConflictPolicy.self, forKey: .conflictPolicy)) ?? .rename
        ignoreJunkOnExtract = (try? c.decodeIfPresent(Bool.self, forKey: .ignoreJunkOnExtract)) ?? true
        smartNoNesting = (try? c.decodeIfPresent(Bool.self, forKey: .smartNoNesting)) ?? true
    }

    private static let key = "litezip.settings.v1"
    /// 旧版本可能把默认编码保存成 GBK。升级后仅做一次性迁移，
    /// 之后用户主动再选 GBK 会被保留，不再反复改回去。
    private static let encodingMigrationKey = "litezip.migration.utf8Default.v1"

    static func load() -> AppSettings {
        var s: AppSettings
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode(AppSettings.self, from: data) {
            s = saved
        } else {
            s = AppSettings()
        }
        if !UserDefaults.standard.bool(forKey: encodingMigrationKey) {
            if s.defaultEncoding == .windows {
                s.defaultEncoding = .auto
                s.save()
            }
            UserDefaults.standard.set(true, forKey: encodingMigrationKey)
        }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    /// 展开 ~ 后的默认保存目录
    var resolvedSaveDir: URL {
        URL(fileURLWithPath: (defaultSaveDir as NSString).expandingTildeInPath, isDirectory: true)
    }
}
