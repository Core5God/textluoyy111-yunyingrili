#!/bin/bash
# sync-feishu-table.sh
# 通过飞书开放平台 API 自动拉取多维表数据 → 更新本地缓存 → 触发 JSON + HTML 同步
#
# 用法:
#   bash sync-feishu-table.sh                # 单次同步
#   bash sync-feishu-table.sh --watch [秒]   # 定时轮询（默认300秒/5分钟）
#   bash sync-feishu-table.sh --daemon        # 后台守护运行
#
# 环境变量（必须配置）:
#   FEISHU_APP_ID       - 飞书应用 App ID
#   FEISHU_APP_SECRET   - 飞书应用 App Secret
#   FEISHU_APP_TOKEN    - 多维表格 app_token（URL 中获取）
#   FEISHU_TABLE_ID     - 数据表 table_id（URL 中获取）
#
# 配置方式（二选一）:
#   1. export 环境变量
#   2. 创建 .env 文件（见下方模板）
#
# .env 模板:
#   FEISHU_APP_ID=cli_xxxx
#   FEISHU_APP_SECRET=xxxx
#   FEISHU_APP_TOKEN=Rf1tbi2xCaISXEsv9DjczESknff
#   FEISHU_TABLE_ID=tblmYuFLRvuotIjP

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CACHE_DIR="$SCRIPT_DIR/.kiro/feishu-cache"
ENV_FILE="$SCRIPT_DIR/.env"
LOG_FILE="$SCRIPT_DIR/.kiro/feishu-cache/sync.log"

# 加载 .env
if [ -f "$ENV_FILE" ]; then
  set -a; source "$ENV_FILE"; set +a
fi

# 校验必要环境变量
check_env() {
  local missing=()
  [ -z "${FEISHU_APP_ID:-}" ] && missing+=("FEISHU_APP_ID")
  [ -z "${FEISHU_APP_SECRET:-}" ] && missing+=("FEISHU_APP_SECRET")
  [ -z "${FEISHU_APP_TOKEN:-}" ] && missing+=("FEISHU_APP_TOKEN")
  [ -z "${FEISHU_TABLE_ID:-}" ] && missing+=("FEISHU_TABLE_ID")

  if [ ${#missing[@]} -gt 0 ]; then
    echo "❌ 缺少环境变量: ${missing[*]}"
    echo ""
    echo "请配置以下变量（export 或写入 .env 文件）:"
    echo "  FEISHU_APP_ID=cli_xxxx"
    echo "  FEISHU_APP_SECRET=xxxx"
    echo "  FEISHU_APP_TOKEN=xxxx    # 从多维表格 URL 获取"
    echo "  FEISHU_TABLE_ID=xxxx     # 从多维表格 URL 获取"
    echo ""
    echo "飞书多维表 URL 格式:"
    echo "  https://xxx.feishu.cn/base/{app_token}?table={table_id}&view=xxx"
    return 1
  fi
}

# 获取 tenant_access_token
get_token() {
  local resp
  resp=$(curl -s -X POST "https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal" \
    -H "Content-Type: application/json" \
    -d "{\"app_id\":\"${FEISHU_APP_ID}\",\"app_secret\":\"${FEISHU_APP_SECRET}\"}")

  local code
  code=$(echo "$resp" | python3 -c "import sys,json;print(json.load(sys.stdin).get('code',1))" 2>/dev/null || echo "1")
  if [ "$code" != "0" ]; then
    echo "❌ 获取飞书 Token 失败: $resp" >&2
    return 1
  fi
  echo "$resp" | python3 -c "import sys,json;print(json.load(sys.stdin)['tenant_access_token'])"
}

# 拉取多维表全量记录并转为缓存 Markdown
fetch_and_cache() {
  local token="$1"
  local all_records="[]"
  local page_token=""
  local has_more="true"

  # 分页拉取全部记录
  while [ "$has_more" = "true" ]; do
    local url="https://open.feishu.cn/open-apis/bitable/v1/apps/${FEISHU_APP_TOKEN}/tables/${FEISHU_TABLE_ID}/records?page_size=100"
    [ -n "$page_token" ] && url="${url}&page_token=${page_token}"

    local resp
    resp=$(curl -s -X GET "$url" -H "Authorization: Bearer $token")

    local code
    code=$(echo "$resp" | python3 -c "import sys,json;print(json.load(sys.stdin).get('code',1))" 2>/dev/null || echo "1")
    if [ "$code" != "0" ]; then
      echo "❌ 拉取记录失败: $resp" >&2
      return 1
    fi

    # 合并记录 + 获取分页信息
    read -r all_records has_more page_token < <(echo "$resp" | python3 -c "
import sys, json
resp = json.load(sys.stdin)
data = resp.get('data', {})
items = data.get('items', [])
existing = json.loads('${all_records}' if '${all_records}' != '[]' else '[]')
# 这里不能直接内联，用 stdin
print(json.dumps(existing + items))
print(str(data.get('has_more', False)).lower())
print(data.get('page_token', ''))
" 2>/dev/null || echo "[] false ")
  done

  # 将记录转为 Markdown 表格格式（与现有缓存格式一致）
  local md_file="$CACHE_DIR/feishu-${FEISHU_APP_TOKEN:0:10}.md"
  echo "$all_records" | python3 -c "
import sys, json

records = json.load(sys.stdin)
lines = ['# 运营日历', '', '### 数据表', '', '| 文本 | 日期 | 运营事件 | 类型 |', '|---|---|---|---|']

idx = 0
for r in records:
    fields = r.get('fields', {})
    # 飞书多维表字段值可能是字符串或富文本对象
    def get_text(v):
        if isinstance(v, str):
            return v
        if isinstance(v, list):
            return ''.join(item.get('text','') if isinstance(item,dict) else str(item) for item in v)
        if isinstance(v, (int, float)):
            return str(int(v)) if isinstance(v, float) and v == int(v) else str(v)
        return str(v) if v else ''

    date = get_text(fields.get('日期', ''))
    name = get_text(fields.get('运营事件', ''))
    etype = get_text(fields.get('类型', ''))

    # 日期可能是时间戳（毫秒）
    if date and date.isdigit() and len(date) >= 10:
        import datetime
        ts = int(date) / 1000 if len(date) > 10 else int(date)
        date = datetime.datetime.fromtimestamp(ts).strftime('%Y-%m-%d')

    if not date or not name:
        continue

    idx += 1
    lines.append(f'| {idx} | {date} | {name} | {etype} |')

with open('$md_file', 'w', encoding='utf-8') as f:
    f.write('\n'.join(lines) + '\n')

print(f'{idx}')
" 2>/dev/null

  local count=$?
  echo "$md_file"
}

# 单次完整同步：飞书API → 缓存MD → JSON + HTML
sync_once() {
  echo "🔄 [$(date '+%Y-%m-%d %H:%M:%S')] 开始同步飞书多维表..."

  local token
  token=$(get_token) || return 1

  local result
  result=$(fetch_and_cache "$token") || return 1

  echo "📄 飞书数据已缓存: $result"

  # 触发现有的解析脚本，生成 JSON + 更新 HTML 内联数据
  bash "$SCRIPT_DIR/sync-feishu-events.sh"
}

# 主逻辑
mkdir -p "$CACHE_DIR"

case "${1:-}" in
  --watch)
    check_env || exit 1
    INTERVAL=${2:-300}
    echo "👀 定时同步模式启动，每 ${INTERVAL}s 从飞书拉取最新数据..."
    echo "   多维表: ${FEISHU_APP_TOKEN}"
    echo "   数据表: ${FEISHU_TABLE_ID}"
    echo "   按 Ctrl+C 停止"
    echo ""
    while true; do
      sync_once 2>&1 | tee -a "$LOG_FILE"
      echo "⏳ 下次同步: $(date -d "+${INTERVAL} seconds" '+%H:%M:%S' 2>/dev/null || date -v+${INTERVAL}S '+%H:%M:%S' 2>/dev/null || echo "${INTERVAL}s后")"
      sleep "$INTERVAL"
    done
    ;;
  --daemon)
    check_env || exit 1
    INTERVAL=${2:-300}
    echo "🚀 后台守护模式启动..."
    nohup bash "$0" --watch "$INTERVAL" > "$LOG_FILE" 2>&1 &
    echo "   PID: $!"
    echo "   日志: $LOG_FILE"
    echo "   停止: kill $!"
    ;;
  *)
    check_env || exit 1
    sync_once
    ;;
esac
