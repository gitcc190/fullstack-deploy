# ============================================================
# 01-schema.sql —— 建表与初始化数据
# 放在 /docker-entrypoint-initdb.d/ 下，容器第一次启动（数据目录为空）时
# 由 MySQL 官方镜像的 entrypoint 以 root 身份自动执行
# 注意：只在数据目录为空时执行一次，之后改这个文件不会重新生效
# ============================================================

# ------------------------------------------------------------
# 这行不能省，也不能挪到后面。
#
# 官方镜像的 entrypoint 调 mysql 客户端时没带 --default-character-set，
# 而客户端是根据操作系统 locale 猜字符集的。容器里 locale 是 C/POSIX，
# 于是 character_set_client 被设成 latin1。
#
# 结果：本文件里的中文是 UTF-8 字节，客户端却按 latin1 解读，
# 再转成 utf8mb4 存进库 —— 每个汉字被编码两次。
# "机" 正常是 E69CBA 三个字节，双重编码后变成 C3A6C593C2BA 六个字节。
#
# 表面现象：表和字段都是 utf8mb4，读出来却是 "æœºæ¢°é”®ç›˜"。
# 这种数据一旦写进去就洗不回来了，只能重建。
# ------------------------------------------------------------
SET NAMES utf8mb4;

CREATE DATABASE IF NOT EXISTS appdb
  DEFAULT CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;

USE appdb;

DROP TABLE IF EXISTS items;

CREATE TABLE items (
  id         INT UNSIGNED NOT NULL AUTO_INCREMENT COMMENT '主键',
  name       VARCHAR(64)  NOT NULL                COMMENT '商品名',
  category   VARCHAR(32)  NOT NULL                COMMENT '分类',
  price      DECIMAL(10,2) NOT NULL               COMMENT '单价',
  stock      INT          NOT NULL DEFAULT 0      COMMENT '库存',
  created_at DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_category (category)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
  COMMENT='演示用商品表';

INSERT INTO items (name, category, price, stock) VALUES
  ('机械键盘',   '外设',  399.00, 120),
  ('无线鼠标',   '外设',  129.00, 340),
  ('27寸显示器', '显示', 1599.00,  45),
  ('Type-C 扩展坞', '配件', 259.00,  88),
  ('降噪耳机',   '音频',  899.00,  60),
  ('笔记本支架', '配件',   89.00, 210),
  ('移动固态硬盘', '存储', 649.00,  75),
  ('USB 分线器', '配件',   45.00, 500);

# 中文能否正确写入，是 utf8mb4 是否生效的直接证据
SELECT id, name, category, price, stock FROM items;
