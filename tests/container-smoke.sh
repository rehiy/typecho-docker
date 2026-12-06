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
cookies=$(mktemp)

cleanup() {
  status=$?
  if (( status != 0 )); then
    docker logs "$name" || true
    docker exec "$name" sh -c 'for f in /var/log/nginx/*error* /var/log/php*/error* /var/log/php*-fpm*; do [ ! -f "$f" ] || tail -n 30 "$f"; done' || true
  fi
  rm -f "$cookies"
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker volume rm "$data" "$fresh" >/dev/null 2>&1 || true
}
trap cleanup EXIT

start() {
  docker run -d --name "$name" --mount "type=volume,src=$2,dst=$root/usr/home" \
    -p 127.0.0.1:18080:80 "$1"
  curl -fsSL --connect-timeout 3 --max-time 10 --retry 20 --retry-all-errors --retry-delay 2 "$url/" -o /dev/null
}

install_step() {
  local step=$1 result
  shift
  result=$(curl -fsS --max-time 20 --cookie "$cookies" --cookie-jar "$cookies" \
    --data-urlencode "step=$step" "$@" "$url/install.php")
  if ! jq -e '.success == 1' >/dev/null <<<"$result"; then
    jq -r '.message // "Installer returned an unexpected response"' <<<"$result" >&2 || true
    return 1
  fi
}

install_site() {
  : >"$cookies"
  install_step 1
  install_step 2 --data-urlencode dbAdapter=Pdo_SQLite --data-urlencode "dbFile=$db" \
    --data-urlencode dbPrefix=typecho_ --data-urlencode dbNext=none
  install_step 3 --data-urlencode "userUrl=$url" --data-urlencode userName=ciadmin \
    --data-urlencode userPassword=fixture-only-password --data-urlencode userMail=ci@example.com
}

site_user() {
  docker exec "$name" stat -c '%u:%g' "$db"
}

sql() {
  docker exec --user "$(site_user)" "$name" php -r '
    $db = new PDO("sqlite:" . $argv[1]);
    $q = $db->query($argv[2]);
    if ($q === false) { exit(1); }
    echo $q->fetchColumn();
  ' "$db" "$1"
}

check_site() {
  local page
  if ! page=$(curl -sS --fail-with-body --max-time 10 "$url/"); then
    printf '%s\n' "$page" | head -c 2000 >&2 || true
    return 1
  fi
  grep -Fq "$1" <<<"$page"
}

# New site: run the browser-facing installer, then check HTTP and the stored version.
echo 'Testing a fresh candidate installation'
start "$candidate" "$fresh"
install_site
test "$(sql "SELECT value FROM typecho_options WHERE name = 'generator'")" = "Typecho 1.3.1-rc"
test "$(sql "SELECT value FROM typecho_options WHERE name = 'installed'")" = 1
check_site Typecho
docker rm -f "$name"

# Existing site: create a v1.3.0 fixture and preserve the data volume across images.
echo 'Preparing the stable SQLite upgrade fixture'
start "$stable" "$data"
install_site
test "$(sql "SELECT value FROM typecho_options WHERE name = 'generator'")" = "Typecho 1.3.0"
sql "UPDATE typecho_contents SET title = 'preserved-upgrade-fixture' WHERE cid = 1"
check_site preserved-upgrade-fixture
docker rm -f "$name"

echo 'Upgrading the persistent fixture with the candidate image'
start "$candidate" "$data"
test "$(sql "SELECT value FROM typecho_options WHERE name = 'generator'")" = "Typecho 1.3.0"
# Run the same migration method as the admin page, only against the disposable DB.
docker exec --user "$(site_user)" "$name" php -r '
  require "/var/www/default/config.inc.php";
  \Widget\Init::alloc();
  restore_exception_handler();
  \Widget\Upgrade::alloc()->upgrade();
'
test "$(sql "SELECT value FROM typecho_options WHERE name = 'generator'")" = "Typecho 1.3.1-rc"
test "$(sql "SELECT title FROM typecho_contents WHERE cid = 1")" = preserved-upgrade-fixture
test "$(sql "SELECT name FROM typecho_users WHERE uid = 1")" = ciadmin
check_site preserved-upgrade-fixture
