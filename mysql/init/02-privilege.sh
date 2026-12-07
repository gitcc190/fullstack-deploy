#!/bin/bash
# ============================================================
# 02-privilege.sh —— 收紧账号权限
#
# 官方镜像用 MYSQL_USER 建的账号会拿到 MYSQL_DATABASE 上的 ALL PRIVILEGES，
# 包括 DROP / ALTER。应用只需要增删改查，所以这里收回来。
#
# 为什么单独建一个 backupuser：
#   备份只需要读。同机备份脚本如果拿应用账号去跑，应用账号一旦泄露，
#   攻击者顺手就能把库删了。读写分离到账号级别。
#
# 这个脚本由 MySQL 镜像的 entrypoint 以 root 执行，
# 环境变量 MYSQL_* 在容器里都是可用的。
# ============================================================
set -euo pipefail

: "${MYSQL_ROOT_PASSWORD:?缺少 MYSQL_ROOT_PASSWORD}"
: "${MYSQL_USER:?缺少 MYSQL_USER}"
: "${MYSQL_PASSWORD:?缺少 MYSQL_PASSWORD}"
: "${MYSQL_DATABASE:?缺少 MYSQL_DATABASE}"
BACKUP_PASSWORD="${MYSQL_BACKUP_PASSWORD:-Backup_Readonly_2026}"
EXPORTER_PASSWORD="${MYSQL_EXPORTER_PASSWORD:-Exporter_Pass_2026}"

echo "[init] 收紧 ${MYSQL_USER} 的权限，并创建只读备份账号与监控采集账号"

mysql --protocol=socket -uroot -p"${MYSQL_ROOT_PASSWORD}" <<SQL
-- 应用账号改用 mysql_native_password：
-- MySQL 8 默认的 caching_sha2_password 要求客户端装了 cryptography 才能握手，
-- 这里换成老插件，PyMySQL 不需要额外依赖就能连。
ALTER USER '${MYSQL_USER}'@'%' IDENTIFIED WITH mysql_native_password BY '${MYSQL_PASSWORD}';

-- 先收回官方镜像给的 ALL PRIVILEGES，再按需授予
REVOKE ALL PRIVILEGES, GRANT OPTION FROM '${MYSQL_USER}'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE ON \`${MYSQL_DATABASE}\`.* TO '${MYSQL_USER}'@'%';

-- 只读备份账号：能读、能加读锁、能看视图定义，不能改数据
CREATE USER IF NOT EXISTS 'backupuser'@'%' IDENTIFIED WITH mysql_native_password BY '${BACKUP_PASSWORD}';
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'backupuser'@'%';
GRANT SELECT, LOCK TABLES, SHOW VIEW, EVENT, TRIGGER ON \`${MYSQL_DATABASE}\`.* TO 'backupuser'@'%';

-- 监控采集账号 mysqld-exporter 用：
--   PROCESS          读线程列表与全局状态（连接数、慢查询计数）
--   REPLICATION CLIENT 读 binlog 位点
--   SELECT           读 performance_schema / information_schema
-- 不给 FILE、不给 SUPER，采集指标不需要这些
CREATE USER IF NOT EXISTS 'exporter'@'%' IDENTIFIED WITH mysql_native_password BY '${EXPORTER_PASSWORD}';
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'exporter'@'%';
GRANT PROCESS, REPLICATION CLIENT, SELECT ON *.* TO 'exporter'@'%';

FLUSH PRIVILEGES;
SQL

echo "[init] 当前授权情况："
mysql --protocol=socket -uroot -p"${MYSQL_ROOT_PASSWORD}" \
  -e "SHOW GRANTS FOR '${MYSQL_USER}'@'%'; SHOW GRANTS FOR 'backupuser'@'%'; SHOW GRANTS FOR 'exporter'@'%';"
