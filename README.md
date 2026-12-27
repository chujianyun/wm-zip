<div align="center">
  <img src="website/icon.png" alt="轻压 LiteZip" width="96" height="96" />
  <h1>轻压（LiteZip）</h1>
  <p><strong>发给 Windows 不乱码、不带系统垃圾文件；收到乱码 ZIP 拖进去自动修好。</strong></p>
  <p>纯原生 macOS SwiftUI <code>.zip</code> 压缩与解压工具 · macOS 13.0+ · 完全离线 · 无后台常驻</p>
  <p>
    <a href="https://zip.wumingai.xyz/">官方网站与下载</a> ·
    <a href="https://github.com/chujianyun/wm-zip/issues">反馈与建议</a> ·
    <a href="https://zip.wumingai.xyz/#contact">联系我们</a>
  </p>
</div>

---

<div align="center">
  <img src="website/app-preview.png" alt="轻压 LiteZip 主界面截图" width="100%" />
</div>

## 简介

**轻压（LiteZip）** 是一款专注于日常标准 `.zip` 压缩与多格式解压的纯原生 macOS 桌面工具，基于 SwiftUI 与 Apple 原生 `Compression` 框架构建，整体安装包仅约 4 MB。

针对 macOS 自带归档实用工具在跨平台收发 `.zip` 时的常见痛点——发给 Windows 时附带 `.DS_Store` / `__MACOSX` 垃圾文件、收到非 UTF-8 压缩包时中文文件名乱码——轻压提供简洁的双页工作区（「压缩文件」与「解压文件」），所有压缩、解码与解压操作均在本机离线完成，不联网、不上传文件、无广告且无后台常驻进程。

---

## 下载与安装

请前往 [官方网站](https://zip.wumingai.xyz/) 下载 macOS 安装包：

| 版本 | 发布日期 | 支持架构 | 系统要求 | 安装包 | 大小 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `v1.5` | 2026-12-27 | Apple Silicon (`arm64`) & Intel (`x86_64`) Universal | macOS 13.0+ | `LiteZip_1.5_macos-universal.dmg` | 4.01 MB |

当前版本 `LiteZip_1.5_macos-universal.dmg` 的 SHA-256 校验值：

```text
df0b15cd00309a278a2fa8e0e20bf4dde58829fcd3eef91f446e466c32c90414
```

### 首次运行提示说明（Gatekeeper）

当前发布版本为未签名独立构建（未上架 App Store）。将「轻压」拖入「应用程序」目录后，首次打开如遇系统安全提示，可按以下任一方式放行一次：

1. **右键打开**：在「访达」→「应用程序」中右键点击「轻压」→ 选择「打开」→ 在弹窗中点击「打开」。
2. **系统设置放行**：在「系统设置」→「隐私与安全性」中找到轻压的拦截记录，点击「仍要打开」。
3. **提示「已损坏，无法打开」时**：打开「终端」执行以下命令移除隔离属性后即可正常打开：
   ```bash
   xattr -cr "/Applications/LiteZip.app"
   ```

---

## 核心特性

### 1. 跨系统中文编码精准处理（自研 `ZipWriter`）
- **默认通用 UTF-8（推荐）**：纯 ASCII 路径不置标志位（与系统/GitHub 标准 ZIP 结构一致），非 ASCII 路径置通用标志位 bit 11（EFS `0x0800`），在 Windows 10/11、macOS、Linux 与移动端解压均正常显示中文。
- **旧版中文 Windows 兼容模式**：在设置中手动选择「GBK / 旧版中文 Windows」时，写入阶段严格使用 **CP936（`GBK_95`）** 编码字节，并自动附带 **Info-ZIP Unicode Path 扩展字段（`0x7075`）** 携带 UTF-8 原始路径，兼顾老旧系统与 7-Zip / WinRAR / unzip 6+ 等现代工具。
- **单条字符安全回退**：使用传统编码（GBK / Big5 / Shift-JIS / EUC-KR）打包时，若个别文件名包含目标编码无法表示的字符（如 emoji、生僻字），仅该条目自动回退为 UTF-8 并置 bit 11，绝不静默写成 `?` 或损坏字节。
- **标准元数据与压缩策略**：每个条目保留 Unix POSIX 权限与 UT 扩展时间戳（`0x5455`）；支持「极速」（仅打包 STORE）及「标准 / 极致」（基于 Apple `Compression` 框架的 Raw Deflate，压缩无体积收益时自动回退 STORE）。

### 2. 多格式只读解压、乱码对照修复与访达右键批量解压
- **多格式只读解压**：`.zip` 基于 `ZIPFoundation` 解码，`.rar` / `.7z` / `.tar` / `.tar.gz`（`.tgz`）/ `.tar.bz2`（`.tbz2`）/ `.tar.xz`（`.txz`）/ `.gz` / `.bz2` / `.xz` 基于 macOS 系统原生 `libarchive` 流式解压（零外置依赖），并内置 `UTImportedTypeDeclarations` 确保纯净 macOS 下准确识别 `.rar` / `.7z`。
- **多编码启发式识别**：自动识别 **UTF-8 / ASCII、GBK（读取采用超集 GB18030）、Big5（繁体中文）、Shift-JIS（日文）、EUC-KR（韩文）**，支持随时手动切换编码并即时刷新预览，同一压缩包内混有传统编码与 UTF-8 条目也能完整还原。
- **访达右键批量解压与系统快捷键**：在访达中选中单个或多个压缩包即可右键「使用轻压解压」，后台非激活浮窗展示进度、遵循智能防套娃与同名目录自动顺延（防混写），完成后自动选中全部解压目录并自动退出进程；可在「系统设置 → 键盘 → 键盘快捷键 → 服务 → 文件和文件夹」为「使用轻压压缩」「使用轻压解压」绑定全局快捷键。
- **解压安全防护**：支持同目录隐藏暂存原子解压（中途取消/失败零残留），并内置 Zip Slip 路径穿越、Symlink 符号链接逃逸与 Zip Bomb 体积/条目上限校验。

### 3. 双向过滤 8 类系统垃圾文件
压缩与解压两端均可独立开启垃圾过滤（默认开启），自动识别并排除以下 **8 类**跨平台多余系统文件与目录：
- `.DS_Store`
- `__MACOSX`（压缩时亦不生成该隐藏目录）
- `._*`（macOS AppleDouble 资源派生文件）
- `Thumbs.db`
- `.AppleDouble`
- `.Spotlight-V100`
- `.Trashes`
- `.fseventsd`

### 4. 智能保存路径与流畅交互
- **智能输出归属**：待压缩项为单个文件/文件夹或全部来自同一目录时，生成的 `.zip` 直接保存在源文件夹旁（重名自动递增编号）；来自多个不同目录时，统一输出至默认目录（默认 `~/Desktop/压缩包输出`，可在设置中自定义）。
- **完成后自动定位**：默认开启「完成后自动打开文件夹」——压缩完成后在访达中自动选中压缩包，解压完成后自动打开目标目录。
- **可取消与无残留**：压缩/解压任务在后台队列执行并实时更新进度，支持中途取消并自动清理未完成的半成品归档。

---

## 能力边界

轻压刻意保持聚焦与轻量，以下场景**不在当前支持范围内**：

- **压缩格式**：压缩产出专注于标准 **32-bit `.zip`**（非 ZIP64），单文件大小与归档偏移上限为 **4 GB**；
- **解压格式**：支持 `.zip`、`.rar`、`.7z`、`.tar.*`、`.gz`、`.bz2`、`.xz` 只读解压；不支持带密码加密的压缩包、分卷压缩包及极少数特殊 RAR4 PPMd 算法；
- **高级压缩特性**：不支持分卷压缩，不支持带密码加密的压缩包。
- **操作系统**：仅支持 **macOS 13.0 及以上版本**（Apple Silicon 与 Intel 通用），暂不提供 Windows 或 Linux 版本。

---

## 技术栈与项目结构

- **界面与系统集成**：Swift 5、SwiftUI、AppKit
- **压缩与解压引擎**：自研 `ZipWriter`（基于 Apple `Compression` 框架）+ [ZIPFoundation](https://github.com/weichsel/ZIPFoundation)（`0.9.20`，通过 Swift Package Manager 管理）
- **工程配置**：XcodeGen（`project.yml`）+ `LiteZip.xcodeproj`

```text
wm-zip/
├── LiteZip/                              # macOS 原生应用源码
│   ├── LiteZipApp.swift                  # 应用入口、窗口尺寸与快捷键（⌘, 设置）
│   ├── AppState.swift                    # 全局状态、智能保存规则与后台任务编排
│   ├── Engine/
│   │   ├── AtomicStaging.swift           # 同目录隐藏暂存（.wmzip-tmp-*）、原子排他发布与启动孤儿清理
│   │   ├── ArchiveReader.swift           # 统一归档读取协议（ZIPFoundation + 原生 libarchive）与安全校验
│   │   ├── ZipEngine.swift               # 压缩/批量解压引擎、编码自动检测与 8 类垃圾过滤
│   │   ├── ZipWriter.swift               # 自研 32-bit ZIP 写入器（Deflate/Store、EFS、0x7075、0x5455）
│   │   └── StringEncoding+LiteZip.swift  # CP936/GB18030/Big5/Shift-JIS/EUC-KR 编码与字符探测
│   ├── Models/
│   │   ├── Models.swift                  # 应用模式、编码选项、压缩等级与重名策略模型
│   │   └── AppSettings.swift             # UserDefaults 偏好设置持久化
│   ├── Views/                            # SwiftUI 界面（压缩/解压面板、拖拽区、设置面板与主题）
│   ├── Resources/                        # Assets.xcassets（AppIcon 与 AccentColor）
│   └── Support/                          # Info.plist 与 LiteZip.entitlements
├── LiteZip.xcodeproj/                    # Xcode 工程与 SwiftPM 依赖锁定
├── project.yml                           # XcodeGen 工程配置文件
├── website/                              # 静态官网源码与发布清单（releases.json）
├── scripts/
│   └── deploy-site.sh                    # Universal Release 构建、DMG 打包与官网部署脚本
└── index.html                            # 早期静态界面原型
```

---

## 本地开发、构建与官网部署

### 环境要求
- macOS 13.0+ 与 Xcode（含 Command Line Tools）
- （可选）如需修改 `project.yml` 后重新生成工程文件，安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`

### 本地开发与构建

`project.yml` 默认关闭了代码签名要求（`CODE_SIGNING_ALLOWED: "NO"`），无需 Apple 开发者证书即可直接编译运行：

```bash
# （可选）修改 project.yml 后重新生成 LiteZip.xcodeproj
xcodegen generate

# 在 Xcode 中打开并运行 LiteZip scheme
open LiteZip.xcodeproj
```

使用 `xcodebuild` 命令行构建：

```bash
# Debug 构建（当前本机架构）
xcodebuild -project LiteZip.xcodeproj -scheme LiteZip -configuration Debug build

# Release 通用二进制构建（Apple Silicon arm64 + Intel x86_64）
xcodebuild -project LiteZip.xcodeproj \
  -scheme LiteZip \
  -configuration Release \
  -derivedDataPath ./build/DerivedData \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  clean build
```

Release 产物将生成于 `build/DerivedData/Build/Products/Release/LiteZip.app`。

### 打包 DMG 与官网部署

仓库提供 [`scripts/deploy-site.sh`](scripts/deploy-site.sh) 脚本，用于构建 Universal Release、生成 DMG 安装包、计算 SHA-256 并更新 `website/releases.json`，以及通过 `rsync` / SSH 部署静态官网。脚本不硬编码任何服务器地址或凭据，非 `--dry-run` 模式下必须通过 `DEPLOY_HOST` 环境变量传入目标主机：

```bash
# 仅在本地生成 website/releases.json、website/downloads 与 .deploy-stage（不上传）
./scripts/deploy-site.sh --dry-run

# 重新编译 Universal LiteZip.app、打包 DMG 并部署到服务器
DEPLOY_HOST=user@your-server-ip ./scripts/deploy-site.sh --build

# 使用已有 dist/LiteZip_<version>_macos-universal.dmg 生成清单并部署
DEPLOY_HOST=user@your-server-ip ./scripts/deploy-site.sh

# 部署并同步远端 Nginx 虚拟主机配置后重载
DEPLOY_HOST=user@your-server-ip ./scripts/deploy-site.sh --sync-nginx
```

常用可选环境变量（均设有默认值，详见脚本顶部注释）：`DEPLOY_SSH_KEY`（默认 `~/.ssh/id_ed25519`）、`DEPLOY_DIR`（默认 `/var/www/wm-zip`）、`SITE_DOMAIN`（默认 `zip.wumingai.xyz`）、`SITE_PORT`（默认 `8790`）、`SITE_PUBLIC_PORT`（默认 `80`）。

---

## 交流与反馈

使用过程中遇到任何问题、有无法正确识别编码的乱码 `.zip` 样本，或有功能改进建议，欢迎前往 [GitHub Issues](https://github.com/chujianyun/wm-zip/issues) 提交反馈、访问 [官网联系入口](https://zip.wumingai.xyz/#contact)，或扫码交流：

<table>
  <tr>
    <td align="center">
      <img src="website/wechat-qr.jpg" alt="个人微信二维码" width="160" /><br />
      <strong>微信交流</strong><br />
      <sub>反馈使用体验与乱码压缩包样本</sub>
    </td>
    <td align="center">
      <img src="website/official-account-qr.jpg" alt="微信公众号二维码" width="160" /><br />
      <strong>微信公众号</strong><br />
      <sub>获取轻压更新与更多实用效率工具</sub>
    </td>
  </tr>
</table>
