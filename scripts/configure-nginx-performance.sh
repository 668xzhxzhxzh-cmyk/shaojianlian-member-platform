#!/usr/bin/env bash
set -euo pipefail

nginx_site="${1:-/etc/nginx/sites-enabled/shao-coach}"
backup_root="${2:-/var/backups/shao-coach/nginx-performance}"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "必须以 root 运行 Nginx 性能配置。" >&2
  exit 1
fi

nginx_target="$(readlink -f "$nginx_site")"
case "$nginx_target" in
  /etc/nginx/*) ;;
  *) echo "Nginx 站点配置不在 /etc/nginx 内，拒绝修改。" >&2; exit 1 ;;
esac
if [[ ! -f "$nginx_target" ]]; then
  echo "找不到 Nginx 站点配置。" >&2
  exit 1
fi

stamp="$(date -u +'%Y%m%d-%H%M%S')"
backup_dir="$backup_root/$stamp"
install -d -m 0700 "$backup_dir"
backup_file="$backup_dir/$(basename "$nginx_target")"
cp --preserve=mode,ownership,timestamps "$nginx_target" "$backup_file"

temporary="$(mktemp "${nginx_target}.performance.XXXXXX")"
cleanup() { rm -f "$temporary"; }
trap cleanup EXIT

python3 - "$nginx_target" "$temporary" <<'PY'
from pathlib import Path
import re
import sys

source = Path(sys.argv[1])
target = Path(sys.argv[2])
text = source.read_text(encoding="utf-8")
begin = "# BEGIN SHAO EDGE PERFORMANCE"
end = "# END SHAO EDGE PERFORMANCE"
if text.count(begin) != text.count(end) or text.count(begin) > 1:
    raise SystemExit("性能配置标记不完整，拒绝自动修改")
if begin in text:
    pattern = re.compile(rf"^[ \\t]*{re.escape(begin)}\\n.*?^[ \\t]*{re.escape(end)}\\n?", re.MULTILINE | re.DOTALL)
    text, count = pattern.subn("", text)
    if count != 1:
        raise SystemExit("无法唯一移除旧性能配置")

static_location = '''# BEGIN SHAO EDGE PERFORMANCE
gzip on;
gzip_comp_level 5;
gzip_min_length 1024;
gzip_proxied any;
gzip_types text/plain text/css application/javascript application/json application/manifest+json image/svg+xml font/woff2;

location ^~ /_next/static/ {
    proxy_pass http://127.0.0.1:3000;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header Accept-Encoding "";
    proxy_hide_header Cache-Control;
    proxy_hide_header X-Powered-By;
    proxy_buffering on;
    proxy_read_timeout 30s;
    expires 365d;
    add_header Cache-Control "public, max-age=31536000, immutable" always;
}
# END SHAO EDGE PERFORMANCE

'''

if re.search(r"^[ \t]*location\s+\^~\s+/_next/static/\s*\{", text, re.MULTILINE):
    raise SystemExit("已存在未受管理的 Next 静态资源路由，拒绝重复添加")
location_match = re.search(r"^[ \t]*location\s+/\s*\{", text, re.MULTILINE)
if not location_match:
    raise SystemExit("找不到网站根 location，拒绝修改")
text = text[:location_match.start()] + static_location + text[location_match.start():]
target.write_text(text, encoding="utf-8")
PY

chmod --reference="$nginx_target" "$temporary"
chown --reference="$nginx_target" "$temporary"
mv -f "$temporary" "$nginx_target"

restore() {
  local restore_tmp
  restore_tmp="$(mktemp "${nginx_target}.restore.XXXXXX")"
  cp --preserve=mode,ownership,timestamps "$backup_file" "$restore_tmp"
  mv -f "$restore_tmp" "$nginx_target"
  nginx -t >/dev/null 2>&1 || true
  systemctl reload nginx >/dev/null 2>&1 || true
}

if ! nginx -t >/dev/null 2>&1; then
  restore
  echo "Nginx 配置校验失败，已恢复旧配置。" >&2
  exit 1
fi
if ! systemctl reload nginx; then
  restore
  echo "Nginx 重载失败，已恢复旧配置。" >&2
  exit 1
fi
if ! curl -fsS --max-time 5 http://127.0.0.1/health | grep -q '"ok":true'; then
  restore
  echo "网站健康检查失败，已恢复旧配置。" >&2
  exit 1
fi

echo "NGINX_EDGE_PERFORMANCE_OK static_cache=365d gzip=on"
