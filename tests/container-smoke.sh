#!/usr/bin/env bash
set -euo pipefail

stable=$1
candidate=$2
root=/var/www/default
url=http://127.0.0.1:18080
db=$root/usr/home/smoke.db
name=typecho-smoke-$RANDOM
data=$name-data
fresh=$name-fresh

cleanup() {
  status=$?
  if (( status != 0 )); then docker logs "$name" || true; fi
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker volume rm "$data" "$fresh" >/dev/null 2>&1 || true
}
trap cleanup EXIT

start() {
  docker run -d --name "$name" --mount "type=volume,src=$2,dst=$root/usr/home" \
    -p 127.0.0.1:18080:80 "$1"
  curl -fsSL --connect-timeout 3 --max-time 10 --retry 20 --retry-all-errors --retry-delay 2 "$url/" -o /dev/null
}

install_site() {
  docker exec -e TYPECHO_DB_ADAPTER=Pdo_SQLite -e TYPECHO_DB_FILE="$db" \
    -e TYPECHO_SITE_URL="$url" -e TYPECHO_USER_NAME=ciadmin \
    -e TYPECHO_USER_PASSWORD=fixture-only-password -e TYPECHO_USER_MAIL=ci@example.com \
    "$name" php "$root/install.php" >/dev/null
}

sql() {
  docker exec "$name" php -r '
    $db = new PDO("sqlite:" . $argv[1]);
    $q = $db->query($argv[2]);
    if ($q === false) { exit(1); }
    echo $q->fetchColumn();
  ' "$db" "$1"
}

check_site() {
  local page
  page=$(curl -fsS --max-time 10 "$url/")
  grep -Fq "$1" <<<"$page"
}

# New site: execute the shipped installer and check HTTP and the stored version.
start "$candidate" "$fresh"
install_site
test "$(sql "SELECT value FROM typecho_options WHERE name = 'generator'")" = "Typecho 1.3.1-rc"
test "$(sql "SELECT value FROM typecho_options WHERE name = 'installed'")" = 1
check_site Typecho
docker rm -f "$name"

# Existing site: create a v1.3.0 fixture and preserve the data volume across images.
start "$stable" "$data"
install_site
test "$(sql "SELECT value FROM typecho_options WHERE name = 'generator'")" = "Typecho 1.3.0"
sql "UPDATE typecho_contents SET title = 'preserved-upgrade-fixture' WHERE cid = 1"
check_site preserved-upgrade-fixture
docker rm -f "$name"

start "$candidate" "$data"
test "$(sql "SELECT value FROM typecho_options WHERE name = 'generator'")" = "Typecho 1.3.0"
# Run the same migration method as the admin page, only against the disposable DB.
docker exec "$name" php -r '
  require "/var/www/default/config.inc.php";
  \Widget\Init::alloc();
  restore_exception_handler();
  \Widget\Upgrade::alloc()->upgrade();
'
test "$(sql "SELECT value FROM typecho_options WHERE name = 'generator'")" = "Typecho 1.3.1-rc"
test "$(sql "SELECT title FROM typecho_contents WHERE cid = 1")" = preserved-upgrade-fixture
test "$(sql "SELECT name FROM typecho_users WHERE uid = 1")" = ciadmin
check_site preserved-upgrade-fixture
