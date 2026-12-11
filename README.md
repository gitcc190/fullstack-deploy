# fullstack-deploy

一套单机 Docker Compose 的全栈部署演示项目：Nginx 统一入口 + Flask/Tomcat 双后端 + MySQL/Redis 数据层 + Prometheus/Grafana/Alertmanager 监控告警。三网隔离、11 个容器、5 个持久化卷，覆盖从部署、缓存到监控告警的完整链路，可作为学习全栈部署与运维的实战靶场。

## 目录

- [架构](#架构)
- [技术栈](#技术栈)
- [环境与前置条件](#环境与前置条件)
- [从克隆到使用](#从克隆到使用)
- [访问入口与端口表](#访问入口与端口表)
- [日常运维操作](#日常运维操作)
- [监控与告警](#监控与告警)
- [故障演练](#故障演练)
- [排障速查](#排障速查)
- [已知限制](#已知限制)
- [目录结构](#目录结构)

## 架构

用户只访问 Nginx 的 80 端口。Nginx 按权重把页面请求分给 Flask 和 Tomcat，API 请求只走 Flask；Flask 跨 frontend/backend 两张网，作为桥梁读写 MySQL 和 Redis。监控网独立，Prometheus 主动抓取各方指标，告警经 Alertmanager 路由到 webhook 接收端。

```
                      用户浏览器
                          │ HTTP :80
                          ▼
┌─────────────────────────────────────────────────────┐
│ frontend 网                                          │
│   ┌────────┐        ┌────────┐      ┌──────────┐    │
│   │ nginx  │───────▶│ flask  │      │  tomcat  │    │
│   │  :80   │ 2:1    │ :5000  │      │  :8080   │    │
│   └────────┘        └───┬────┘      └──────────┘    │
└─────────────────────────┼─────────────────────────────┘
                          │ 跨网
┌─────────────────────────┼─────────────────────────────┐
│ backend 网              ▼                              │
│   ┌──────────┐      ┌──────────┐                       │
│   │  mysql   │      │  redis   │                       │
│   │  :3306   │      │  :6379   │                       │
│   └──────────┘      └──────────┘                       │
└─────────────────────────────────────────────────────────┘
                          ▲ 抓取指标
┌─────────────────────────────────────────────────────────┐
│ monitoring 网                                           │
│   prometheus ──▶ alertmanager ──▶ alert-receiver(:9999) │
│        │                                                │
│   grafana / node-exporter / mysqld-exporter             │
└─────────────────────────────────────────────────────────┘
```

三网隔离：nginx、tomcat 只在 frontend；mysql、redis 只在 backend；监控组件只在 monitoring。Flask 同时进 frontend 和 backend，Prometheus 同时进三张网（要抓所有目标）。不在同一张网的容器无法互访，这是有意为之的最小权限设计——容器之间靠"同网 + 服务名"（Docker 内置 DNS）通信，不写死 IP。

## 技术栈

- 入口/静态：nginx（加权轮询 2:1、动静分离、故障切换）
- 应用：Python 3.11 + Flask + gunicorn（2 worker）；Tomcat 9 + JDK 11 + JSP
- 数据：MySQL 8.0、Redis（Cache-Aside、写后删缓存、INCR 计数）
- 监控：Prometheus、Grafana、Alertmanager、node-exporter、mysqld-exporter
- 编排：Docker Compose，11 个服务、3 张网络、5 个命名卷

## 环境与前置条件

本项目用 Docker Compose 编排，所有依赖都封装在镜像里，**宿主机只需装 Docker 和 Compose 两样**，不需要单独装 Python、Java、MySQL、Redis、Prometheus。

### 需要安装的两个组件

| 组件 | 最低版本 | 作用 | 验证命令 |
|---|---|---|---|
| Docker Engine | 20.10+ | 运行容器的引擎 | `docker --version` |
| Docker Compose | v2（插件形式） | 按 `compose.yaml` 编排 11 个容器 | `docker compose version` |

注意 Docker 和 Compose 是**两个独立的组件**，装了 Docker 不代表有 Compose。项目的命令统一用新版 `docker compose`（中间是空格），不是老版 `docker-compose`（带横杠）。可以先跑上面的两个验证命令，都能输出版本号才算环境就绪。

### 分平台安装

**Windows / macOS**

装 [Docker Desktop](https://www.docker.com/products/docker-desktop/)，它自带 Docker Engine 和 Compose 插件，一次装齐。Windows 上建议在 WSL2 后端里跑本项目（路径与权限问题最少），装完在 WSL2 终端里验证上面两条命令。

**Linux**

先按 [Docker 官方安装文档](https://docs.docker.com/engine/install/) 装 Docker Engine，再单独装 Compose 插件。多数发行版软件源里都有 Compose v2：

```bash
# Debian / Ubuntu（Kali 同属 Debian 系）
sudo apt update
sudo apt install -y docker.io docker-compose-v2

# RHEL / CentOS / Fedora
sudo dnf install -y docker docker-compose-plugin
```

装完务必用 `docker compose version` 验证——**只装 `docker.io` 而没有 compose 插件**是最常见的缺项，表现为执行 `docker compose up` 时报错（见[排障速查](#排障速查)）。如果软件源里找不到 `docker-compose-v2` 包，按 [Compose 官方安装文档](https://docs.docker.com/compose/install/linux/) 直接下载二进制到 `/usr/local/lib/docker/cli-plugins/` 即可。

### 硬件与端口要求

- 内存：建议 4GB 以上（11 个容器同时跑，Tomcat + Redis 较吃内存）
- 磁盘：约 1GB 可用空间（Tomcat 镜像约 700MB）
- 空闲端口：80、5001、3307、6380、3000、9090、9093、9999（详见[端口表](#访问入口与端口表)）。用 `ss -tlnp | grep -E ':(80|3307|6380|3000|9090|9093|9999)\b'` 提前查占用。

### 网络要求

首次启动要从 Docker Hub 拉取 mysql、redis、nginx、prometheus 等官方镜像。国内网络拉取慢或超时的话，给 Docker 配置镜像加速器（在 `/etc/docker/daemon.json` 里加 `registry-mirrors`，重启 docker 服务）。项目本身是纯本地的，启动后不依赖外网。

### 项目环境与验证平台

本项目在各主流平台都能跑，命令统一用 `docker compose`（v2 插件写法）。已在以下环境验证：

| 平台 | Docker / Compose | 说明 |
|---|---|---|
| Linux（Ubuntu/Debian/Kali） | Docker 28.x + Compose v2 | 主验证环境；Compose 需单独安装，见上文 |
| Windows 11 | Docker Desktop + WSL2 | 在 WSL2 终端里执行命令 |
| macOS | Docker Desktop | 自带 Compose 插件 |

关于操作系统的两点提醒：

- **命令写法**：环境准备里的验证命令(`docker compose version`)必须能输出版本号。若报 `unknown shorthand flag: 'd' in -d`，是没装 Compose 插件，不是系统差异，按上文补装即可。
- **`.env` 配置文件**：从模板复制后要用 `docker compose config` 验证一下能否正常解析；若报 `unexpected character "$" in variable name`，说明 `.env` 里有非 `#` 开头的注释行，把那一行改成 `#` 开头（仓库模板已修正）。

## 从克隆到使用

### 第 1 步：克隆仓库

```bash
git clone https://github.com/gitcc190/fullstack-deploy.git
cd fullstack-deploy
```

### 第 2 步：生成真实配置

`.env` 含真实密码，已被 `.gitignore` 排除、不进仓库。首次使用必须从模板复制一份，并改掉所有 `ChangeMe_*` 占位密码。

```bash
cp .env.example .env
vi .env
```

`.env` 里要配置的项：

| 变量 | 用途 | 备注 |
|---|---|---|
| `MYSQL_ROOT_PASSWORD` | MySQL root 密码 | 部署后不要再用 |
| `MYSQL_DATABASE` / `MYSQL_USER` / `MYSQL_PASSWORD` | 应用库与账号 | Flask 用这个连库 |
| `MYSQL_BACKUP_PASSWORD` | 只读备份账号 | 泄露也只能读 |
| `MYSQL_EXPORTER_PASSWORD` | 监控采集账号 | 只有 PROCESS / REPLICATION CLIENT / SELECT 权限 |
| `REDIS_PASSWORD` | Redis 密码 | 经 `command` 传入，不受 redis.conf 挂载影响 |
| `GRAFANA_ADMIN_USER/PASSWORD` | Grafana 管理员 | 看板已匿名开放，此账号用于改配置 |

端口也可用 `MYSQL_PORT`、`REDIS_PORT` 调整，默认 3307 / 6380。

### 第 3 步：构建并启动

```bash
docker compose up -d --build
```

首次会拉取基础镜像并构建 Flask、Tomcat 两个自有镜像（`fullstack/flask-app:1.0`、`fullstack/tomcat-app:1.0`），需等几分钟。之后不改代码的话，用 `docker compose up -d` 即可，不必每次 `--build`。

### 第 4 步：确认容器状态

```bash
docker compose ps
```

11 个容器都应处于 `Up` 状态，nginx 应显示 `healthy`。若有 `Restarting` 或 `Exit`，先跳到[排障速查](#排障速查)。

MySQL 初始化脚本（`mysql/init/`）**只在数据卷第一次创建时执行**，之后改它不会重新跑。若想重来，需先 `docker compose down -v` 清卷（会删数据，谨慎）。

### 第 5 步：跑冒烟测试验收

```bash
./scripts/smoke_test.sh
```

它验证 8 项核心链路，全过才算部署成功：

1. 首页返回 200（nginx → 静态页面）
2. 就绪探针 `ok=true`（Flask 及依赖健康）
3. 静态资源带 Cache-Control（动静分离）
4. 商品接口查得到数据（nginx → Flask → MySQL 全链路）
5. 第二次查询 `source` 从 mysql 变 redis（缓存真的生效）
6. 写后回源（写库后删缓存，不会显示旧数据）
7. 9 次请求命中两种后端（加权轮询真在分流）
8. `/metrics` 可读（监控数据源正常）

注意第 6 项会往 `items` 表插一条「冒烟测试-时间戳」记录。只读验证用：

```bash
SMOKE_WRITE=0 ./scripts/smoke_test.sh
```

脚本支持测远端：`BASE=http://服务器IP ./scripts/smoke_test.sh`。全通过退出码 0，有失败退出码 1，可直接接 CI。

### 第 6 步：打开页面确认

浏览器访问下面这些地址，看到页面即部署成功（详见[端口表](#访问入口与端口表)）：

- 网站首页 http://127.0.0.1/ —— 动态页面 + 静态资源
- Prometheus http://127.0.0.1:9090 —— 点 `Status > Targets`，4 个目标应全 `UP`
- Grafana http://127.0.0.1:3000 —— 已匿名开放，`General > fullstack-deploy 总览` 看板自动装配好
- Alertmanager http://127.0.0.1:9093 —— 当前告警与静默管理

## 访问入口与端口表

| 端口 | 服务 | 说明 |
|---|---|---|
| 80 | nginx | 唯一对外网站入口 |
| 5001 | flask | 应用直连调试端口（临时映射，生产应删除） |
| 3307 | mysql | 宿主机 3306 被系统 MySQL 占用，故映射 3307 |
| 6380 | redis | 避开宿主机可能存在的 6379 |
| 3000 | grafana | 看板（匿名访问） |
| 9090 | prometheus | 指标查询与告警规则 |
| 9093 | alertmanager | 告警查看与静默 |
| 9999 | alert-receiver | webhook 接收端（仅打印告警） |

node-exporter（9100）、mysqld-exporter（9104）只在内部网络暴露，不映射到宿主机。

注意：`http://服务器IP:5000` 打不开是**设计如此**——Flask 的 5000 端口不对外，入口始终是 nginx 的 80。宿主机映射的是 5001，仅用于调试。

## 日常运维操作

### 一键健康检查

```bash
./scripts/healthcheck.sh
```

三层检查：容器层（是否 Up/healthy）→ 网络层（容器间能否连通）→ 应用层（HTTP 探活与关键接口）。退出码 0 全绿、1 有异常，可直接给 cron 或 Jenkins 用。

### 备份数据库

```bash
./scripts/backup.sh                 # 默认备份到 ./backups，保留 7 天
./scripts/backup.sh /data/backup    # 指定目录
KEEP_DAYS=14 ./scripts/backup.sh    # 改保留天数
```

用只读账号 `backupuser` 导出，在容器内执行、管道到宿主机文件（不落容器内部），并做三道校验：退出码 + 文件非空 + `gzip -t`。只删自己命名规则下的旧文件。恢复用 `mysql` 客户端把 `.sql.gz` 解压导入即可。

### 改配置与改代码的生效方式（重要）

项目里的文件进容器有两条路，生效方式完全不同：

| 类型 | 文件 | 改完怎么做 |
|---|---|---|
| 挂载进容器 | `nginx/conf.d/`、`redis/redis.conf`、`monitoring/*.yml`、`grafana/` 配置与看板、`scripts/` | `docker compose restart <服务名>` 即生效 |
| COPY 进镜像 | `app-flask/app.py`、`app-tomcat/webapp/` | 必须 `docker compose build <服务名> && docker compose up -d <服务名>`，只 restart 没用 |
| 首次初始化 | `mysql/init/` | 只在数据卷首次创建时执行，改了要 `down -v` 重建才生效 |

判断方法：看 compose 里该服务的 `volumes:` 有没有挂载它，或对应 Dockerfile 有没有 `COPY` 它。

### 常用 Compose 命令

```bash
docker compose up -d              # 后台启动
docker compose down               # 停止并删容器（保留数据卷）
docker compose down -v            # 停止并删容器和数据卷（清数据，谨慎）
docker compose restart <服务名>    # 重启单个服务
docker compose build <服务名>      # 重建单个镜像（改代码后用）
docker compose logs -f <服务名>    # 跟踪某服务日志
docker compose ps                 # 看容器状态
```

## 监控与告警

- Prometheus 抓取 4 个目标：自身、node-exporter、mysqld-exporter、Flask `/metrics`
- 应用指标：页面 QPS、缓存命中率、命中/未命中速率，均由 Redis 计数器（`page:views`、`cache:hit`、`cache:miss`）经 `rate()` 计算
- 告警规则：`InstanceDown`（抓不到目标，critical）、`AppDependencyDown`（应用连不上 MySQL/Redis，warning）、`DiskWillFull` 等
- 告警链路：Prometheus 用 `alerts.yml` 判定 firing → 推送 Alertmanager → 按 `group_wait`/`group_interval`/`repeat_interval` 分组去重 → webhook 发给 9999 接收端打印

三个指标的关系：

| 字段 | 算法 | 回看窗口 | 回答什么问题 |
|---|---|---|---|
| 页面 QPS | `rate(page_views)` | 1 分钟 | 现在有多大访问压力 |
| 缓存命中率 | `hit/(hit+miss)×100` | 5 分钟 | 缓存挡住数据库的效果好不好 |
| 命中/未命中速率 | `rate(hit)` 与 `rate(miss)` | 2 分钟 | 两条原始曲线的走势 |

三者窗口不同、统计的动作也不同（QPS 统计页面访问，命中/未命中统计 `/api/items` 查缓存），数字对不上是正常的。

改告警接收渠道（邮件、钉钉等）：主开关在 `monitoring/alertmanager.yml` 的 `receivers`，不在 `webhook_receiver.py`。邮件改 `email_configs` 即可；钉钉/飞书无原生支持，需加格式转换适配器。

## 故障演练

用停容器的方式验证监控告警是否真的生效，做完 `docker compose up -d` 恢复：

- 停后端：`docker compose stop flask tomcat` —— 看 `InstanceDown` 与页面降级
- 停 Redis：`docker compose stop redis` —— 看 `AppDependencyDown{dependency="redis"}` 与接口 503
- 停 MySQL：`docker compose stop mysql` —— 看 `AppDependencyDown{dependency="mysql"}` 与数据不可用

告警从 firing 到 resolved 的完整过程可在 9093 页面观察，日志在 `docker logs fs-alert-receiver`。

## 排障速查

| 现象 | 排查方向 |
|---|---|
| clone 时提示 `Invalid username or token` | 先确认仓库名是 `fullstack-deploy`（不是 `fullstack`）。仓库是公开的，正确地址无需账号密码；GitHub 已禁用账号密码认证，私有仓库要用 PAT 或 SSH key |
| `unknown shorthand flag: 'd' in -d` | `docker` 没识别 `compose` 子命令，即没装 Compose 插件。用 `docker compose version` 验证，按[分平台安装](#分平台安装)补装；临时可用老版 `docker-compose -f compose.yaml up -d` |
| 装 Compose 时连不上 github.com | 国内网络常见。优先用软件源 `apt install docker-compose-v2`；源里没有再试镜像站，或从能联网的机器下载二进制传过去 |
| 容器 `Restarting` | `docker compose logs <服务名>` 看日志，常见是配置文件语法错、缩进错、路径挂错 |
| `undefined volume xxx` | compose 顶层 `volumes:` 缺声明，补上命名卷 |
| nginx `expecting "}"` / `location directive not allowed here` | `nginx/conf.d/app.conf` 语法错，重点查括号与 location 位置 |
| `promtool` 报 `unexpected` | 直接跑 promtool 会被镜像 ENTRYPOINT 拦截，要加 `--entrypoint promtool` |
| 挂载文件报 `not a directory` | 宿主机路径被 Docker 误建成目录，删掉目录重新写文件 |
| 9093 页面空的 | 当前没有 firing 告警（正常空闲态）；手动推一条测试告警可验证链路 |
| Grafana 面板无数据 | 选对时间范围、先制造流量（刷几次首页），指标是访问时才产生的 |
| 日志时间差 8 小时 | 容器缺 `/etc/localtime` 挂载，检查 compose 的 `volumes:` |

验证告警规则语法：

```bash
docker run --rm -v "$PWD/monitoring/alerts.yml:/tmp/alerts.yml:ro" \
  --entrypoint promtool prom/prometheus:latest check rules /tmp/alerts.yml
```

## 已知限制

本项目是单机教学/演示环境，不是生产架构：

- **单点**：nginx、MySQL、Redis、Prometheus 都只有一个实例，挂了即中断。消除 nginx 单点需前置 LVS/云 SLB（多 nginx 同时分流）或多 nginx + keepalived（主备 VIP 漂移，要求两台同网段主机跑 VRRP）
- **无 HTTPS**：全部明文 HTTP
- **Grafana 匿名访问**：未强制登录，不适合暴露到公网
- **webhook 仅打印**：alert-receiver 把告警格式化输出日志，不真实发邮件/钉钉；换渠道改 `alertmanager.yml` 的 `receivers`（邮件原生支持；钉钉/飞书需加格式转换适配器）
- **Tomcat 计数非无状态**：`index.jsp` 的 `pageHits` 存在进程内存，多副本时各算各的；Flask 的状态则全部外置到 Redis/MySQL，可安全加副本
- **`.env` 含真实密码**：不提交仓库，部署时自行生成

## 目录结构

```
fullstack-deploy/
├── compose.yaml             # 11 服务、3 网络、5 卷
├── .env.example             # 配置模板（.env 不入库）
├── app-flask/               # Flask 应用，代码 COPY 进镜像
│   ├── Dockerfile
│   ├── app.py
│   └── requirements.txt
├── app-tomcat/              # Tomcat 应用，JSP 打 WAR 进镜像
│   ├── Dockerfile
│   └── webapp/              # WEB-INF/web.xml + index.jsp
├── nginx/                   # 反代配置与静态资源
│   ├── conf.d/app.conf
│   └── static/
├── mysql/init/              # 首次初始化：建表与最小权限账号
├── redis/redis.conf         # Redis 配置
├── monitoring/              # Prometheus/Grafana/Alertmanager 配置与看板
│   ├── prometheus.yml
│   ├── alerts.yml
│   ├── alertmanager.yml
│   └── grafana/
└── scripts/                 # 运维脚本
    ├── backup.sh            # 只读账号备份，保留 7 天
    ├── healthcheck.sh       # 容器/网络/HTTP 三层检查
    ├── smoke_test.sh        # 8 项功能冒烟测试
    └── webhook_receiver.py  # 告警 webhook 接收端（仅打印）
```

## License

MIT License，见 [LICENSE](LICENSE)。
