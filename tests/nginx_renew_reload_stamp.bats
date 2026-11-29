#!/usr/bin/env bats
# Coverage Matrix
# - 重载成功要落时间戳（RELOAD_STAMP_FILE）
# - _cert_files_newer_than_last_reload：证书比上次重载新才算漂移
# - cron 本轮没自己续期、但发现证书新于上次重载时，要补一次重载
#   （acme.sh 自带续期 cron 不经过本面板，Le_ReloadCmd 为空，不会 reload）
#
# Fixture Conventions
# - sed '$d' nginx.sh > 临时 lib，子 shell 内 source，$0 传真实 nginx.sh 让 SCRIPT_DIR 正确
# - PROJECTS_METADATA_FILE / RELOAD_STAMP_FILE 指向临时目录

setup() {
  REPO_ROOT="${BATS_TEST_DIRNAME%/tests}"
  SCRIPT_PATH="${REPO_ROOT}/nginx.sh"
  LIB_PATH="$(mktemp /tmp/nginx.renew.reload.XXXXXX.sh)"
  sed '$d' "$SCRIPT_PATH" >"$LIB_PATH"
}

teardown() {
  rm -f "$LIB_PATH"
}

@test "重载成功写入时间戳" {
  run bash -c '
    source "$1"
    d=$(mktemp -d)
    trap "rm -rf \"$d\"" EXIT
    RELOAD_STAMP_FILE="$d/stamp"
    NGINX_RELOAD_NEEDED="true"
    _nginx_reload_done
    [ "$NGINX_RELOAD_NEEDED" = "false" ] || exit 1
    [ -s "$RELOAD_STAMP_FILE" ] || exit 2
    stamp=$(cat "$RELOAD_STAMP_FILE")
    [[ "$stamp" =~ ^[0-9]+$ ]] || exit 3
  ' "$SCRIPT_PATH" "$LIB_PATH"
  [ "$status" -eq 0 ]
}

@test "证书比上次重载新才算漂移" {
  run bash -c '
    source "$1"
    d=$(mktemp -d)
    trap "rm -rf \"$d\"" EXIT
    PROJECTS_METADATA_FILE="$d/projects.json"
    RELOAD_STAMP_FILE="$d/stamp"
    cert="$d/a.cer"
    : >"$cert"
    jq -n --arg c "$cert" "[{domain:\"a.example.com\", cert_file:\$c, acme_validation_method:\"http-01\"}]" >"$PROJECTS_METADATA_FILE"
    now=$(date +%s)
    # 证书比 stamp 旧：不算漂移
    printf "%s\n" $((now - 100)) >"$RELOAD_STAMP_FILE"
    touch -d "$((now - 200)) seconds ago" "$cert" 2>/dev/null || touch -t 202001010000 "$cert"
    _cert_files_newer_than_last_reload && exit 1
    # 证书比 stamp 新：算漂移
    printf "%s\n" $((now - 200)) >"$RELOAD_STAMP_FILE"
    touch "$cert"
    _cert_files_newer_than_last_reload || exit 2
    exit 0
  ' "$SCRIPT_PATH" "$LIB_PATH"
  [ "$status" -eq 0 ]
}

@test "cron 未自己续期但证书更新时补一次重载" {
  run bash -c '
    source "$1"
    d=$(mktemp -d)
    trap "rm -rf \"$d\"" EXIT
    PROJECTS_METADATA_FILE="$d/projects.json"
    RELOAD_STAMP_FILE="$d/stamp"
    cert="$d/a.cer"
    openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj "/CN=a.example.com" \
      -keyout "$d/a.key" -out "$cert" 2>/dev/null || exit 9
    jq -n --arg c "$cert" "[{domain:\"a.example.com\", cert_file:\$c, acme_validation_method:\"http-01\"}]" >"$PROJECTS_METADATA_FILE"
    printf "%s\n" "$(( $(date +%s) - 3600 ))" >"$RELOAD_STAMP_FILE"
    preflight_hard_gate() { return 0; }
    acquire_cert_lock() { return 0; }
    _renew_fail_cleanup() { :; }
    _renew_fail_incr() { printf "1\n"; }
    _renew_fail_reset() { :; }
    _tx_emit_marker() { :; }
    _send_tg_notify() { :; }
    control_nginx() { printf "RELOAD-CALLED\n"; _nginx_reload_done; }
    check_and_auto_renew_certs
    [ "$NGINX_RELOAD_NEEDED" = "false" ] || exit 3
  ' "$SCRIPT_PATH" "$LIB_PATH"
  [ "$status" -eq 0 ]
  [[ "$output" == *"有效期充足"* ]]
  [[ "$output" == *"RELOAD-CALLED"* ]]
}

@test "证书与上次重载一致时不触发重载" {
  run bash -c '
    source "$1"
    d=$(mktemp -d)
    trap "rm -rf \"$d\"" EXIT
    PROJECTS_METADATA_FILE="$d/projects.json"
    RELOAD_STAMP_FILE="$d/stamp"
    cert="$d/a.cer"
    openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj "/CN=a.example.com" \
      -keyout "$d/a.key" -out "$cert" 2>/dev/null || exit 9
    jq -n --arg c "$cert" "[{domain:\"a.example.com\", cert_file:\$c, acme_validation_method:\"http-01\"}]" >"$PROJECTS_METADATA_FILE"
    # stamp 比证书新：模拟刚重载过
    printf "%s\n" "$(( $(date +%s) + 3600 ))" >"$RELOAD_STAMP_FILE"
    preflight_hard_gate() { return 0; }
    acquire_cert_lock() { return 0; }
    _renew_fail_cleanup() { :; }
    _renew_fail_incr() { printf "1\n"; }
    _renew_fail_reset() { :; }
    _tx_emit_marker() { :; }
    _send_tg_notify() { :; }
    control_nginx() { printf "RELOAD-CALLED\n"; _nginx_reload_done; }
    check_and_auto_renew_certs
  ' "$SCRIPT_PATH" "$LIB_PATH"
  [ "$status" -eq 0 ]
  [[ "$output" == *"检查: a.example.com"* ]]
  [[ "$output" != *"RELOAD-CALLED"* ]]
}

@test "仅申请证书项目的证书更新不触发 nginx 重载" {
  run bash -c '
    source "$1"
    d=$(mktemp -d)
    trap "rm -rf \"$d\"" EXIT
    PROJECTS_METADATA_FILE="$d/projects.json"
    RELOAD_STAMP_FILE="$d/stamp"
    cert="$d/a.cer"
    openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj "/CN=a.example.com" \
      -keyout "$d/a.key" -out "$cert" 2>/dev/null || exit 9
    jq -n --arg c "$cert" "[{domain:\"a.example.com\", cert_file:\$c, resolved_port:\"cert_only\", acme_validation_method:\"http-01\"}]" >"$PROJECTS_METADATA_FILE"
    printf "%s\n" "$(( $(date +%s) - 3600 ))" >"$RELOAD_STAMP_FILE"
    preflight_hard_gate() { return 0; }
    acquire_cert_lock() { return 0; }
    _renew_fail_cleanup() { :; }
    _renew_fail_incr() { printf "1\n"; }
    _renew_fail_reset() { :; }
    _tx_emit_marker() { :; }
    _send_tg_notify() { :; }
    control_nginx() { printf "RELOAD-CALLED\n"; _nginx_reload_done; }
    check_and_auto_renew_certs
  ' "$SCRIPT_PATH" "$LIB_PATH"
  [ "$status" -eq 0 ]
  [[ "$output" != *"RELOAD-CALLED"* ]]
}

@test "手动续期时项目配置缺失要报错" {
  run bash -c '
    source "$1"
    d=$(mktemp -d)
    trap "rm -rf \"$d\"" EXIT
    _get_project_json() { printf ""; }
    _handle_renew_cert "gone.example.com"
  ' _ "$LIB_PATH"
  [ "$status" -ne 0 ]
  [[ "$output" == *"无法续期"* ]]
}

@test "时间戳写不进去时不污染输出" {
  run bash -c '
    source "$1"
    d=$(mktemp -d)
    trap "rm -rf \"$d\"" EXIT
    : >"$d/blocker"
    RELOAD_STAMP_FILE="$d/blocker/stamp"
    NGINX_RELOAD_NEEDED="true"
    _nginx_reload_done
    printf "%s\n" "$NGINX_RELOAD_NEEDED"
  ' _ "$LIB_PATH"
  [ "$status" -eq 0 ]
  [ "$output" = "false" ]
}
