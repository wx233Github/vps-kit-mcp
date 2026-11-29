#!/usr/bin/env bats
# Coverage Matrix
# - 后端目标：fallback 端口作为默认值，返回 type/port/display 三字段
# - 未命中容器时必须给出可区分的诊断：
#   docker 守护进程不可用 / 容器存在但未运行 / 未找到同名容器 / 本机未安装 docker
setup() {
  REPO_ROOT="${BATS_TEST_DIRNAME%/tests}"
  SCRIPT_PATH="${REPO_ROOT}/nginx.sh"
  LIB_PATH="$(mktemp /tmp/nginx.backend.fallback.XXXXXX.sh)"
  sed '$d' "$SCRIPT_PATH" >"$LIB_PATH"
}

teardown() {
  rm -f "$LIB_PATH"
}

@test "backend target uses fallback port" {
  run bash -c '
    source "$1"
    IS_INTERACTIVE_MODE=true
    _render_menu() { :; }
    prompt_input() {
      printf "%s\n" "${2:-}"
      return 0
    }
    _prompt_backend_target_for_project "{}" "" "4000"
  ' _ "$LIB_PATH"
  [ "$status" -eq 0 ]
  [ "$output" = "local_port	4000	4000" ]
}

@test "docker 守护进程不可用时提示 docker 不可用" {
  run bash -c '
    source "$1"
    IS_INTERACTIVE_MODE=true
    _render_menu() { :; }
    _counter=$(mktemp)
    trap "rm -f \"$_counter\"" EXIT
    prompt_input() {
      local n
      n=$(($(cat "$_counter") + 1))
      printf "%s\n" "$n" >"$_counter"
      if [ "$n" -eq 1 ]; then printf "magpie\n"; else printf "8080\n"; fi
      return 0
    }
    docker() { printf "Cannot connect to the Docker daemon\n" >&2; return 1; }
    _prompt_backend_target_for_project "{}" "" "" 2>&1 >/dev/null
  ' _ "$LIB_PATH"
  [[ "$output" == *"docker 不可用"* ]]
}

@test "容器存在但未运行时提示未运行" {
  run bash -c '
    source "$1"
    IS_INTERACTIVE_MODE=true
    _render_menu() { :; }
    _counter=$(mktemp)
    trap "rm -f \"$_counter\"" EXIT
    prompt_input() {
      local n
      n=$(($(cat "$_counter") + 1))
      printf "%s\n" "$n" >"$_counter"
      if [ "$n" -eq 1 ]; then printf "magpie\n"; else printf "8080\n"; fi
      return 0
    }
    docker() {
      case "$*" in
      *"-a"*) printf "plex\nmagpie\n" ;;
      *) printf "plex\n" ;;
      esac
      return 0
    }
    _prompt_backend_target_for_project "{}" "" "" 2>&1 >/dev/null
  ' _ "$LIB_PATH"
  [[ "$output" == *"容器存在但未运行"* ]]
}

@test "本机未安装 docker 时提示未安装" {
  command -v docker >/dev/null 2>&1 && skip "本机装 docker，跳过该场景"
  run bash -c '
    source "$1"
    IS_INTERACTIVE_MODE=true
    _render_menu() { :; }
    _counter=$(mktemp)
    trap "rm -f \"$_counter\"" EXIT
    prompt_input() {
      local n
      n=$(($(cat "$_counter") + 1))
      printf "%s\n" "$n" >"$_counter"
      if [ "$n" -eq 1 ]; then printf "magpie\n"; else printf "8080\n"; fi
      return 0
    }
    _prompt_backend_target_for_project "{}" "" "" 2>&1 >/dev/null
  ' _ "$LIB_PATH"
  [[ "$output" == *"本机未安装 docker"* ]]
}

@test "容器运行中且已发布端口时解析为 docker 类型" {
  run bash -c '
    source "$1"
    IS_INTERACTIVE_MODE=true
    _render_menu() { :; }
    _counter=$(mktemp)
    trap "rm -f \"$_counter\"" EXIT
    prompt_input() {
      local n
      n=$(($(cat "$_counter") + 1))
      printf "%s\n" "$n" >"$_counter"
      if [ "$n" -eq 1 ]; then printf "magpie\n"; else printf "8080\n"; fi
      return 0
    }
    docker() {
      case "$1" in
      ps)
        if [ "$2" = "-a" ]; then printf "plex\n"; else printf "plex\nmagpie\n"; fi
        return 0
        ;;
      inspect) printf "18080\n"; return 0 ;;
      esac
      return 1
    }
    _prompt_backend_target_for_project "{}" "" ""
  ' _ "$LIB_PATH"
  [ "$status" -eq 0 ]
  [ "$output" = "docker	18080	magpie" ]
}
