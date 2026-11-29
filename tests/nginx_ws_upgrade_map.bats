#!/usr/bin/env bats

# WebSocket 升级头与 proxy 默认值的回归测试：
# - 站点不再无条件发送 Connection: upgrade，而是引用 http 级的 $connection_upgrade
# - map 文件按需生成、幂等、不可用时安全退回兼容写法
# - proxy_read_timeout / proxy_send_timeout 默认 600s
# - custom_config 白名单放行 proxy_buffering，仍拒绝未列入的指令

setup() {
  REPO_ROOT="${BATS_TEST_DIRNAME%/tests}"
  SCRIPT_PATH="${REPO_ROOT}/nginx.sh"
  LIB_PATH="$(mktemp /tmp/nginx.ws.upgrade.XXXXXX.sh)"
  sed '$d' "$SCRIPT_PATH" >"$LIB_PATH"
}

teardown() {
  rm -f "$LIB_PATH"
}

@test "生成站点时写入 http 级 map 并引用 \$connection_upgrade" {
  run bash -c '
    set -euo pipefail
    source "$1"
    td="$(mktemp -d /tmp/nginx.ws.upgrade.XXXXXX)"
    trap "rm -rf \"$td\"" EXIT

    export SAFE_PATH_ROOTS=("$td")
    export NGINX_HTTP_CONF_DIR="$td/conf.d"
    export NGINX_WEBROOT_DIR="$td/webroot"
    mkdir -p "$NGINX_HTTP_CONF_DIR" "$NGINX_WEBROOT_DIR"

    log_message() { :; }
    nginx() { return 0; }
    get_vps_ip() { VPS_IPV6=""; }
    _apply_nginx_conf_with_validation() { cp "$1" "$2"; return 0; }
    _health_check_nginx_config() { return 0; }

    cert="$td/test.cer"; key="$td/test.key"
    : >"$cert"; : >"$key"
    json=$(jq -n --arg p "8080" --arg cert "$cert" --arg key "$key" \
      "{resolved_port:\$p, cert_file:\$cert, key_file:\$key}")
    _write_and_enable_nginx_config "example.com" "$json"

    map_file="$NGINX_HTTP_CONF_DIR/00-upgrade-map.conf"
    [ -f "$map_file" ]
    grep -q "map \$http_upgrade \$connection_upgrade {" "$map_file"
    grep -q "default upgrade;" "$map_file"
    grep -q "close;" "$map_file"

    conf="$NGINX_HTTP_CONF_DIR/example.com.conf"
    grep -q "proxy_set_header Connection \$connection_upgrade;" "$conf"
    ! grep -q "proxy_set_header Connection \"upgrade\";" "$conf"
    grep -q "proxy_read_timeout 600s;" "$conf"
    grep -q "proxy_send_timeout 600s;" "$conf"
  ' _ "$LIB_PATH"
  [ "$status" -eq 0 ]
}

@test "已有的 map 文件不被覆盖" {
  run bash -c '
    set -euo pipefail
    source "$1"
    td="$(mktemp -d /tmp/nginx.ws.upgrade.XXXXXX)"
    trap "rm -rf \"$td\"" EXIT

    export SAFE_PATH_ROOTS=("$td")
    export NGINX_HTTP_CONF_DIR="$td/conf.d"
    export NGINX_WEBROOT_DIR="$td/webroot"
    mkdir -p "$NGINX_HTTP_CONF_DIR" "$NGINX_WEBROOT_DIR"

    log_message() { :; }
    nginx() { return 0; }
    get_vps_ip() { VPS_IPV6=""; }
    _apply_nginx_conf_with_validation() { cp "$1" "$2"; return 0; }
    _health_check_nginx_config() { return 0; }

    map_file="$NGINX_HTTP_CONF_DIR/00-upgrade-map.conf"
    printf "%s\n" "# 用户自定义" "map \$http_upgrade \$connection_upgrade { default upgrade; \"\" close; }" >"$map_file"

    cert="$td/test.cer"; key="$td/test.key"
    : >"$cert"; : >"$key"
    json=$(jq -n --arg p "8080" --arg cert "$cert" --arg key "$key" \
      "{resolved_port:\$p, cert_file:\$cert, key_file:\$key}")
    _write_and_enable_nginx_config "example.com" "$json"

    grep -q "# 用户自定义" "$map_file"
    grep -q "proxy_set_header Connection \$connection_upgrade;" "$NGINX_HTTP_CONF_DIR/example.com.conf"
  ' _ "$LIB_PATH"
  [ "$status" -eq 0 ]
}

@test "同名文件未定义 connection_upgrade 时退回兼容写法且不改文件" {
  run bash -c '
    set -euo pipefail
    source "$1"
    td="$(mktemp -d /tmp/nginx.ws.upgrade.XXXXXX)"
    trap "rm -rf \"$td\"" EXIT

    export SAFE_PATH_ROOTS=("$td")
    export NGINX_HTTP_CONF_DIR="$td/conf.d"
    export NGINX_WEBROOT_DIR="$td/webroot"
    mkdir -p "$NGINX_HTTP_CONF_DIR" "$NGINX_WEBROOT_DIR"

    log_message() { :; }
    nginx() { return 0; }
    get_vps_ip() { VPS_IPV6=""; }
    _apply_nginx_conf_with_validation() { cp "$1" "$2"; return 0; }
    _health_check_nginx_config() { return 0; }

    map_file="$NGINX_HTTP_CONF_DIR/00-upgrade-map.conf"
    printf "%s\n" "# 别的东西" >"$map_file"

    cert="$td/test.cer"; key="$td/test.key"
    : >"$cert"; : >"$key"
    json=$(jq -n --arg p "8080" --arg cert "$cert" --arg key "$key" \
      "{resolved_port:\$p, cert_file:\$cert, key_file:\$key}")
    _write_and_enable_nginx_config "example.com" "$json"

    [ "$(cat "$map_file")" = "# 别的东西" ]
    grep -q "proxy_set_header Connection \"upgrade\";" "$NGINX_HTTP_CONF_DIR/example.com.conf"
  ' _ "$LIB_PATH"
  [ "$status" -eq 0 ]
}

@test "map 写入后配置校验失败则撤销并退回兼容写法" {
  run bash -c '
    set -euo pipefail
    source "$1"
    td="$(mktemp -d /tmp/nginx.ws.upgrade.XXXXXX)"
    trap "rm -rf \"$td\"" EXIT

    export SAFE_PATH_ROOTS=("$td")
    export NGINX_HTTP_CONF_DIR="$td/conf.d"
    export NGINX_WEBROOT_DIR="$td/webroot"
    mkdir -p "$NGINX_HTTP_CONF_DIR" "$NGINX_WEBROOT_DIR"

    log_message() { :; }
    nginx() { return 1; }
    get_vps_ip() { VPS_IPV6=""; }
    _apply_nginx_conf_with_validation() { cp "$1" "$2"; return 0; }
    _health_check_nginx_config() { return 0; }

    cert="$td/test.cer"; key="$td/test.key"
    : >"$cert"; : >"$key"
    json=$(jq -n --arg p "8080" --arg cert "$cert" --arg key "$key" \
      "{resolved_port:\$p, cert_file:\$cert, key_file:\$key}")
    _write_and_enable_nginx_config "example.com" "$json"

    [ ! -f "$NGINX_HTTP_CONF_DIR/00-upgrade-map.conf" ]
    grep -q "proxy_set_header Connection \"upgrade\";" "$NGINX_HTTP_CONF_DIR/example.com.conf"
  ' _ "$LIB_PATH"
  [ "$status" -eq 0 ]
}

@test "custom_config 白名单放行 proxy_buffering 且仍拒绝未列入指令" {
  run bash -c '
    set -euo pipefail
    source "$1"
    log_message() { :; }

    _validate_custom_directive "proxy_buffering off;"
    ! _validate_custom_directive "proxy_buffering off"
    _validate_custom_directive "proxy_read_timeout 600s;"
    ! _validate_custom_directive "gzip on;"
    ! _validate_custom_directive "proxy_http_version 1.1;"
  ' _ "$LIB_PATH"
  [ "$status" -eq 0 ]
}

@test "菜单文案说明请求体默认不限" {
  run grep -q "默认不限" "$REPO_ROOT/nginx.sh"
  [ "$status" -eq 0 ]
}
