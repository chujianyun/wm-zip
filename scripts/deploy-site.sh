#!/usr/bin/env bash
set -euo pipefail

# 轻压 LiteZip（wm-zip）：macOS Universal Release 构建 + releases.json 清单生成 + 静态站部署脚本
# 用法：
#   DEPLOY_HOST=user@your-server-ip ./scripts/deploy-site.sh --build       # 重新编译 Universal LiteZip.app 并打包 DMG，再部署到服务器
#   DEPLOY_HOST=user@your-server-ip ./scripts/deploy-site.sh               # 使用现有 dist/LiteZip_<ver>_macos-universal.dmg 生成清单并部署
#   DEPLOY_HOST=user@your-server-ip ./scripts/deploy-site.sh --sync-nginx  # 同时同步 8790 + 80 Nginx 虚拟主机配置并 reload nginx
#   ./scripts/deploy-site.sh --dry-run                                     # 仅在本地生成 website/releases.json、website/downloads 与 .deploy-stage，不上传
#
# 必填环境变量（非 --dry-run 时必须提供；不硬编码任何服务器地址、密码或私钥内容）：
#   DEPLOY_HOST       SSH 目标（例如 user@your-server-ip）
#
# 可选环境变量：
#   SIGN_IDENTITY     正式发布签名证书（如 "Developer ID Application: ..."）；留空时自动执行双架构完整 Ad-Hoc 封签
#   NOTARY_PROFILE    xcrun notarytool 的 keychain profile（与 SIGN_IDENTITY 配合自动公证并装订 DMG）
#   DEPLOY_SSH_KEY    SSH 私钥路径（默认 ~/.ssh/id_ed25519）
#   DEPLOY_DIR        远端静态站目录（默认 /var/www/wm-zip）
#   SITE_DOMAIN       虚拟主机主域名（默认 zip.wumingai.xyz）
#   SITE_ALIASES      虚拟主机附加域名（默认 "wm-zip.wumingai.xyz litezip.wumingai.xyz"）
#   SITE_PORT         独立静态站 Nginx 监听端口（默认 8790；同时通过 80 端口反代免端口访问）
#   SITE_PUBLIC_PORT  对外免端口访问端口（默认 80）
#   NGINX_CONF_PATH   远端 Nginx 配置文件路径（默认 /etc/nginx/conf.d/wuming-zip.conf）
#   DEPLOY_STAGE_DIR  本地暂存目录（默认 .deploy-stage）
#   DEPLOY_WEBSITE_DIR 官网源码目录（默认 website）
#   OSS_BASE_URL      安装包的 OSS 公开地址前缀（需与本机 PicGo 配置的 bucket / path 一致）

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

REMOTE_HOST="${DEPLOY_HOST:-}"
SSH_KEY="${DEPLOY_SSH_KEY:-$HOME/.ssh/id_ed25519}"
REMOTE_DIR="${DEPLOY_DIR:-/var/www/wm-zip}"
SITE_DOMAIN="${SITE_DOMAIN:-zip.wumingai.xyz}"
SITE_ALIASES="${SITE_ALIASES:-wm-zip.wumingai.xyz litezip.wumingai.xyz}"
SITE_PORT="${SITE_PORT:-8790}"
SITE_PUBLIC_PORT="${SITE_PUBLIC_PORT:-80}"
NGINX_CONF_PATH="${NGINX_CONF_PATH:-/etc/nginx/conf.d/wuming-zip.conf}"
PUBLIC_IP="${REMOTE_HOST#*@}"
STAGE_DIR="${DEPLOY_STAGE_DIR:-$ROOT_DIR/.deploy-stage}"
WEBSITE_DIR="${DEPLOY_WEBSITE_DIR:-$ROOT_DIR/website}"
DIST_DIR="${DEPLOY_DIST_DIR:-$ROOT_DIR/dist}"
SSH_OPTS=(-i "$SSH_KEY" -o BatchMode=yes -o StrictHostKeyChecking=accept-new)

OSS_BASE_URL="${OSS_BASE_URL:-https://mingmingruyue-hz.oss-cn-hangzhou.aliyuncs.com/2025}"
OSS_BASE_URL="${OSS_BASE_URL%/}"

DO_BUILD=0
DRY_RUN=0
SYNC_NGINX=0
for arg in "$@"; do
  case "$arg" in
    --build) DO_BUILD=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --sync-nginx) SYNC_NGINX=1 ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

if [[ "$DRY_RUN" -eq 0 && -z "${REMOTE_HOST//[[:space:]]/}" ]]; then
  cat >&2 <<'EOF'
ERROR: 缺少必填环境变量 DEPLOY_HOST（非 --dry-run 模式下必须通过环境变量指定部署目标服务器）。
用法示例：
  DEPLOY_HOST=user@your-server-ip ./scripts/deploy-site.sh
  DEPLOY_HOST=user@your-server-ip ./scripts/deploy-site.sh --build --sync-nginx
仅在本地生成清单与暂存目录（不上传）可使用：
  ./scripts/deploy-site.sh --dry-run
EOF
  exit 1
fi

VERSION="$(python3 - <<'PY'
import re
with open("project.yml", "r", encoding="utf-8") as f:
    text = f.read()
m = re.search(r'MARKETING_VERSION:\s*"?([^"\s]+)"?', text)
print(m.group(1) if m else "1.0")
PY
)"
RELEASED_AT="$(date +%Y-%m-%d)"
DMG_NAME="LiteZip_${VERSION}_macos-universal.dmg"
DMG_SRC="${DIST_DIR}/${DMG_NAME}"

echo "==> Product: 轻压 LiteZip | Version: v${VERSION}"

if [[ "$DO_BUILD" -eq 1 ]]; then
  echo "==> Building macOS Universal (arm64 + x86_64) Release binary..."
  DERIVED_DIR="/tmp/litezip-release-dd"
  DMG_STAGE="/tmp/litezip-dmg-src"
  mkdir -p "$DIST_DIR"
  env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY \
    xcodebuild -project "$ROOT_DIR/LiteZip.xcodeproj" \
      -scheme LiteZip -configuration Release \
      -derivedDataPath "$DERIVED_DIR" \
      ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
      clean build
  rm -rf "$DMG_STAGE" "$DMG_SRC"
  mkdir -p "$DMG_STAGE"
  RELEASE_APP="$DERIVED_DIR/Build/Products/Release/LiteZip.app"
  "$ROOT_DIR/scripts/sign-and-verify.sh" --require-universal "$RELEASE_APP"
  cp -R "$RELEASE_APP" "$DMG_STAGE/"
  ln -s /Applications "$DMG_STAGE/Applications"
  hdiutil create -volname "轻压 LiteZip ${VERSION}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_SRC"
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_SRC"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
      echo "==> Submitting DMG for Apple notarization (profile=${NOTARY_PROFILE})..."
      xcrun notarytool submit "$DMG_SRC" --keychain-profile "$NOTARY_PROFILE" --wait
      xcrun stapler staple "$DMG_SRC"
      xcrun stapler validate "$DMG_SRC"
    fi
  fi
fi

if [[ ! -f "$DMG_SRC" ]]; then
  echo "ERROR: Missing DMG artifact at $DMG_SRC (run with --build to generate it)." >&2
  exit 1
fi

# Re-staging the website must preserve the original release date and binary.
RELEASED_AT="$(python3 - "$WEBSITE_DIR/releases.json" "$VERSION" "$DMG_SRC" "$RELEASED_AT" <<'PYDATE'
import hashlib
import json
import pathlib
import sys

manifest, version, dmg, today = sys.argv[1:]
previous = json.loads(pathlib.Path(manifest).read_text()) if pathlib.Path(manifest).exists() else {}
if previous.get("version") == version:
    artifact = next(item for item in previous["artifacts"] if item["id"] == "macos-universal")
    if hashlib.sha256(pathlib.Path(dmg).read_bytes()).hexdigest() != artifact["sha256"]:
        sys.exit("ERROR: 同版本安装包与已发布清单不匹配。请使用原包，发布新构建时请先升级版本号。")
    print(previous["releasedAt"])
else:
    print(today)
PYDATE
)"

rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR/downloads/v${VERSION}"
mkdir -p "$WEBSITE_DIR/downloads/v${VERSION}"

cp -R "$WEBSITE_DIR/docs" "$WEBSITE_DIR/releases" "$STAGE_DIR/"
cp "$WEBSITE_DIR/theme.js" "$WEBSITE_DIR/docs.css" \
   "$WEBSITE_DIR/index.html" "$WEBSITE_DIR/styles.css" "$WEBSITE_DIR/app.js" \
   "$WEBSITE_DIR/icon.png" "$WEBSITE_DIR/app-preview.png" \
   "$WEBSITE_DIR/wechat-qr.jpg" "$WEBSITE_DIR/official-account-qr.jpg" \
   "$WEBSITE_DIR/robots.txt" "$WEBSITE_DIR/sitemap.xml" "$WEBSITE_DIR/llms.txt" \
   "$STAGE_DIR/"

cp "$DMG_SRC" "$STAGE_DIR/downloads/v${VERSION}/${DMG_NAME}"
cp "$DMG_SRC" "$WEBSITE_DIR/downloads/v${VERSION}/${DMG_NAME}"
ln -sfn "v${VERSION}/${DMG_NAME}" "$STAGE_DIR/downloads/${DMG_NAME}"
ln -sfn "v${VERSION}/${DMG_NAME}" "$WEBSITE_DIR/downloads/${DMG_NAME}"

python3 - "$VERSION" "$RELEASED_AT" "$DMG_NAME" "$STAGE_DIR" "$WEBSITE_DIR" "$OSS_BASE_URL" <<'PY'
import hashlib
import json
import os
import sys

version, released_at, dmg_name, stage_dir, website_dir, oss_base_url = sys.argv[1:7]
dmg_path = os.path.join(stage_dir, "downloads", f"v{version}", dmg_name)
size = os.path.getsize(dmg_path)
h = hashlib.sha256()
with open(dmg_path, "rb") as f:
    for chunk in iter(lambda: f.read(1024 * 1024), b""):
        h.update(chunk)

manifest = {
    "version": version,
    "releasedAt": released_at,
    "artifacts": [
        {
            "id": "macos-universal",
            "label": "macOS 通用版（Universal）",
            "subtitle": "原生支持 Apple Silicon（arm64）与 Intel（x86_64）· macOS 13.0+",
            "format": "DMG",
            "filename": dmg_name,
            "url": f"{oss_base_url}/{dmg_name}",
            "sizeBytes": size,
            "sizeText": f"{size / (1024 * 1024):.2f} MB",
            "sha256": h.hexdigest(),
        }
    ],
}

for target in (os.path.join(stage_dir, "releases.json"), os.path.join(website_dir, "releases.json")):
    with open(target, "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
        f.write("\n")

print(f"Generated releases.json ({dmg_name}, {manifest['artifacts'][0]['sizeText']}, sha256={h.hexdigest()[:12]}...)")
PY
python3 "$ROOT_DIR/scripts/sync-site-version.py" "$STAGE_DIR" "$WEBSITE_DIR"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "==> Dry run complete. Staged files in $STAGE_DIR"
  cat "$STAGE_DIR/releases.json"
  exit 0
fi

# 先传 OSS 并校验内容，再发布清单，避免官网拿到不可用的链接
oss_sha256() {
  local tmp sha=""
  tmp="$(mktemp)"
  if curl --noproxy '*' -fsS --max-time 300 -o "$tmp" "$1" 2>/dev/null; then
    sha="$(shasum -a 256 "$tmp" | cut -d' ' -f1)"
  fi
  rm -f "$tmp"
  printf '%s' "$sha"
}

OSS_URL="${OSS_BASE_URL}/${DMG_NAME}"
DMG_SHA="$(shasum -a 256 "$DMG_SRC" | cut -d' ' -f1)"
echo "==> Publishing DMG to ${OSS_URL} ..."
if [[ "$(oss_sha256 "$OSS_URL")" != "$DMG_SHA" ]]; then
  command -v picgo >/dev/null || { echo "ERROR: picgo CLI not found; cannot upload DMG to OSS." >&2; exit 1; }
  picgo upload "$DMG_SRC"
  if [[ "$(oss_sha256 "$OSS_URL")" != "$DMG_SHA" ]]; then
    echo "ERROR: OSS package missing or SHA-256 mismatch after upload: $OSS_URL" >&2
    exit 1
  fi
fi

echo "==> Syncing static website & DMG to ${REMOTE_HOST}:${REMOTE_DIR} ..."
ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "mkdir -p '$REMOTE_DIR'"
rsync -avz --delete --chmod=Du=rwx,Dg=rx,Do=rx,Fu=rw,Fg=r,Fo=r \
  -e "ssh -i $SSH_KEY -o BatchMode=yes -o StrictHostKeyChecking=accept-new" \
  "$STAGE_DIR/" "${REMOTE_HOST}:${REMOTE_DIR}/"

if [[ "$SYNC_NGINX" -eq 1 ]]; then
  SERVER_NAMES="$(printf '%s %s' "$SITE_DOMAIN" "$SITE_ALIASES" | xargs)"
  echo "==> Syncing Nginx ${SITE_PORT} + ${SITE_PUBLIC_PORT} config to ${REMOTE_HOST}:${NGINX_CONF_PATH} ..."
  ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "cat > '$NGINX_CONF_PATH' <<'EOF'
# 经 443 反代进来的请求 remote_addr 为 127.0.0.1，此时信任上一跳写入的真实 IP / 协议
map \$remote_addr \$wz_client_ip {
    127.0.0.1 \$http_x_real_ip;
    ::1       \$http_x_real_ip;
    default   \$remote_addr;
}

map \$http_x_forwarded_proto \$wz_forwarded_proto {
    \"\"      \$scheme;
    default \$http_x_forwarded_proto;
}

# 统一统计中台 wuming-admin
upstream wuming_zip_stats {
    server 127.0.0.1:18800;
    keepalive 8;
}

server {
    listen ${SITE_PORT};
    listen [::]:${SITE_PORT};
    server_name ${SERVER_NAMES} _;

    root ${REMOTE_DIR};
    index index.html;

    absolute_redirect off;
    port_in_redirect off;

    add_header Accept-CH \"Sec-CH-UA-Platform-Version, Sec-CH-UA-Arch, Sec-CH-UA-Bitness\" always;

    location = /index.html {
        add_header Cache-Control \"no-cache\";
        add_header Accept-CH \"Sec-CH-UA-Platform-Version, Sec-CH-UA-Arch, Sec-CH-UA-Bitness\" always;
    }

    location = /releases.json {
        add_header Cache-Control \"no-cache\";
    }

    location /downloads/ {
        try_files \$uri =404;
        add_header Cache-Control \"public, max-age=3600\";
    }

    # 下载计数：/d/v<版本>/<文件名> -> 统计中台记录后 302 到 OSS
    location ~ ^/d/v([^/]+)/([^/]+)\$ {
        proxy_pass http://wuming_zip_stats;
        proxy_http_version 1.1;
        proxy_set_header Connection \"\";
        proxy_set_header Host \$host;
        proxy_set_header X-Site-Id \"zip\";
        proxy_set_header X-Real-IP \$wz_client_ip;
        proxy_set_header X-Forwarded-Proto \$wz_forwarded_proto;
        proxy_connect_timeout 2s;
        proxy_read_timeout 5s;
        proxy_intercept_errors on;
        error_page 500 502 503 504 = @wz_direct_download;
    }

    # 统计服务不可用时直接给本站安装包，保证下载不受影响
    location @wz_direct_download {
        rewrite ^/d/(v[^/]+/[^/]+)\$ /downloads/\$1 redirect;
        return 302 /;
    }

    location /api/ {
        proxy_pass http://wuming_zip_stats;
        proxy_http_version 1.1;
        proxy_set_header Connection \"\";
        proxy_set_header Host \$host;
        proxy_set_header X-Site-Id \"zip\";
        proxy_set_header X-Real-IP \$wz_client_ip;
        proxy_set_header X-Forwarded-Proto \$wz_forwarded_proto;
        client_max_body_size 64k;
    }

    # 给搜索引擎和 AI 读取的文件：声明 UTF-8 防止中文乱码，文件缺失时返回 404 而不是首页
    location ~ ^/(robots\.txt|sitemap\.xml|llms\.txt)\$ {
        charset utf-8;
        try_files \$uri =404;
    }

    location / {
        try_files \$uri \$uri/ /index.html;
    }
}

server {
    listen ${SITE_PUBLIC_PORT};
    listen [::]:${SITE_PUBLIC_PORT};
    server_name ${SERVER_NAMES};

    include /etc/nginx/snippets/acme-challenge.conf;

    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;
    server_name ${SITE_DOMAIN};

    ssl_certificate /etc/letsencrypt/live/${SITE_DOMAIN}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${SITE_DOMAIN}/privkey.pem;
    include /etc/nginx/snippets/ssl-common.conf;

    location / {
        proxy_pass http://127.0.0.1:${SITE_PORT};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_buffering off;
        proxy_read_timeout 300s;
    }
}
EOF
nginx -t && systemctl reload nginx"
fi

if [[ "$SITE_PUBLIC_PORT" == "80" ]]; then
  PUBLIC_BASE_URL="https://${SITE_DOMAIN}"
  VERIFY_RESOLVE_PORT="443"
else
  PUBLIC_BASE_URL="http://${SITE_DOMAIN}:${SITE_PUBLIC_PORT}"
  VERIFY_RESOLVE_PORT="${SITE_PUBLIC_PORT}"
fi

echo "==> Verifying HTTP 200 via ${PUBLIC_BASE_URL}/ (resolved to ${PUBLIC_IP}) ..."
curl --noproxy '*' -fsS -I --resolve "${SITE_DOMAIN}:${VERIFY_RESOLVE_PORT}:${PUBLIC_IP}" "${PUBLIC_BASE_URL}/" | head -n 5
curl --noproxy '*' -fsS --resolve "${SITE_DOMAIN}:${VERIFY_RESOLVE_PORT}:${PUBLIC_IP}" "${PUBLIC_BASE_URL}/releases.json"
curl --noproxy '*' -fsS -I --resolve "${SITE_DOMAIN}:${VERIFY_RESOLVE_PORT}:${PUBLIC_IP}" "${PUBLIC_BASE_URL}/downloads/v${VERSION}/${DMG_NAME}" | head -n 5
curl --noproxy '*' -fsS -I --resolve "${SITE_DOMAIN}:${VERIFY_RESOLVE_PORT}:${PUBLIC_IP}" "${PUBLIC_BASE_URL}/downloads/${DMG_NAME}" | head -n 5

# HEAD 请求不计入下载量
echo "==> Verifying tracked download redirect ..."
curl --noproxy '*' -sS -I -o /dev/null -w "  -> %{http_code} %{redirect_url}\n" --resolve "${SITE_DOMAIN}:${VERIFY_RESOLVE_PORT}:${PUBLIC_IP}" "${PUBLIC_BASE_URL}/d/v${VERSION}/${DMG_NAME}"

echo "==> Verifying HTTP 200 via independent port ${SITE_DOMAIN}:${SITE_PORT} (resolved to ${PUBLIC_IP}) ..."
curl --noproxy '*' -fsS -I --resolve "${SITE_DOMAIN}:${SITE_PORT}:${PUBLIC_IP}" "http://${SITE_DOMAIN}:${SITE_PORT}/" | head -n 5

echo "==> Deployed 轻压 LiteZip v${VERSION} to ${PUBLIC_BASE_URL}/ (backend port ${SITE_PORT}, dir ${REMOTE_DIR})"
