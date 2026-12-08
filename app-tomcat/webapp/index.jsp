<%@ page contentType="text/html;charset=UTF-8" language="java" pageEncoding="UTF-8" %>
<%@ page import="java.net.InetAddress" %>
<%@ page import="java.text.SimpleDateFormat" %>
<%@ page import="java.util.Date" %>
<%@ page import="java.util.Locale" %>
<%
    // application 作用域：整个 Web 应用共享，重启 Tomcat 归零
    Integer hits = (Integer) application.getAttribute("pageHits");
    if (hits == null) {
        hits = 0;
    }
    hits = hits + 1;
    application.setAttribute("pageHits", hits);

    String host = "unknown";
    try {
        host = InetAddress.getLocalHost().getHostName();
    } catch (Exception ignored) {
    }
    String now = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.CHINA).format(new Date());
    String javaVersion = System.getProperty("java.version");
    String appName = System.getenv("APP_NAME");
    if (appName == null) {
        appName = "tomcat";
    }
%>
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>三层应用 · Tomcat 后端</title>
<!-- 和 Flask 用的是同一份样式，放在 Nginx 的 /static/ 下 -->
<link rel="stylesheet" href="/static/style.css">
</head>
<body>
  <div class="card">
    <h1>三层应用部署演示</h1>
    <span class="tag is-tomcat">后端：Tomcat (JSP)</span>
    <table>
      <tr><th>响应后端</th><td><code><%= appName %></code></td></tr>
      <tr><th>容器主机名</th><td><code><%= host %></code></td></tr>
      <tr><th>服务器时间</th><td><%= now %></td></tr>
      <tr><th>JVM 版本</th><td><code><%= javaVersion %></code></td></tr>
      <tr><th>累计页面访问</th><td><%= hits %></td></tr>
    </table>
    <div class="hint">
      同一套 Nginx 配置把请求轮询到 Flask 和 Tomcat 两个完全不同的运行时，
      说明负载均衡是<strong>应用无关</strong>的 —— 后端用什么语言、什么框架，Nginx 不关心。<br>
      注意：本后端只有页面，没有 <code>/api/*</code> 接口，接口统一由 Flask 提供。
    </div>
    <div class="asset-note" id="asset-note">（等待 app.js 写入）</div>
  </div>
  <script src="/static/app.js"></script>
</body>
</html>
