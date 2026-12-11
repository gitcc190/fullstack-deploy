#!/bin/bash
# ============================================================
# healthcheck.sh —— 一条命令看全栈状态
#
# 三层检查，从下往上：
#   1. 容器层：每个容器是否在跑、是否 healthy
#   2. 网络层：容器之间能不能连通
#   3. 应用层：HTTP 探活 + 关键接口是否返回 200
#
# 退出码：0 全绿 / 1 有异常（可以直接给 cron 或 Jenkins 用）
# ============================================================
set -uo pipefail

HERE="$(cd "${BASH_SOURCE[0]%/*}/.." && pwd)"
cd "${HERE}"

FAIL=0
log()  { printf '%s\n' "$*"; }
ok()   { printf '  [ OK ] %s\n' "$*"; }
bad()  { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }

log "=============================================="
log " fullstack-deploy 健康检查  $(date '+%F %T')"
log "=============================================="

# ---------- 1. 容器状态 ----------
log "[1/3] 容器状态"
EXPECTED="fs-nginx fs-flask fs-tomcat fs-mysql fs-redis"
for name in ${EXPECTED}; do
    state="$(docker inspect -f '{{.State.Status}}' "${name}" 2>/dev/null || echo "missing")"
    health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${name}" 2>/dev/null || echo "-")"
    case "${state}" in
        running)
            if [ "${health}" = "unhealthy" ]; then
                bad "${name} 运行中但 unhealthy"
            else
                ok "${name} running (${health})"
            fi
            ;;
        *) bad "${name} 状态异常：${state}" ;;
    esac
done

# ---------- 2. 网络连通 ----------
log "[2/3] 容器互通"
if docker compose exec -T nginx bash -c 'exec 3<>/dev/tcp/flask/5000' 2>/dev/null; then
    ok "nginx -> flask:5000"
else
    bad "nginx 连不上 flask:5000"
fi
if docker compose exec -T nginx bash -c 'exec 3<>/dev/tcp/tomcat/8080' 2>/dev/null; then
    ok "nginx -> tomcat:8080"
else
    bad "nginx 连不上 tomcat:8080"
fi
if docker compose exec -T flask python -c \
    'import socket;socket.create_connection(("mysql",3306),3)' 2>/dev/null; then
    ok "flask -> mysql:3306"
else
    bad "flask 连不上 mysql:3306"
fi

# ---------- 3. HTTP 接口 ----------
log "[3/3] HTTP 接口"
check_url() {
    local url="$1" desc="$2" expect="${3:-200}"
    local code
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "${url}" || echo "000")"
    if [ "${code}" = "${expect}" ]; then
        ok "${desc}  HTTP ${code}"
    else
        bad "${desc}  HTTP ${code}（期望 ${expect}）"
    fi
}

check_url "http://127.0.0.1/healthz"          "Nginx 自身探活"
check_url "http://127.0.0.1/"                 "首页（轮询到任一后端）"
check_url "http://127.0.0.1/api/health"       "应用就绪探针"
check_url "http://127.0.0.1/api/items"        "商品列表接口"
check_url "http://127.0.0.1:9090/-/healthy"   "Prometheus"
check_url "http://127.0.0.1:3000/api/health"  "Grafana"

# ---------- 汇总 ----------
log "----------------------------------------------"
if [ "${FAIL}" -eq 0 ]; then
    log "结论：全部正常"
    exit 0
else
    log "结论：${FAIL} 项异常，按上面的 [FAIL] 逐条排查"
    log "常用命令：docker compose ps / docker compose logs --tail=50 <服务名>"
    exit 1
fi
