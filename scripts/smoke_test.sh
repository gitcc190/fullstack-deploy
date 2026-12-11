#!/bin/bash
# ============================================================
# smoke_test.sh —— 冒烟测试：部署完成后跑一遍，验证核心链路
#
# 和 healthcheck 的区别：
#   healthcheck 看"活没活着"
#   smoke_test 看"活儿干得对不对" —— 数据能不能查到、缓存有没有生效、
#   写库之后缓存有没有被删掉、负载均衡是不是真的轮询
#
# 用法：./scripts/smoke_test.sh
#       BASE=http://10.0.0.5 ./scripts/smoke_test.sh    # 测远端
#       SMOKE_WRITE=0 ./scripts/smoke_test.sh          # 跳过写接口，只读
# 退出码：0 全通过 / 1 有失败
#
# 注意：默认会往 items 表插一条名为「冒烟测试-时间戳」的记录。
# 不想留脏数据就跑 SMOKE_WRITE=0，或者事后执行：
#   docker compose exec mysql mysql -uroot -p"$MYSQL_ROOT_PASSWORD" appdb \
#     -e "DELETE FROM items WHERE name LIKE '冒烟测试-%';"
# ============================================================
set -uo pipefail

BASE="${BASE:-http://127.0.0.1}"
SMOKE_WRITE="${SMOKE_WRITE:-1}"
PASS=0
FAIL=0

ok()  { printf '  [PASS] %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }

echo "===== 冒烟测试 $(date '+%F %T') ====="

# 1. 首页可访问
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "${BASE}/")"
[ "${code}" = "200" ] && ok "首页返回 200" || bad "首页返回 ${code}"

# 2. 就绪探针
body="$(curl -s --max-time 5 "${BASE}/api/health")"
echo "${body}" | grep -q '"ok": *true' && ok "就绪探针 ok=true" || bad "就绪探针异常：${body}"

# 3. 静态资源：Nginx 直接返回，且带缓存头
css_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "${BASE}/static/style.css")"
css_cc="$(curl -s -D - -o /dev/null --max-time 5 "${BASE}/static/style.css" \
          | awk -F': ' 'tolower($1)=="cache-control"{print $2}' | tr -d '\r')"
if [ "${css_code}" = "200" ] && [ -n "${css_cc}" ]; then
    ok "静态资源 200，Cache-Control=${css_cc}"
else
    bad "静态资源异常（code=${css_code} cache-control=${css_cc:-空}）"
fi

# 4. 商品接口能查到数据
count="$(curl -s --max-time 5 "${BASE}/api/items" | python3 -c 'import sys,json;print(json.load(sys.stdin)["count"])' 2>/dev/null || echo 0)"
[ "${count}" -ge 1 ] && ok "商品接口返回 ${count} 条" || bad "商品接口无数据"

# 5. 缓存生效：连打两次，第二次 source 应为 redis
first="$(curl -s --max-time 5 "${BASE}/api/items" | python3 -c 'import sys,json;print(json.load(sys.stdin)["source"])' 2>/dev/null || echo err)"
second="$(curl -s --max-time 5 "${BASE}/api/items" | python3 -c 'import sys,json;print(json.load(sys.stdin)["source"])' 2>/dev/null || echo err)"
if [ "${second}" = "redis" ]; then
    ok "缓存生效（第一次 ${first} / 第二次 ${second}）"
else
    bad "缓存未生效（第一次 ${first} / 第二次 ${second}）"
fi

# 6. 写接口 + 缓存失效
#    先确保缓存里有数据，再 POST，再读：这一次必须回源到 mysql
#    如果还是 redis，说明写完没删缓存 —— 页面看到的就是旧列表
if [ "${SMOKE_WRITE}" = "1" ]; then
    stamp="$(date '+%H%M%S')"
    curl -s --max-time 5 "${BASE}/api/items" >/dev/null    # 建缓存
    resp="$(curl -s --max-time 8 -XPOST "${BASE}/api/items" \
            -H 'Content-Type: application/json' \
            -d "{\"name\":\"冒烟测试-${stamp}\",\"category\":\"测试\",\"price\":1.23,\"stock\":1}")"
    new_id="$(echo "${resp}" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("id",""))' 2>/dev/null || echo "")"
    after="$(curl -s --max-time 5 "${BASE}/api/items" \
             | python3 -c 'import sys,json;d=json.load(sys.stdin);print("%s|%s" % (d["source"], d["items"][-1]["name"]))' 2>/dev/null || echo "err|")"

    if [ -n "${new_id}" ] && [ "${after}" = "mysql|冒烟测试-${stamp}" ]; then
        ok "写接口落库 id=${new_id}，缓存已失效回源 mysql"
    else
        bad "写接口或缓存失效异常（id=${new_id} 读回=${after}）"
    fi
else
    echo "  [SKIP] 写接口（SMOKE_WRITE=0）"
fi

# 7. 负载均衡：连打 9 次，看命中的后端是否出现两种
#    用 nginx 统一打的 X-Served-By 判断，而不是后端的 X-Backend：
#    Tomcat 是 JSP，不方便加自定义响应头，只有 Flask 会带 X-Backend
echo "  采样 9 次响应后端..."
declare -A seen
for _ in $(seq 1 9); do
    b="$(curl -s -D - -o /dev/null --max-time 5 "${BASE}/" \
         | awk -F': ' 'tolower($1)=="x-served-by"{print $2}' | tr -d '\r')"
    [ -n "${b}" ] && seen["${b}"]=1
done
if [ "${#seen[@]}" -ge 2 ]; then
    ok "负载均衡生效，命中的后端：${!seen[*]}"
else
    bad "只命中一种后端：${!seen[*]:-无}（检查 nginx upstream 权重与 tomcat 是否在跑）"
fi

# 8. 指标接口
curl -s --max-time 5 "${BASE}/metrics" | grep -q '^app_info' \
    && ok "应用指标 /metrics 可读" || bad "应用指标 /metrics 异常"

echo "---------------------------------------"
if [ "${FAIL}" -eq 0 ]; then
    echo "结果：${PASS} 项全部通过"
    exit 0
else
    echo "结果：${PASS} 通过 / ${FAIL} 失败"
    exit 1
fi
