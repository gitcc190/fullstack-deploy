# ============================================================
# Flask 后端镜像
# 多阶段构建：编译/安装依赖在 builder 里做，最终镜像只带运行产物
# 最终镜像不用 root 跑应用
# ============================================================

# ---------- 阶段 1：装依赖 ----------
FROM python:3.11-slim AS builder

WORKDIR /build
COPY requirements.txt .

# --prefix 把包装到 /install，方便下一步整体拷走
# --no-cache-dir 不留 pip 缓存，层更小
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

# ---------- 阶段 2：运行 ----------
FROM python:3.11-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

# 应用不以 root 运行：镜像被攻破时，攻击者拿到的只是一个普通用户
RUN groupadd -r app && useradd -r -g app -d /app -s /sbin/nologin app

# 从 builder 拷已装好的包，不拷 pip 缓存和编译器
COPY --from=builder /install /usr/local

WORKDIR /app
COPY app.py .

USER app
EXPOSE 5000

# gunicorn 用 2 个 worker：一个卡在 IO 上时另一个还能接请求
CMD ["gunicorn", "--workers", "2", "--bind", "0.0.0.0:5000", "--access-logfile", "-", "--error-logfile", "-", "app:app"]
