# wm-zip (轻压 LiteZip) — Agent Instructions

## Overview
Native macOS SwiftUI compression and multi-format extraction utility (`LiteZip`, macOS 13.0+, Swift 5, non-sandboxed). Uses a custom streaming 32-bit `ZipWriter` (Apple `Compression` Raw Deflate / STORE with precise UTF-8/GBK filename encoding) for `.zip` compression, `ZIPFoundation` for `.zip` reading/extraction, and macOS built-in `/usr/lib/libarchive.2.dylib` (`ArchiveReader.swift`) for read-only extraction of `.rar`, `.7z`, `.tar.*`, `.gz`, `.bz2`, and `.xz` archives.

## Build & Run

```bash
# Regenerate LiteZip.xcodeproj after editing project.yml or adding/removing files
xcodegen generate

# Debug build (current host architecture)
xcodebuild -project LiteZip.xcodeproj -scheme LiteZip -configuration Debug build

# Release Universal binary (arm64 + x86_64)
xcodebuild -project LiteZip.xcodeproj \
  -scheme LiteZip \
  -configuration Release \
  -derivedDataPath ./build/DerivedData \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  clean build
```

Note: Local builds default to full bundle ad-hoc signing (`CODE_SIGNING_ALLOWED: "YES"`, `CODE_SIGN_IDENTITY: "-"`), requiring no Apple Developer certificate while preserving valid `_CodeSignature/CodeResources` and Designated Requirement for macOS TCC. Release Universal packages must pass `scripts/sign-and-verify.sh --require-universal` (optionally with `SIGN_IDENTITY` / `NOTARY_PROFILE` for Developer ID notarization).

## Testing

Unit tests use `XCTest` in the `LiteZipTests` target (`bundle.unit-test`, hosted by `LiteZip.app`).

```bash
# Run all unit tests
xcodebuild -project LiteZip.xcodeproj -scheme LiteZip -configuration Debug test

# Run a single test class
xcodebuild -project LiteZip.xcodeproj -scheme LiteZip -configuration Debug \
  -only-testing:LiteZipTests/AtomicStagingTests test

# Run a single test method
xcodebuild -project LiteZip.xcodeproj -scheme LiteZip -configuration Debug \
  -only-testing:LiteZipTests/AtomicStagingTests/testArchiveHiddenUntilAtomicCommit test
```

All unit tests must pass before committing or merging to `main`.

## Project Structure

```text
LiteZip/
├── LiteZipApp.swift                     # @main SwiftUI App, LiteZipAppDelegate (file open, Dock drop, NSServices compress & extract)
├── AppState.swift                       # ObservableObject global state, smart output rules, batch compress/extract orchestration
├── Engine/
│   ├── AtomicStaging.swift              # Same-dir hidden staging (.wmzip-tmp-<uuid>), renamex_np(RENAME_EXCL) file/dir commit, orphan cleanup
│   ├── ArchiveReader.swift              # Unified ArchiveReader protocol (ZIPFoundation + dynamic libarchive.2.dylib), format & security guards
│   ├── ZipEngine.swift                  # Compression/batch extraction orchestrator, encoding detection, 8 junk-file filters, Zip Slip/Symlink/Zip Bomb guards
│   ├── ZipWriter.swift                  # Custom streaming 32-bit ZIP writer (64 KB chunks, Deflate/STORE, EFS, 0x7075, 0x5455)
│   └── StringEncoding+LiteZip.swift     # CP936/GB18030/Big5/Shift-JIS/EUC-KR encodings and Unicode mojibake scoring
├── Models/
│   ├── Models.swift                     # AppMode, EncodingOption, CompressionLevel, ConflictPolicy, OutputPlan, ExtractPlan
│   └── AppSettings.swift                # UserDefaults persistence (litezip.settings.v1)
├── Views/
│   ├── ContentView.swift                # Main window shell, toolbar mode picker, ProgressBar, BannerView, FooterBar
│   ├── CompressPanel.swift              # Compress file list and SmartOutputBar
│   ├── ExtractPanel.swift               # Encoding detection banner, mojibake diff preview, entry list, multi-archive batch queue
│   ├── DropZone.swift                   # Full-height drop zone, compact drop strip, global drop overlay
│   ├── ServiceProgressPanel.swift       # Non-activating floating NSPanel HUD for Finder NSServices compress & batch extract
│   ├── SettingsView.swift               # Modal preferences sheet + Finder right-click & system shortcut guide
│   ├── FeedbackView.swift               # In-app feedback sheet
│   └── Theme.swift                      # Mint-teal light theme palette and shared view modifiers
└── Support/
    ├── Info.plist                       # Document types, UTImportedTypeDeclarations (.rar/.7z), NSServices (compressWithLiteZip / extractWithLiteZip)
    └── LiteZip.entitlements             # com.apple.security.app-sandbox: false
LiteZipTests/                            # XCTest suite (atomic staging, Info.plist service contracts, routing, multi-format batch extract, security, E2E)
project.yml                              # XcodeGen project specification (source of truth for targets)
scripts/                                 # Release DMG packaging and website deployment scripts
website/                                 # Static product website and releases.json manifest
```

## Code Style
- Swift 5, `camelCase` for functions/properties, `PascalCase` for types, `///` doc comments in concise Chinese matching existing files.
- Keep compression streaming O(1) memory (64 KB chunks in `ZipWriter`); never buffer whole files in memory.
- Keep the app strictly light-mode (`NSAppearance(named: .aqua)`) and non-resident (no persistent menu bar icon; Finder service runs terminate cleanly when no window or job remains).
- All compression and extraction writes must go through `AtomicStagingSession` (`.wmzip-tmp-<uuid>/`) and publish atomically without overwriting or mixing existing outputs (preserve Zip Slip, Symlink escape, and Zip Bomb guards).

### Example (`LiteZip/Engine/ZipEngine.swift`)
```swift
static func validatedDestination(for relativePath: String, under rootDir: URL) throws -> URL {
    if relativePath.hasPrefix("/") || relativePath.hasPrefix("\\") {
        throw EngineError.pathTraversal(relativePath)
    }
    let normalizedRel = relativePath.replacingOccurrences(of: "\\", with: "/")
    let components = normalizedRel.split(separator: "/", omittingEmptySubsequences: false)
    if components.contains("..") {
        throw EngineError.pathTraversal(relativePath)
    }
    let canonicalRoot = rootDir.resolvingSymlinksInPath().standardizedFileURL
    let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
    let candidate = canonicalRoot.appendingPathComponent(normalizedRel).standardizedFileURL
    guard candidate.path == canonicalRoot.path || candidate.path.hasPrefix(rootPrefix) else {
        throw EngineError.pathTraversal(relativePath)
    }
    return candidate
}
```

## Git Workflow
- Conventional commit prefixes: `feat:`, `fix:`, `refactor:`, `test:`, `docs:`, `release:`.
- Regenerate `LiteZip.xcodeproj` via `xcodegen generate` whenever `project.yml` or source file lists change.
- Run `xcodebuild -project LiteZip.xcodeproj -scheme LiteZip -configuration Debug test` before committing.

## Boundaries
- ✅ **Always do:** Run `xcodegen generate` after changing `project.yml`. Run the full `LiteZipTests` suite before committing. Preserve Zip Slip path-traversal validation, junk-file filtering, and atomic non-overwriting compression output.
- ⚠️ **Ask first:** Adding new SwiftPM dependencies. Changing `CFBundleIdentifier`, `NSServices` identifiers, or `AppSettings` UserDefaults keys. Running `scripts/deploy-site.sh` or publishing a GitHub Release.
- 🚫 **Never do:** Commit secrets, SSH keys, or temporary screenshots/test artifacts into the repository. Write incomplete `.zip` files directly to user-visible target paths. Overwrite an existing user `.zip` silently on name collision.

## Related Resources
<!--
Please add any missing resources needed for development.
- List each project dependency by name, with its local source path and Git repository URL.
- Link to the required documentation, such as API references or setup guides.
- Name or link to the relevant skills and briefly explain when to use each one.
-->
- **ZIPFoundation** (`0.9.20`, SwiftPM dependency used for ZIP reading/decoding/extraction):
  - Local source path: `~/Documents/Coding/github/ZIPFoundation`
  - Git repository: https://github.com/weichsel/ZIPFoundation
  - 如果没下载，自动使用: https://github.com/weichsel/ZIPFoundation 自动下载
- **XcodeGen** (local project generator for `project.yml` → `LiteZip.xcodeproj`): https://github.com/yonaskolb/XcodeGen
