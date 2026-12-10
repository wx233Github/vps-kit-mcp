#!/usr/bin/env bats
# Coverage Matrix
# - _start_watchtower_container_logic: 配置更新范围时只把范围内的容器交给 docker run
# - _start_watchtower_container_logic: 忽略名单优先，命中后范围为空则拒绝启动
# - _start_watchtower_container_logic: 名单为空时维持监控全部容器
# - _watchtower_rule_width / log_rule: 分隔线宽度随终端列数 clamp 40-80

setup() {
	export REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
}

_run_scope() {
	# $1=include $2=exclude 其余透传；复用同一套 docker stub
	run bash -c '
    set -euo pipefail
    source "$REPO_ROOT/tools/Watchtower.sh"
    trace=$(mktemp)
    load_config() { :; }
    _generate_env_file() { :; }
    _resolve_watchtower_image() { printf "%s\n" "img:latest"; }
    _wait_for_container_healthy() { return 0; }
    prune_dangling_images() { :; }
    result_success() { :; }
    result_failure() { :; }
    log_info() { :; }
    log_warn() { :; }
    log_error() { printf "%s\n" "$*" >&2; }
    run_with_sudo() {
      if [ "$1" = docker ] && [ "$2" = ps ] && [ "$3" = --format ]; then
        printf "%s\n" app-a app-b plain watchtower
        return 0
      fi
      if [ "$1" = docker ] && [ "$2" = run ]; then
        printf "%s\n" "$*" >"$trace"
        return 0
      fi
      return 1
    }
    WATCHTOWER_INCLUDE_LIST="$1"
    WATCHTOWER_EXCLUDE_LIST="$2"
    WATCHTOWER_RUN_MODE="interval"
    WATCHTOWER_CONFIG_INTERVAL="300"
    WATCHTOWER_DEBUG_ENABLED="false"
    WATCHTOWER_EXTRA_ARGS=""
    WATCHTOWER_HOST_ALIAS="node"
    rc=0
    _start_watchtower_container_logic "300" "test" true || rc=$?
    echo "rc=$rc"
    cat "$trace"
    rm -f "$trace"
  ' _ "$1" "$2"
}

@test "更新范围非空时只更新范围内的容器" {
	_run_scope "app-a,plain" ""
	[ "$status" -eq 0 ]
	[[ "$output" == *"rc=0"* ]]
	[[ "$output" == *"app-a"* ]]
	[[ "$output" == *"plain"* ]]
	[[ "$output" != *"app-b"* ]]
}

@test "忽略名单优先，命中后范围为空则拒绝启动" {
	_run_scope "app-a" "app-a"
	[ "$status" -eq 0 ]
	[[ "$output" == *"rc=5"* ]]
	[[ "$output" != *"docker run"* ]]
}

@test "名单为空时监控全部容器" {
	_run_scope "" ""
	[ "$status" -eq 0 ]
	[[ "$output" == *"rc=0"* ]]
	# 空名单=监控全部，docker run 不追加任何容器名
	[[ "$output" == *"img:latest"* ]]
	[[ "$output" != *"app-a"* ]]
}

@test "分隔线宽度随终端列数 clamp 40-80" {
	run env COLUMNS=30 REPO_ROOT="$REPO_ROOT" bash -c 'source "$REPO_ROOT/tools/Watchtower.sh"; _watchtower_rule_width'
	[ "$output" = "40" ]
	run env COLUMNS=60 REPO_ROOT="$REPO_ROOT" bash -c 'source "$REPO_ROOT/tools/Watchtower.sh"; _watchtower_rule_width'
	[ "$output" = "60" ]
	run env COLUMNS=200 REPO_ROOT="$REPO_ROOT" bash -c 'source "$REPO_ROOT/tools/Watchtower.sh"; _watchtower_rule_width'
	[ "$output" = "80" ]
}

@test "rm/install.sh log_rule 宽度随终端列数 clamp 40-80" {
	run env COLUMNS=30 REPO_ROOT="$REPO_ROOT" bash -c 'source <(sed -e "/^self_elevate_or_die \"\$@\"/,\$d" "$REPO_ROOT/rm/install.sh"); log_rule | awk "{print length(\$0)}"'
	[ "$output" = "40" ]
	run env COLUMNS=100 REPO_ROOT="$REPO_ROOT" bash -c 'source <(sed -e "/^self_elevate_or_die \"\$@\"/,\$d" "$REPO_ROOT/rm/install.sh"); log_rule | awk "{print length(\$0)}"'
	[ "$output" = "80" ]
}
