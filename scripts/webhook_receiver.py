#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
webhook_receiver.py —— 告警接收端（演示用）

Alertmanager 把告警 POST 到这里，本脚本把内容打印到终端，
用于验证"告警链路真的通了"，不需要接钉钉/企业微信。

用法：
    python3 scripts/webhook_receiver.py            # 默认监听 0.0.0.0:9999
    python3 scripts/webhook_receiver.py 8888       # 换端口

配合 Alertmanager 配置（compose 里同名服务，直接写服务名）：
    receivers:
      - name: webhook
        webhook_configs:
          - url: "http://alert-receiver:9999/alerts"

生产上这个角色通常由钉钉机器人、企业微信应用、PagerDuty 承担。
"""

import json
import sys
from datetime import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

LISTEN_HOST = "0.0.0.0"
LISTEN_PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 9999


class AlertHandler(BaseHTTPRequestHandler):
    """接收 Alertmanager 的 POST，格式化打印"""

    def do_POST(self):  # noqa: N802  标准库要求这个命名
        length = int(self.headers.get("Content-Length", 0) or 0)
        raw = self.rfile.read(length)
        now = datetime.now().strftime("%Y-%m-%d %H:%M:%S")

        try:
            payload = json.loads(raw.decode("utf-8"))
        except (json.JSONDecodeError, UnicodeDecodeError):
            print("\n[%s] 收到非 JSON 内容：%r" % (now, raw[:200]))
            self._reply(400, "bad json")
            return

        alerts = payload.get("alerts", [])
        status = payload.get("status", "unknown")
        print("\n" + "=" * 66)
        print("[%s] 收到告警批次  status=%s  共 %d 条" % (now, status, len(alerts)))
        print("=" * 66)

        for item in alerts:
            labels = item.get("labels", {})
            annotations = item.get("annotations", {})
            print("  告警名   : %s" % labels.get("alertname", "-"))
            print("  状态     : %s" % item.get("status", "-"))
            print("  级别     : %s" % labels.get("severity", "-"))
            print("  实例     : %s" % labels.get("instance", "-"))
            print("  摘要     : %s" % annotations.get("summary", "-"))
            print("  开始时间 : %s" % item.get("startsAt", "-"))
            print("  结束时间 : %s" % (item.get("endsAt") or "（未恢复）"))
            print("  " + "-" * 62)

        self._reply(200, "ok")

    def do_GET(self):  # noqa: N802
        """浏览器打开就能确认接收端活着"""
        body = "webhook receiver is running. POST /alerts from Alertmanager.\n"
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.end_headers()
        self.wfile.write(body.encode("utf-8"))

    def _reply(self, code, text):
        self.send_response(code)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.end_headers()
        self.wfile.write(text.encode("utf-8"))

    def log_message(self, fmt, *args):
        """关掉默认的每请求一行日志，我们自己打得更清楚"""
        return


if __name__ == "__main__":
    server = HTTPServer((LISTEN_HOST, LISTEN_PORT), AlertHandler)
    print("告警接收端已启动：http://%s:%d/alerts" % (LISTEN_HOST, LISTEN_PORT))
    print("按 Ctrl+C 退出")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n已停止")
        server.server_close()
