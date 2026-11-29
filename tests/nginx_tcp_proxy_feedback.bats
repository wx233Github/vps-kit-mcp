#!/usr/bin/env bats
# Coverage Matrix
# - TCP 反代写入/启用失败时必须报错并返回失败，不能静默当成功
#
# Fixture Conventions
# - sed '$d' nginx.sh > 临时 lib，子 shell 内 source；交互与写入 helper 全部 stub
setup() {
  REPO_ROOT="${BATS_TEST_DIRNAME%/tests}"
  SCRIPT_PATH="${REPO_ROOT}/nginx.sh"
  LIB_PATH="$(mktemp /tmp/nginx.tcp.feedback.XXXXXX.sh)"
  sed '$d' "$SCRIPT_PATH" >"$LIB_PATH"
}

teardown() {
  rm -f "$LIB_PATH"
}

@test "TCP 配置写入失败时给出错误并返回失败" {
  run bash -c '
    source "$1"
    _render_menu() { :; }
    acquire_tcp_lock() { return 0; }
    prompt_input() {
      case "$1" in
      项目备注名称) printf "t\n" ;;
      本机监听端口) printf "13306\n" ;;
      目标地址) printf "10.0.0.9:3306\n" ;;
      *) printf "\n" ;;
      esac
      return 0
    }
    confirm_or_cancel() { return 1; }
    _write_and_enable_tcp_config() { return 1; }
    configure_tcp_proxy
  ' _ "$LIB_PATH"
  [ "$status" -ne 0 ]
  [[ "$output" == *"TCP 配置写入失败"* ]]
}

@test "TCP 配置写入成功时不报错" {
  run bash -c '
    source "$1"
    _render_menu() { :; }
    acquire_tcp_lock() { return 0; }
    prompt_input() {
      case "$1" in
      项目备注名称) printf "t\n" ;;
      本机监听端口) printf "13307\n" ;;
      目标地址) printf "10.0.0.9:3307\n" ;;
      *) printf "\n" ;;
      esac
      return 0
    }
    confirm_or_cancel() { return 1; }
    _write_and_enable_tcp_config() { return 0; }
    control_nginx_reload_if_needed() { return 0; }
    _nginx_config_changed() { :; }
    _save_tcp_project_json() { return 0; }
    configure_tcp_proxy
  ' _ "$LIB_PATH"
  [ "$status" -eq 0 ]
  [[ "$output" != *"写入失败"* ]]
}
