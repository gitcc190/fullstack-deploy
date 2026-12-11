# fullstack-deploy

一套单机 Docker Compose 的全栈部署演示项目：Nginx 统一入口 + Flask/Tomcat 双后端 + MySQL/Redis 数据层 + Prometheus/Grafana/Alertmanager 监控告警。三网隔离、11 个容器、5 个持久化卷，覆盖从部署、缓存到监控告警的完整链路。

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

三网隔离：nginx、tomcat 只在 frontend；mysql、redis 只在 backend；监控组件只在 monitoring。Flask 同时进 frontend 和 backend，Prometheus 同时进三张网（要抓所有目标）。不在同一张网的容器无法互访，这是有意为之的最小权限设计。

## 技术栈

- 入口/静态：nginx（加权轮询、动静分离、故障切换）
- 应用：Python 3.11 + Flask + gunicorn（2 worker）；Tomcat 9 + JDK 11 + JSP
- 数据：MySQL 8.0、Redis（Cache-Aside、写后删缓存、INCR 计数）
- 监控：Prometheus、Grafana、Alertmanager、node-exporter、mysqld-exporter
- 编排：Docker Compose，11 个服务、3 张网络、5 个命名卷

## 快速开始

前置条件：Docker 20+ 与 Docker Compose v2，本机空闲 80/3307/6380 等端口。

```bash
# 1. 生成真实配置（.env 已被 gitignore，密码不进仓库）
cp .env.example .env
# 编辑 .env，把 ChangeMe_* 全部换成自己的密码

# 2. 构建并启动全部 11 个容器
docker compose up -d --build

# 3. 确认所有容器 Up
docker compose ps

# 4. 跑冒烟测试，验证核心链路（8 项全过才算部署成功）
./scripts/smoke_test.sh
# 不想往 items 表写测试数据：SMOKE_WRITE=0 ./scripts/smoke_test.sh
```

访问入口：

- 网站首页：http://127.0.0.1/
- Prometheus：http://127.0.0.1:9090
- Grafana：http://127.0.0.1:3000
- Alertmanager：http://127.0.0.1:9093

## 端口表

| 端口 | 服务 | 说明 |
|---|---|---|
| 80 | nginx | 唯一对外网站入口 |
| 5001 | flask | 应用直连调试端口（Day2 临时映射，生产应删除） |
| 3307 | mysql | 宿主机 3306 被系统 MySQL 占用，故映射 3307 |
| 6380 | redis | 避开宿主机可能存在的 6379 |
| 9090 | prometheus | 指标查询与告警规则 |
| 3000 | grafana | 看板 |
| 9093 | alertmanager | 告警查看与静默 |
| 9999 | alert-receiver | webhook 接收端（仅打印告警） |

node-exporter（9100）、mysqld-exporter（9104）只在内部网络暴露，不映射到宿主机。

## 监控与告警

- Prometheus 抓取 4 个目标：自身、node-exporter、mysqld-exporter、Flask /metrics
- 应用指标：页面 QPS、缓存命中率、命中/未命中速率，均由 Redis 计数器经 rate() 计算
- 告警规则：InstanceDown（抓不到目标）、AppDependencyDown（应用连不上 MySQL/Redis）、DiskWillFull 等
- 告警链路：Prometheus 判定 firing → 推送 Alertmanager → 按 group_wait/group_interval/repeat_interval 分组 → webhook 发给 9999 接收端

常用排障命令：

```bash
docker compose logs -f <服务名>
docker compose exec prometheus promtool check rules /etc/prometheus/alerts.yml
curl http://127.0.0.1:5001/metrics
```

## 已知限制

本项目是单机教学/演示环境，不是生产架构：

- **单点**：nginx、MySQL、Redis、Prometheus 都只有一个实例，挂了即中断。消除 nginx 单点需前置 LVS/云 SLB 或多 nginx + keepalived（后者要求两台同网段主机跑 VRRP）
- **无 HTTPS**：全部明文 HTTP
- **Grafana 匿名访问**：未强制登录，不适合暴露到公网
- **webhook 仅打印**：alert-receiver 把告警格式化输出日志，不真实发邮件/钉钉；换渠道要改 alertmanager.yml 的 receivers 或加格式转换适配器
- **Tomcat 计数非无状态**：index.jsp 的 pageHits 存在进程内存，多副本时各算各的，页面数字会不一致；Flask 的状态则全部外置到 Redis/MySQL，可安全加副本
- **.env 含真实密码**：不提交仓库，部署时自行生成

## 目录结构

```
fullstack-deploy/
├── compose.yaml             # 11 服务、3 网络、5 卷
├── .env.example             # 配置模板（.env 不入库）
├── app-flask/               # Flask 应用，代码 COPY 进镜像
├── app-tomcat/              # Tomcat 应用，JSP 打 WAR 进镜像
├── nginx/                   # 反代配置与静态资源
├── mysql/init/              # 首次初始化：建表与最小权限账号
├── redis/                   # Redis 配置
├── monitoring/              # Prometheus/Grafana/Alertmanager 配置与看板
└── scripts/                 # 备份、健康检查、冒烟测试、webhook 接收
```
