#!/usr/bin/env bats

setup() {
	export REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
}

@test "main menu item returning 10 exits script with code 10" {
	tmp_script=$(mktemp /tmp/install.menu.exit.exec.XXXXXX.sh)
	cat >"$tmp_script" <<"EOF"
REPO_ROOT="${1}"
SCRIPT_PATH="${REPO_ROOT}/install.sh"
LIB_PATH=$(mktemp /tmp/install.menu.exit.lib.XXXXXX.sh)
sed -e '$d' -e "s#/opt/vps_install_modules#$REPO_ROOT#g" "${SCRIPT_PATH}" >"${LIB_PATH}"

config_path=$(mktemp /tmp/install.menu.exit.config.XXXXXX.json)
cat >"${config_path}" <<"JSON"
{
  "ui": {"theme": "classic"},
  "menus": {
    "MAIN_MENU": {
      "title": "MAIN",
      "items": [
        {"name": "nginx", "type": "item", "action": "nginx.sh", "group": "core"}
      ]
    }
  }
}
JSON

readlink() { printf "%s\n" "$REPO_ROOT/install.sh"; }
source() {
  if [ "${1}" = "$REPO_ROOT/utils.sh" ]; then
    builtin source "$REPO_ROOT/utils.sh"
    return 0
  fi
  builtin source "${1}"
}
source "${LIB_PATH}"
CONFIG_PATH="${config_path}"
JB_ENABLE_AUTO_UPDATE="false"

refresh_auto_update_state() { :; }
handle_auto_update_core_restart() { :; }
should_clear_screen() { return 1; }
_render_menu() { :; }
_get_docker_status() { :; }
_get_nginx_status() { :; }
_get_watchtower_status() { :; }
_get_visual_width() { printf "%s\n" "10"; }
_prompt_for_menu_choice() { printf "%s\n" "1"; }
run_module() { return 10; }

CURRENT_MENU_NAME="MAIN_MENU"
display_and_process_menu
EOF
	run env -i PATH="/usr/local/bin:/usr/bin:/bin" /bin/bash "$tmp_script" "$REPO_ROOT"
	rm -f "$tmp_script"
	[ "$status" -eq 10 ]
}
