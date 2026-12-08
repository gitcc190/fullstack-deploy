# ============================================================
# Tomcat 后端镜像
# 关键点：不用 Maven，用 JDK 自带的 jar 命令打 WAR
#   Maven 只是为了管理依赖和生命周期，这个 WAR 只有一个 JSP 和一个 web.xml，
#   没有任何第三方 jar 依赖，直接用 jar 打包就够了。
#   少装一个 Maven，构建快几十秒，镜像也不用带构建工具链。
# ============================================================

# ---------- 阶段 1：打 WAR ----------
FROM tomcat:9-jdk11 AS builder

WORKDIR /build
COPY webapp/ ./webapp/

# jar cf 打出来的包本身就是 zip 结构，Tomcat 认这个格式
# -C 指定根目录，保证 index.jsp 在包的最外层，而不是 webapp/index.jsp
RUN jar cf /build/ROOT.war -C webapp . \
    && echo "--- WAR 内容 ---" \
    && jar tf /build/ROOT.war

# ---------- 阶段 2：运行 ----------
FROM tomcat:9-jdk11

# 删掉官方镜像自带的示例应用（docs / examples / manager / host-manager）
# 这些不只是占空间，manager 和 host-manager 还是常见的攻击入口
RUN rm -rf /usr/local/tomcat/webapps/*

COPY --from=builder /build/ROOT.war /usr/local/tomcat/webapps/ROOT.war

ENV LANG=C.UTF-8 \
    TZ=Asia/Shanghai

# JVM 参数由 compose 传入（-Xms128m -Xmx256m），避免容器内存超限被 OOM Kill
EXPOSE 8080

# 官方镜像自带 catalina.sh run，这里不用覆盖 CMD
