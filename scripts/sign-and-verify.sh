#!/usr/bin/env bash
set -euo pipefail

# 轻压 LiteZip（wm-zip）：两阶段代码封签、可选 Apple 公证与强制签名门禁脚本
#
# 用法：
#   ./scripts/sign-and-verify.sh <path/to/LiteZip.app>
#   ./scripts/sign-and-verify.sh --require-universal <path/to/LiteZip.app>
#   ./scripts/sign-and-verify.sh --verify-only [--require-universal] <path/to/LiteZip.app>
#   SIGN_IDENTITY="Developer ID Application: ..." NOTARY_PROFILE="..." \
#     ./scripts/sign-and-verify.sh --require-universal --dmg dist/LiteZip.dmg <path/to/LiteZip.app>
#
# 环境变量（均可选）：
#   SIGN_IDENTITY    签名证书名称（如 "Developer ID Application: ..."）；
#                    留空时自动执行双架构完整包级 Ad-Hoc 封签（codesign --sign -），
#                    保证存在 _CodeSignature/CodeResources 与合法 Designated Requirement，
#                    避免 macOS TCC 无法持久化授权而连环弹窗。
#   NOTARY_PROFILE   xcrun notarytool 的 keychain profile 名称；仅在配置了 SIGN_IDENTITY 且非空时执行公证与装订。
#   BUNDLE_ID        期望绑定的代码签名 Identifier（默认 com.wuming.litezip）。

VERIFY_ONLY=0
REQUIRE_UNIVERSAL=0
DMG_PATH=""
APP_PATH=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --verify-only)
      VERIFY_ONLY=1
      shift
      ;;
    --require-universal)
      REQUIRE_UNIVERSAL=1
      shift
      ;;
    --dmg)
      DMG_PATH="${2:-}"
      [[ -n "$DMG_PATH" ]] || { echo "ERROR: --dmg requires a path argument." >&2; exit 1; }
      shift 2
      ;;
    -h|--help)
      sed -n '3,20p' "$0"
      exit 0
      ;;
    -*)
      echo "ERROR: Unknown option: $1" >&2
      exit 1
      ;;
    *)
      if [[ -z "$APP_PATH" ]]; then
        APP_PATH="$1"
      else
        echo "ERROR: Unexpected extra argument: $1" >&2
        exit 1
      fi
      shift
      ;;
  esac
done

if [[ -z "$APP_PATH" || ! -d "$APP_PATH" ]]; then
  echo "ERROR: Missing or invalid .app bundle path: ${APP_PATH:-<empty>}" >&2
  exit 1
fi

BUNDLE_ID="${BUNDLE_ID:-com.wuming.litezip}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

sign_app() {
  local app="$1"
  # 清理可能残留的 AppleDouble / Finder 扩展属性，避免 codesign 报 resource fork / Finder information 错误
  xattr -cr "$app" 2>/dev/null || true

  if [[ -n "${SIGN_IDENTITY//[[:space:]]/}" ]]; then
    echo "==> Signing $(basename "$app") with Developer certificate (Hardened Runtime + Timestamp)..."
    codesign --force --deep --options runtime --timestamp \
      --sign "$SIGN_IDENTITY" \
      --identifier "$BUNDLE_ID" \
      "$app"
  else
    echo "==> Signing $(basename "$app") with full bundle Ad-Hoc signature (identifier=${BUNDLE_ID})..."
    codesign --force --deep \
      --sign - \
      --identifier "$BUNDLE_ID" \
      "$app"
  fi
}

verify_app() {
  local app="$1"
  local exec_bin="$app/Contents/MacOS/LiteZip"
  local code_resources="$app/Contents/_CodeSignature/CodeResources"

  echo "==> Running mandatory code-signing gate on $app ..."

  if [[ ! -f "$exec_bin" ]]; then
    echo "ERROR: Executable missing at $exec_bin" >&2
    return 1
  fi

  if [[ ! -f "$code_resources" ]]; then
    echo "ERROR: Missing $code_resources (bundle is not properly sealed; macOS TCC will fail to persist grants)." >&2
    return 1
  fi

  codesign --verify --deep --strict --verbose=2 "$app"

  local dr_out
  dr_out="$(codesign -d -r - "$app" 2>&1)"
  if ! grep -q "designated =>" <<<"$dr_out"; then
    echo "ERROR: Failed to extract Designated Requirement from $app:" >&2
    echo "$dr_out" >&2
    return 1
  fi
  echo "  -> Designated Requirement: $(grep "designated =>" <<<"$dr_out" | head -n 1)"

  local archs
  archs="$(lipo -archs "$exec_bin")"
  echo "  -> Mach-O architectures: $archs"

  if [[ "$REQUIRE_UNIVERSAL" -eq 1 ]]; then
    if [[ " $archs " != *" arm64 "* || " $archs " != *" x86_64 "* ]]; then
      echo "ERROR: Expected Universal binary (arm64 + x86_64), got: $archs" >&2
      return 1
    fi
  fi

  for arch in $archs; do
    local slice_info
    if ! slice_info="$(codesign -dvv --arch="$arch" "$app" 2>&1)"; then
      echo "ERROR: Slice '$arch' is unsigned or invalid:" >&2
      echo "$slice_info" >&2
      return 1
    fi
    if ! grep -q "Identifier=${BUNDLE_ID}" <<<"$slice_info"; then
      echo "ERROR: Slice '$arch' is missing expected Identifier=${BUNDLE_ID}:" >&2
      echo "$slice_info" >&2
      return 1
    fi
    if grep -q "Sealed Resources=none" <<<"$slice_info"; then
      echo "ERROR: Slice '$arch' has Sealed Resources=none:" >&2
      echo "$slice_info" >&2
      return 1
    fi
    if grep -q "Info.plist=not bound" <<<"$slice_info"; then
      echo "ERROR: Slice '$arch' has Info.plist=not bound:" >&2
      echo "$slice_info" >&2
      return 1
    fi
    echo "  -> Slice [$arch] verified OK ($(grep '^Signature=' <<<"$slice_info" || grep '^Authority=' <<<"$slice_info" | head -n 1))"
  done

  echo "==> Code-signing gate PASSED."
}

notarize_if_configured() {
  local app="$1"
  local dmg="$2"

  if [[ -z "${SIGN_IDENTITY//[[:space:]]/}" || -z "${NOTARY_PROFILE//[[:space:]]/}" ]]; then
    return 0
  fi

  if [[ -n "$dmg" ]]; then
    echo "==> Signing DMG $dmg with Developer certificate..."
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$dmg"
    echo "==> Submitting DMG for Apple notarization (profile=${NOTARY_PROFILE})..."
    xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
    echo "==> Stapling notarization ticket to DMG..."
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
  else
    local tmp_zip
    tmp_zip="$(mktemp -t litezip-notary).zip"
    trap 'rm -f "$tmp_zip"' RETURN
    ditto -c -k --keepParent "$app" "$tmp_zip"
    echo "==> Submitting App bundle for Apple notarization (profile=${NOTARY_PROFILE})..."
    xcrun notarytool submit "$tmp_zip" --keychain-profile "$NOTARY_PROFILE" --wait
    echo "==> Stapling notarization ticket to App..."
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
  fi
}

if [[ "$VERIFY_ONLY" -eq 0 ]]; then
  sign_app "$APP_PATH"
fi

verify_app "$APP_PATH"

if [[ "$VERIFY_ONLY" -eq 0 ]]; then
  notarize_if_configured "$APP_PATH" "$DMG_PATH"
fi
