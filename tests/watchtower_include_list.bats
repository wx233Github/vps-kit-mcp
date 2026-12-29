#!/usr/bin/env bats
# Coverage Matrix
# - _start_watchtower_container_logic: include 模式只更新范围内容器
# - _start_watchtower_container_logic: exclude 模式排除范围内容器
# - _start_watchtower_container_logic: include 模式无匹配容器时拒绝启动
# - load_config: 旧两名单迁移到单一模式（include 优先 / 冲突回退 all）
# - configure_update_scope: 已停止容器保留并标注「已停止」
# - _watchtower_rule_width / log_rule: 分隔线宽度随终端列数 clamp 40-80

setup() {
	export REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
}

_run_scope() {
	# $1=mode $2=containers；复用同一套 docker stub
	run env SCOPE_MODE="$1" SCOPE_CONTAINERS="$2" REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    source "$REPO_ROOT/tools/Watchtower.sh"
    trace=$(mktemp)
    : >"$ENV_FILE"
    load_config() { :; }
    _generate_env_file() { :; }
    _generate_env_file "$ENV_FILE" || : >"$ENV_FILE"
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
    WATCHTOWER_SCOPE_MODE="$SCOPE_MODE"
    WATCHTOWER_SCOPE_CONTAINERS="$SCOPE_CONTAINERS"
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
  '
}

@test "include 模式只更新范围内的容器" {
	_run_scope "include" "app-a,plain"
	[ "$status" -eq 0 ]
	[[ "$output" == *"rc=0"* ]]
	[[ "$output" == *"app-a"* ]]
	[[ "$output" == *"plain"* ]]
	[[ "$output" != *"app-b"* ]]
}

@test "exclude 模式排除范围内的容器" {
	_run_scope "exclude" "app-a,app-b"
	[ "$status" -eq 0 ]
	[[ "$output" == *"rc=0"* ]]
	[[ "$output" == *"plain"* ]]
	[[ "$output" != *"app-a"* ]]
	[[ "$output" != *"app-b"* ]]
}

@test "include 模式无匹配容器时拒绝启动" {
	_run_scope "include" "missing"
	[ "$status" -eq 0 ]
	[[ "$output" == *"rc=5"* ]]
	[[ "$output" == *"更新范围(include) 内没有可监控的运行中容器"* ]]
	[[ "$output" != *"docker run"* ]]
}

@test "all 模式监控全部容器" {
	_run_scope "all" ""
	[ "$status" -eq 0 ]
	[[ "$output" == *"rc=0"* ]]
	[[ "$output" == *"img:latest"* ]]
	[[ "$output" != *"app-a"* ]]
}

@test "load_config 将旧 include 名单迁移为单一 include 模式" {
	run env REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    source "$REPO_ROOT/tools/Watchtower.sh"
    cat >"$CONFIG_FILE" <<"EOF"
WATCHTOWER_INCLUDE_LIST="app-a,plain"
EOF
    load_config
    printf "%s|%s\n" "$WATCHTOWER_SCOPE_MODE" "$WATCHTOWER_SCOPE_CONTAINERS"
  '
	[ "$status" -eq 0 ]
	[ "$output" = "include|app-a,plain" ]
}

@test "load_config 将旧 exclude 名单迁移为单一 exclude 模式" {
	run env REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    source "$REPO_ROOT/tools/Watchtower.sh"
    cat >"$CONFIG_FILE" <<"EOF"
WATCHTOWER_EXCLUDE_LIST="magpie,cli-proxy-api"
EOF
    load_config
    printf "%s|%s\n" "$WATCHTOWER_SCOPE_MODE" "$WATCHTOWER_SCOPE_CONTAINERS"
  '
	[ "$status" -eq 0 ]
	[ "$output" = "exclude|magpie,cli-proxy-api" ]
}

@test "load_config 遇旧两名单冲突时退回 all，不误更新" {
	run env REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    source "$REPO_ROOT/tools/Watchtower.sh"
    cat >"$CONFIG_FILE" <<"EOF"
WATCHTOWER_INCLUDE_LIST="magpie"
WATCHTOWER_EXCLUDE_LIST="magpie"
EOF
    load_config 2>/dev/null
    printf "%s|%s\n" "$WATCHTOWER_SCOPE_MODE" "$WATCHTOWER_SCOPE_CONTAINERS"
  '
	[ "$status" -eq 0 ]
	[ "$output" = "all|" ]
}

@test "configure_update_scope 保留已停止容器并标注已停止" {
	run env REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    source "$REPO_ROOT/tools/Watchtower.sh"
    should_clear_screen() { return 1; }
    confirm_action() { return 1; }
    run_with_sudo() {
      if [ "$1" = docker ] && [ "$2" = ps ] && [ "$3" = -a ]; then
        printf "cli-proxy-api\texited\n"
        printf "workbuddy2api\texited\n"
        printf "magpie\trunning\n"
        return 0
      fi
      return 1
    }
    WATCHTOWER_SCOPE_MODE="exclude"
    WATCHTOWER_SCOPE_CONTAINERS="workbuddy2api"
    printf "%s\n" "c" | configure_update_scope
  '
	[ "$status" -eq 0 ]
	[[ "$output" == *"模式: m 全部更新 / i 仅指定 / e 排除指定"* ]]
	# running 状态的容器不得被标成已停止
	[[ "$output" != *"magpie [已停止]"* ]]
	[[ "$output" == *"workbuddy2api"* ]]
	[[ "$output" == *"已停止"* ]]
	[[ "$output" == *"当前范围: 排除指定 · workbuddy2api"* ]]
}

@test "configure_update_scope 用字母键切换模式，数字只切换容器" {
	run env REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    source "$REPO_ROOT/tools/Watchtower.sh"
    should_clear_screen() { return 1; }
    confirm_action() { return 1; }
    run_with_sudo() {
      if [ "$1" = docker ] && [ "$2" = ps ] && [ "$3" = -a ]; then
        printf "app-a\trunning\n"
        printf "app-b\trunning\n"
        printf "app-c\trunning\n"
        return 0
      fi
      return 1
    }
    WATCHTOWER_SCOPE_MODE="all"
    WATCHTOWER_SCOPE_CONTAINERS=""
    printf "%s\n" "3" "i" "2" "c" | configure_update_scope
    printf "mode=%s containers=%s\n" "$WATCHTOWER_SCOPE_MODE" "$WATCHTOWER_SCOPE_CONTAINERS"
  '
	[ "$status" -eq 0 ]
	# 数字 3 勾选第 3 个容器并自动切到排除指定；i 切仅指定；2 勾选第 2 个容器
	[[ "$output" == *"当前范围: 排除指定 · app-c"* ]]
	[[ "$output" == *"当前范围: 仅指定 · app-c,app-b"* ]]
}

@test "save_config 后二次 load_config 不重复触发旧配置冲突告警" {
	run env REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    source "$REPO_ROOT/tools/Watchtower.sh"
    cat >"$CONFIG_FILE" <<"EOF"
WATCHTOWER_INCLUDE_LIST="magpie"
WATCHTOWER_EXCLUDE_LIST="magpie"
EOF
    load_config 2>/dev/null
    WATCHTOWER_SCOPE_MODE="exclude"
    WATCHTOWER_SCOPE_CONTAINERS="workbuddy2api"
    save_config
    warn=$(load_config 2>&1)
    printf "mode=%s containers=%s warn=[%s]\n" \
      "$WATCHTOWER_SCOPE_MODE" "$WATCHTOWER_SCOPE_CONTAINERS" "$warn"
    rm -rf "$tmp_home"
  '
	[ "$status" -eq 0 ]
	[[ "$output" == *"mode=exclude containers=workbuddy2api warn=[]"* ]]
}

@test "ui_render_plain_menu 分隔线宽度不随正文超宽而折行" {
	run env REPO_ROOT="$REPO_ROOT" COLUMNS=40 bash -c '
    source "$REPO_ROOT/utils.sh"
    out=$(ui_render_plain_menu /dev/stdout "更新范围" "模式: m 全部更新 / i 仅指定 / e 排除指定  [当前: 排除指定]" 2>/dev/null)
    printf "%s\n" "$out" | grep "─" | awk "{print length(\$0)}"
  '
	[ "$output" = "40" ]
}

@test "管理菜单两项左对齐" {
	run env REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    source "$REPO_ROOT/tools/Watchtower.sh"
    should_clear_screen() { return 1; }
    _prompt_for_menu_choice() { printf ""; }
    manage_tasks
  '
	[ "$status" -eq 0 ]
	[[ "$output" == *"  1. 停止并移除服务"* ]]
	[[ "$output" == *"  2. 重建服务"* ]]
}

@test "计算后的监控范围逐项换行输出" {
	run env REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    source "$REPO_ROOT/tools/Watchtower.sh"
    trace=$(mktemp)
    load_config() { :; }
    _generate_env_file() { :; }
    _resolve_watchtower_image() { printf "%s\n" "img:latest"; }
    _wait_for_container_healthy() { return 0; }
    prune_dangling_images() { :; }
    result_success() { :; }
    log_info() { printf "%s\n" "$*" >>"$trace"; }
    run_with_sudo() {
      if [ "$1" = docker ] && [ "$2" = ps ] && [ "$3" = --format ]; then
        printf "%s\n" app-a app-b plain watchtower
        return 0
      fi
      if [ "$1" = docker ] && [ "$2" = run ]; then return 0; fi
      return 1
    }
    WATCHTOWER_SCOPE_MODE="exclude"
    WATCHTOWER_SCOPE_CONTAINERS="app-a"
    WATCHTOWER_RUN_MODE="interval"
    WATCHTOWER_CONFIG_INTERVAL="300"
    WATCHTOWER_DEBUG_ENABLED="false"
    WATCHTOWER_EXTRA_ARGS=""
    WATCHTOWER_HOST_ALIAS="node"
    _start_watchtower_container_logic "300" "test" false
    cat "$trace"
    rm -f "$trace"
  '
	[ "$status" -eq 0 ]
	[[ "$output" == *"计算后的监控范围(exclude):"* ]]
	[[ "$output" == *"  - app-b"* ]]
	[[ "$output" == *"  - plain"* ]]
}

@test "save_config 内容未变化时不更新 mtime" {
	run env REPO_ROOT="$REPO_ROOT" bash -c '
    set -euo pipefail
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    source "$REPO_ROOT/tools/Watchtower.sh"
    load_config
    save_config
    before=$(stat -c %Y.%y "$CONFIG_FILE")
    sleep 1
    save_config
    after=$(stat -c %Y.%y "$CONFIG_FILE")
    [ "$before" = "$after" ] && printf "unchanged\n" || printf "changed\n"
    rm -rf "$tmp_home"
  '
	[ "$status" -eq 0 ]
	[ "$output" = "unchanged" ]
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
