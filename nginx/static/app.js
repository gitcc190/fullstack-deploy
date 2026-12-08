/* ============================================================
 * app.js —— 页面上的小脚本
 *
 * 存在的意义不是"做功能"，而是证明一件事：
 *   浏览器拿到的 JS 是从 Nginx 直接读磁盘的，没有经过 Flask / Tomcat。
 * 打开开发者工具的 Network 面板，看 style.css 和 app.js 的
 * "Remote Address"，应该是 Nginx 的地址，而不是后端容器的地址。
 * ============================================================ */

(function () {
    "use strict";

    // 页面加载时刻，用来对比浏览器缓存有没有生效
    var loadedAt = new Date();

    function pad(n) {
        return n < 10 ? "0" + n : String(n);
    }

    function format(d) {
        return d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate()) +
            " " + pad(d.getHours()) + ":" + pad(d.getMinutes()) + ":" + pad(d.getSeconds());
    }

    function init() {
        var el = document.getElementById("asset-note");
        if (!el) {
            return;
        }
        // 这段文字由浏览器执行 JS 后写入；如果页面源码里看不到这句话，
        // 但页面上能看到，就说明 app.js 确实被加载并执行了
        el.textContent = "静态资源由 Nginx 直接返回（style.css / app.js），后端未参与；" +
            "本页渲染于 " + format(loadedAt);
    }

    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", init);
    } else {
        init();
    }
})();
