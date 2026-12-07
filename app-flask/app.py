#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
app.py —— 三层应用里的 Flask 后端

对外接口：
  GET  /             HTML 页面（负载均衡演示：页面上直接显示是哪个后端响应的）
  GET  /healthz      存活探针，只证明进程活着，不碰数据库（给容器 healthcheck 用）
  GET  /api/health   就绪探针，检查 MySQL 与 Redis，依赖不健康时返回 503
  GET  /api/items    商品列表，先读 Redis 缓存，未命中再查 MySQL
  POST /api/items    新增商品，写库成功后主动删缓存（Cache-Aside）
  GET  /api/stats    访问计数与缓存命中率（计数存在 Redis，多 worker 也准）
  GET  /metrics      Prometheus 文本格式指标，供 Prometheus 抓取

设计说明：
  1. healthz 和 api/health 分开，是为了避免"数据库没起来 -> 应用不健康 ->
     nginx 永远不启动 -> 想排查也进不去"这种启动死锁。
  2. 缓存命中率、访问次数都放 Redis，而不是进程内变量。gunicorn 起了 2 个
     worker，进程内变量会各算各的，数字永远对不上。
  3. 所有外部依赖失败都返回 503 + 可读原因，不返回 500。
     503 表示"依赖没准备好"，500 表示"我的代码有 bug"，两者的排查方向完全不同。
"""

import os
import socket
import time
from datetime import datetime

import pymysql
import redis
from flask import Flask, Response, jsonify, request

# ---------- 配置：全部从环境变量来，代码里不写死任何密码 ----------
APP_NAME = os.environ.get("APP_NAME", "flask")
DB_HOST = os.environ.get("DB_HOST", "mysql")
DB_PORT = int(os.environ.get("DB_PORT", "3306"))
DB_NAME = os.environ.get("DB_NAME", "appdb")
DB_USER = os.environ.get("DB_USER", "appuser")
DB_PASSWORD = os.environ.get("DB_PASSWORD", "")

REDIS_HOST = os.environ.get("REDIS_HOST", "redis")
REDIS_PORT = int(os.environ.get("REDIS_PORT", "6379"))
REDIS_PASSWORD = os.environ.get("REDIS_PASSWORD", "")

CACHE_KEY = "items:list"
CACHE_TTL = int(os.environ.get("CACHE_TTL", "60"))

HOSTNAME = socket.gethostname()
START_TIME = time.time()

app = Flask(__name__)


# ------------------------------------------------------------------
# 连接工厂：每次用时新建，失败抛异常由调用方处理
# 这个规模的应用不需要连接池，保持代码简单
# ------------------------------------------------------------------
def get_db():
    return pymysql.connect(
        host=DB_HOST,
        port=DB_PORT,
        user=DB_USER,
        password=DB_PASSWORD,
        database=DB_NAME,
        charset="utf8mb4",
        connect_timeout=3,
        read_timeout=5,
        cursorclass=pymysql.cursors.DictCursor,
        autocommit=True,
    )


def get_redis():
    return redis.Redis(
        host=REDIS_HOST,
        port=REDIS_PORT,
        password=REDIS_PASSWORD or None,
        socket_timeout=2,
        socket_connect_timeout=2,
        decode_responses=True,
    )


# ------------------------------------------------------------------
# 全局响应头：让"这一跳是谁处理的"直接可见
# curl -I 就能看出负载均衡打到了哪个后端
# ------------------------------------------------------------------
@app.after_request
def add_backend_header(resp):
    resp.headers["X-Backend"] = APP_NAME
    resp.headers["X-Backend-Host"] = HOSTNAME
    return resp


# ------------------------------------------------------------------
# 存活探针
# ------------------------------------------------------------------
@app.get("/healthz")
def healthz():
    return Response("ok\n", mimetype="text/plain")


# ------------------------------------------------------------------
# 就绪探针
# ------------------------------------------------------------------
@app.get("/api/health")
def api_health():
    result = {"app": APP_NAME, "host": HOSTNAME, "ok": True, "deps": {}}

    try:
        conn = get_db()
        with conn.cursor() as cur:
            cur.execute("SELECT 1 AS one")
            cur.fetchone()
        conn.close()
        result["deps"]["mysql"] = "up"
    except Exception as exc:
        result["deps"]["mysql"] = "down: %s" % exc
        result["ok"] = False

    try:
        get_redis().ping()
        result["deps"]["redis"] = "up"
    except Exception as exc:
        result["deps"]["redis"] = "down: %s" % exc
        result["ok"] = False

    return jsonify(result), (200 if result["ok"] else 503)


# ------------------------------------------------------------------
# 商品列表：缓存优先
# ------------------------------------------------------------------
@app.get("/api/items")
def api_items():
    started = time.time()
    source = "mysql"
    rows = []

    r = None
    try:
        r = get_redis()
    except Exception:
        r = None  # Redis 不可用时降级为直连数据库，不影响主流程

    if r is not None:
        try:
            cached = r.get(CACHE_KEY)
            if cached:
                source = "redis"
                r.incr("cache:hit")
                import json

                rows = json.loads(cached)
                elapsed = round((time.time() - started) * 1000, 2)
                return jsonify(
                    {
                        "app": APP_NAME,
                        "host": HOSTNAME,
                        "source": source,
                        "count": len(rows),
                        "elapsed_ms": elapsed,
                        "items": rows,
                    }
                )
            r.incr("cache:miss")
        except Exception:
            r = None

    try:
        conn = get_db()
        with conn.cursor() as cur:
            cur.execute(
                "SELECT id, name, category, price, stock, created_at "
                "FROM items ORDER BY id"
            )
            rows = cur.fetchall()
        conn.close()
    except Exception as exc:
        return (
            jsonify({"app": APP_NAME, "error": "数据库不可用", "detail": str(exc)}),
            503,
        )

    # 序列化：datetime 和 Decimal 不能直接 json 化
    for row in rows:
        row["price"] = float(row["price"])
        if isinstance(row.get("created_at"), datetime):
            row["created_at"] = row["created_at"].strftime("%Y-%m-%d %H:%M:%S")

    if r is not None:
        try:
            import json

            r.setex(CACHE_KEY, CACHE_TTL, json.dumps(rows, ensure_ascii=False))
        except Exception:
            pass

    elapsed = round((time.time() - started) * 1000, 2)
    return jsonify(
        {
            "app": APP_NAME,
            "host": HOSTNAME,
            "source": source,
            "count": len(rows),
            "elapsed_ms": elapsed,
            "items": rows,
        }
    )


# ------------------------------------------------------------------
# 新增商品：写入 MySQL 之后主动删缓存
#
# 为什么是"删缓存"而不是"更新缓存"：
#   更新缓存要自己把新数据拼成和读取时一模一样的 JSON，
#   字段顺序、时间格式、Decimal 转 float 任何一处不一致，
#   缓存里就会留下一份结构不同的脏数据。
#   删掉更简单 —— 下一次读会自然回源重建，代价只是一次 miss。
#   这就是常说的 Cache-Aside（旁路缓存）。
#
# 为什么写库和删缓存不加事务/延迟双删：
#   这个项目是一台机器上的演示，没有主从延迟。
#   生产上如果库里是主从结构，删完缓存主从还没同步完，
#   读请求会把旧数据重新灌回缓存 —— 那才需要延迟双删或订阅 binlog。
# ------------------------------------------------------------------
@app.post("/api/items")
def api_create_item():
    payload = request.get_json(silent=True) or {}

    name = str(payload.get("name", "")).strip()
    if not name:
        return jsonify({"error": "name 不能为空"}), 400
    if len(name) > 64:
        return jsonify({"error": "name 超过 64 字符"}), 400

    try:
        price = float(payload.get("price", 0))
        stock = int(payload.get("stock", 0))
    except (TypeError, ValueError):
        return jsonify({"error": "price / stock 必须是数字"}), 400

    if price < 0 or stock < 0:
        return jsonify({"error": "price / stock 不能为负数"}), 400

    category = str(payload.get("category") or "未分类").strip()[:32]

    try:
        conn = get_db()
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO items (name, category, price, stock) "
                "VALUES (%s, %s, %s, %s)",
                (name, category, price, stock),
            )
            new_id = cur.lastrowid
        conn.close()
    except Exception as exc:
        # 写失败是依赖问题（连不上库 / 表不存在），不是参数问题，所以给 503
        return (
            jsonify({"app": APP_NAME, "error": "写入数据库失败", "detail": str(exc)}),
            503,
        )

    cache_dropped = False
    cache_error = ""
    try:
        cache_dropped = bool(get_redis().delete(CACHE_KEY))
    except Exception as exc:
        # 缓存删不掉不影响数据正确性，只是下一次读会拿到旧列表直到 TTL 到期
        cache_error = str(exc)

    body = {
        "app": APP_NAME,
        "host": HOSTNAME,
        "id": new_id,
        "name": name,
        "category": category,
        "price": price,
        "stock": stock,
        "cache_dropped": cache_dropped,
    }
    if cache_error:
        body["cache_error"] = cache_error
    return jsonify(body), 201


# ------------------------------------------------------------------
# 统计：访问量、缓存命中率
# ------------------------------------------------------------------
@app.get("/api/stats")
def api_stats():
    stats = {"app": APP_NAME, "host": HOSTNAME}
    try:
        r = get_redis()
        hits = int(r.get("cache:hit") or 0)
        miss = int(r.get("cache:miss") or 0)
        views = int(r.get("page:views") or 0)
        total = hits + miss
        stats.update(
            {
                "page_views": views,
                "cache_hit": hits,
                "cache_miss": miss,
                "cache_hit_rate": round(hits / total * 100, 1) if total else 0.0,
                "uptime_seconds": int(time.time() - START_TIME),
            }
        )
    except Exception as exc:
        stats["error"] = "Redis 不可用: %s" % exc
        return jsonify(stats), 503
    return jsonify(stats)


# ------------------------------------------------------------------
# 页面：给浏览器看，给负载均衡演示用
# ------------------------------------------------------------------
@app.get("/")
def index():
    views = 0
    try:
        r = get_redis()
        views = r.incr("page:views")
    except Exception:
        views = -1  # -1 表示 Redis 没连上，页面上显示"-"

    html = """<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>三层应用 · Flask 后端</title>
<!-- 样式不自己写，统一从 Nginx 的 /static/ 取，两个后端共用一份 -->
<link rel="stylesheet" href="/static/style.css">
</head>
<body>
  <div class="card">
    <h1>三层应用部署演示</h1>
    <span class="tag">后端：Flask</span>
    <table>
      <tr><th>响应后端</th><td><code>{app}</code></td></tr>
      <tr><th>容器主机名</th><td><code>{host}</code></td></tr>
      <tr><th>服务器时间</th><td>{now}</td></tr>
      <tr><th>累计页面访问</th><td>{views}</td></tr>
    </table>
    <div class="hint">
      连续刷新本页，如果页面上的「响应后端」在 <code>flask</code> 和 <code>tomcat</code>
      之间切换，说明 Nginx 的 upstream 负载均衡生效了。<br>
      接口：<code>/api/health</code>、<code>/api/items</code>、<code>/api/stats</code>、<code>/metrics</code>
    </div>
    <div class="asset-note" id="asset-note">（等待 app.js 写入）</div>
  </div>
  <script src="/static/app.js"></script>
</body>
</html>""".format(
        app=APP_NAME,
        host=HOSTNAME,
        now=datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
        views=views if views >= 0 else "（Redis 未连接）",
    )
    return Response(html, mimetype="text/html")


# ------------------------------------------------------------------
# Prometheus 指标
# 手写文本格式，不引 prometheus_client：少一个依赖，格式也更直观
# ------------------------------------------------------------------
@app.get("/metrics")
def metrics():
    hits = miss = views = 0
    redis_up = 1
    try:
        r = get_redis()
        hits = int(r.get("cache:hit") or 0)
        miss = int(r.get("cache:miss") or 0)
        views = int(r.get("page:views") or 0)
    except Exception:
        redis_up = 0

    db_up = 1
    try:
        conn = get_db()
        conn.close()
    except Exception:
        db_up = 0

    lines = [
        "# HELP app_info 应用标识，恒为 1",
        "# TYPE app_info gauge",
        'app_info{app="%s",host="%s"} 1' % (APP_NAME, HOSTNAME),
        "# HELP app_uptime_seconds 进程启动至今的秒数",
        "# TYPE app_uptime_seconds gauge",
        "app_uptime_seconds %d" % int(time.time() - START_TIME),
        "# HELP app_page_views_total 页面访问累计次数",
        "# TYPE app_page_views_total counter",
        "app_page_views_total %d" % views,
        "# HELP app_cache_hit_total 缓存命中累计次数",
        "# TYPE app_cache_hit_total counter",
        "app_cache_hit_total %d" % hits,
        "# HELP app_cache_miss_total 缓存未命中累计次数",
        "# TYPE app_cache_miss_total counter",
        "app_cache_miss_total %d" % miss,
        "# HELP app_dependency_up 依赖是否可用 1=可用 0=不可用",
        "# TYPE app_dependency_up gauge",
        'app_dependency_up{dependency="mysql"} %d' % db_up,
        'app_dependency_up{dependency="redis"} %d' % redis_up,
    ]
    return Response("\n".join(lines) + "\n", mimetype="text/plain; version=0.0.4")


if __name__ == "__main__":
    # 本地调试用；容器里由 gunicorn 启动
    app.run(host="0.0.0.0", port=5000, debug=False)
