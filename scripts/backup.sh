#!/bin/bash
# ============================================================
# backup.sh —— 备份 MySQL 到宿主机目录，保留 7 天
#
# 用法：
#   ./scripts/backup.sh                 # 默认备份到 ./backups
#   ./scripts/backup.sh /data/backup    # 指定目录
#
# 设计要点：
#   1. 用只读账号 backupuser，不用 root，也不用应用账号
#   2. 备份在容器里执行、管道到宿主机文件，不落容器内部
#      （容器一删备份就没了，这是最常见的错误）
#   3. 三道校验：退出码 + 文件非空 + gzip -t
#   4. 只删自己命名规则下的文件，不用 find -delete 兜底删目录
# ============================================================
set -euo pipefail

HERE="$(cd "${BASH_SOURCE[0]%/*}/.." && pwd)"
BACKUP_DIR="${1:-${HERE}/backups}"
KEEP_DAYS="${KEEP_DAYS:-7}"
STAMP="$(date +%Y%m%d_%H%M%S)"

cd "${HERE}"

# .env 里的密码与库名
set -a
# shellcheck disable=SC1091
source "${HERE}/.env"
set +a

: "${MYSQL_DATABASE:?缺少 MYSQL_DATABASE，先 cp .env.example .env}"
: "${MYSQL_BACKUP_PASSWORD:?缺少 MYSQL_BACKUP_PASSWORD}"

log() { printf '%s [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2"; }

mkdir -p "${BACKUP_DIR}"
OUT="${BACKUP_DIR}/${MYSQL_DATABASE}_${STAMP}.sql.gz"

log INFO "开始备份：${MYSQL_DATABASE} -> ${OUT}"

# -T 关闭 TTY 分配，否则在 cron / 管道里会报 "the input device is not a TTY"
# --single-transaction 对 InnoDB 拿一致性快照，不锁表
# --no-tablespaces 避免需要 PROCESS 权限（8.0 起 mysqldump 默认会查表空间）
if ! docker compose exec -T mysql mysqldump \
        -ubackupuser -p"${MYSQL_BACKUP_PASSWORD}" \
        --single-transaction --quick --no-tablespaces \
        --default-character-set=utf8mb4 \
        "${MYSQL_DATABASE}" 2>/tmp/backup_err.$$ \
     | gzip -c > "${OUT}"; then
    err="$(cat /tmp/backup_err.$$ 2>/dev/null || true)"
    rm -f /tmp/backup_err.$$ "${OUT}"
    log ERROR "备份失败：${err}"
    exit 1
fi
rm -f /tmp/backup_err.$$

# 第二道：文件必须非空
[ -s "${OUT}" ] || { log ERROR "备份文件为空：${OUT}"; exit 1; }

# 第三道：gzip 结构完整（写入中断会在这里暴露）
gzip -t "${OUT}" 2>/dev/null || { log ERROR "gzip 校验失败，文件损坏：${OUT}"; exit 1; }

SIZE="$(du -h "${OUT}" | awk '{print $1}')"
LINES="$(gzip -dc "${OUT}" | wc -l)"
log INFO "备份完成：大小 ${SIZE}，SQL 行数 ${LINES}"

# 清理超期备份：只删本脚本命名规则下的 .sql.gz
DELETED="$(find "${BACKUP_DIR}" -maxdepth 1 -type f -name "${MYSQL_DATABASE}_*.sql.gz" \
    -mtime "+${KEEP_DAYS}" -print -delete | wc -l | tr -d ' ')"
log INFO "清理 ${KEEP_DAYS} 天前的备份：删除 ${DELETED} 个文件"
log INFO "当前备份目录占用：$(du -sh "${BACKUP_DIR}" | awk '{print $1}')"

exit 0
