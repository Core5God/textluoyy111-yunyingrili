#!/bin/bash
# sync-feishu-events.sh
# 从飞书缓存的 Markdown 文件解析运营日历数据，生成 ops-events.json
#
# 用法:
#   bash sync-feishu-events.sh          # 单次同步
#   bash sync-feishu-events.sh --watch  # 监听模式，缓存文件变化时自动同步
#
# 飞书文档更新后，缓存到 .kiro/feishu-cache/ 目录即可自动同步

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CACHE_DIR="$SCRIPT_DIR/.kiro/feishu-cache"
OUTPUT="$SCRIPT_DIR/ops-events.json"

sync_once() {
  # 查找飞书缓存的 markdown 文件
  MD_FILE=$(find "$CACHE_DIR" -name "feishu-*.md" -type f | head -1)

  if [ -z "$MD_FILE" ]; then
    echo "❌ 未找到飞书缓存文件，请先同步飞书文档到 $CACHE_DIR"
    return 1
  fi

  echo "📄 解析飞书文档: $MD_FILE"

  python3 -c "
import json, re, sys

events = []
with open('$MD_FILE', 'r', encoding='utf-8') as f:
    for line in f:
        line = line.strip()
        m = re.match(r'^\|\s*\d+\s*\|\s*(\d{4}-\d{2}-\d{2})\s*\|\s*(.+?)\s*\|\s*(.+?)\s*\|', line)
        if m:
            events.append({'date': m.group(1), 'name': m.group(2).strip(), 'type': m.group(3).strip()})

events.sort(key=lambda e: e['date'])

with open('$OUTPUT', 'w', encoding='utf-8') as f:
    json.dump(events, f, ensure_ascii=False, indent=2)

# 同步内联数据到 ops-portal.html
html_file = '$SCRIPT_DIR/ops-portal.html'
inline_json = json.dumps(events, ensure_ascii=False, separators=(',', ':'))
import re as re2
with open(html_file, 'r', encoding='utf-8') as f:
    html = f.read()
html = re2.sub(r'var _inlineEvents=\[.*?\];', 'var _inlineEvents=' + inline_json + ';', html, count=1)
with open(html_file, 'w', encoding='utf-8') as f:
    f.write(html)

print(f'✅ 同步完成！共 {len(events)} 条运营事件 → $OUTPUT + HTML内联')
"
}

# --watch 模式：轮询检测文件变化，自动同步
if [ "$1" = "--watch" ]; then
  POLL_INTERVAL=${2:-30}  # 默认30秒检测一次
  echo "👀 监听模式启动，每 ${POLL_INTERVAL}s 检测飞书缓存变化..."
  echo "   监听目录: $CACHE_DIR"
  echo "   输出文件: $OUTPUT"
  echo "   按 Ctrl+C 停止"
  echo ""

  LAST_HASH=""
  while true; do
    # 计算所有缓存 md 文件的内容哈希
    CURRENT_HASH=$(find "$CACHE_DIR" -name "feishu-*.md" -type f -exec md5sum {} \; 2>/dev/null | sort | md5sum)
    if [ "$CURRENT_HASH" != "$LAST_HASH" ]; then
      if [ -n "$LAST_HASH" ]; then
        echo "🔄 [$(date '+%H:%M:%S')] 检测到飞书缓存变化，自动同步..."
      fi
      sync_once
      LAST_HASH="$CURRENT_HASH"
    fi
    sleep "$POLL_INTERVAL"
  done
else
  sync_once
fi
