#!/usr/bin/env bats

setup() {
	export REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
}

teardown() {
	# 各用例在子 shell 内 mktemp 出的临时库无法在用例体里回收，这里统一清理
	rm -f /tmp/install.*.lib.*.sh 2>/dev/null || true
}

@test "build archive url from base_url" {
  tmp_script=$(mktemp /tmp/install.archive.url.XXXXXX.sh)
  cat >"$tmp_script" <<"EOF"
set -euo pipefail
SCRIPT_PATH="$REPO_ROOT/install.sh"
LIB_PATH=$(mktemp /tmp/install.archive.lib.XXXXXX.sh)
sed -e '$d' -e "s#/opt/vps_install_modules#$REPO_ROOT#g" "$SCRIPT_PATH" >"$LIB_PATH"

readlink() { printf '%s\n' "$REPO_ROOT/install.sh"; }
source() {
  if [ "$1" = "$REPO_ROOT/utils.sh" ]; then
    builtin source "$REPO_ROOT/utils.sh"
    return 0
  fi
  builtin source "$1"
}
source "$LIB_PATH"

BASE_URL="https://raw.githubusercontent.com/wx233Github/vps-kit-mcp/main"
_build_archive_url_from_base
EOF
  run /bin/bash "$tmp_script"
  rm -f "$tmp_script"
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/wx233Github/vps-kit-mcp/archive/refs/heads/main.tar.gz" ]
}

@test "collect core update list detects changed core files" {
  tmp_script=$(mktemp /tmp/install.update.list.XXXXXX.sh)
  cat >"$tmp_script" <<"EOF"
set -euo pipefail
SCRIPT_PATH="$REPO_ROOT/install.sh"
LIB_PATH=$(mktemp /tmp/install.update.list.lib.XXXXXX.sh)
sed -e '$d' -e "s#/opt/vps_install_modules#$REPO_ROOT#g" "$SCRIPT_PATH" >"$LIB_PATH"

readlink() { printf '%s\n' "$REPO_ROOT/install.sh"; }
source() {
  if [ "$1" = "$REPO_ROOT/utils.sh" ]; then
    builtin source "$REPO_ROOT/utils.sh"
    return 0
  fi
  builtin source "$1"
}
source "$LIB_PATH"

old_dir=$(mktemp -d /tmp/install.update.list.old.XXXXXX)
new_dir=$(mktemp -d /tmp/install.update.list.new.XXXXXX)

INSTALL_DIR="$old_dir"
printf '%s\n' "old" >"${old_dir}/install.sh"
printf '%s\n' "new" >"${new_dir}/install.sh"
printf '%s\n' "same" >"${old_dir}/utils.sh"
printf '%s\n' "same" >"${new_dir}/utils.sh"
printf '%s\n' "cfg" >"${old_dir}/config.json"
printf '%s\n' "cfg" >"${new_dir}/config.json"
printf '%s\n' "ngx" >"${old_dir}/nginx.sh"
printf '%s\n' "ngx" >"${new_dir}/nginx.sh"

_collect_core_update_list "$new_dir"
EOF
  run /bin/bash "$tmp_script"
  rm -f "$tmp_script"
  [ "$status" -eq 0 ]
  [[ "$output" =~ install.sh ]]
}

@test "manifest 声明的 nginx sidecar 覆盖 install.sh 内置清单" {
  tmp_script=$(mktemp /tmp/install.manifest.sidecar.XXXXXX.sh)
  cat >"$tmp_script" <<EOF
set -euo pipefail
SCRIPT_PATH="$REPO_ROOT/install.sh"
LIB_PATH=\$(mktemp /tmp/install.manifest.sidecar.lib.XXXXXX.sh)
sed -e '\$d' -e "s#/opt/vps_install_modules#\$REPO_ROOT#g" "\$SCRIPT_PATH" >"\$LIB_PATH"

readlink() { printf '%s\n' "$REPO_ROOT/install.sh"; }
source() {
  if [ "\$1" = "\$REPO_ROOT/utils.sh" ]; then
    builtin source "$REPO_ROOT/utils.sh"
    return 0
  fi
  builtin source "\$1"
}
source "\$LIB_PATH"
INSTALL_DIR="$REPO_ROOT"
_manifest_module_files nginx sidecar | grep -v '^templates/nginx/snippets/'
EOF
  run /bin/bash "$tmp_script"
  rm -f "$tmp_script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"lib/nginx_upgrade.sh"* ]]
  [[ "$output" == *"lib/template_block.sh"* ]]
  [[ "$output" != *"nginx.sh"$'\n'* ]]
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 14 ]
}

@test "manifest 补充核心文件并与内置清单去重" {
  tmp_script=$(mktemp /tmp/install.manifest.core.XXXXXX.sh)
  cat >"$tmp_script" <<EOF
set -euo pipefail
SCRIPT_PATH="$REPO_ROOT/install.sh"
LIB_PATH=\$(mktemp /tmp/install.manifest.core.lib.XXXXXX.sh)
sed -e '\$d' -e "s#/opt/vps_install_modules#\$REPO_ROOT#g" "\$SCRIPT_PATH" >"\$LIB_PATH"

readlink() { printf '%s\n' "$REPO_ROOT/install.sh"; }
source() {
  if [ "\$1" = "\$REPO_ROOT/utils.sh" ]; then
    builtin source "$REPO_ROOT/utils.sh"
    return 0
  fi
  builtin source "\$1"
}
source "\$LIB_PATH"
INSTALL_DIR="$REPO_ROOT"
declare -a core=("install.sh" "utils.sh" "config.json" "nginx.sh")
_manifest_union_into core install all
printf 'count=%s\n' "\${#core[@]}"
printf '%s\n' "\${core[@]}"
EOF
  run /bin/bash "$tmp_script"
  rm -f "$tmp_script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"count=4"* ]]
}

@test "manifest 派生 sidecar 清单可并入数组并跳过模板片段" {
  tmp_script=$(mktemp /tmp/install.sidecar.merge.XXXXXX.sh)
  cat >"$tmp_script" <<EOF
set -euo pipefail
SCRIPT_PATH="$REPO_ROOT/install.sh"
LIB_PATH=\$(mktemp /tmp/install.sidecar.merge.lib.XXXXXX.sh)
sed -e '\$d' -e "s#/opt/vps_install_modules#\$REPO_ROOT#g" "\$SCRIPT_PATH" >"\$LIB_PATH"

readlink() { printf '%s\n' "$REPO_ROOT/install.sh"; }
source() {
  if [ "\$1" = "\$REPO_ROOT/utils.sh" ]; then
    builtin source "$REPO_ROOT/utils.sh"
    return 0
  fi
  builtin source "\$1"
}
source "\$LIB_PATH"

# 造一个既含硬编码条目、又含新条目与模板片段的 manifest 视图
_manifest_module_files() {
  printf '%s\n' "lib/nginx_core.sh" "lib/only_in_manifest.sh" "templates/nginx/snippets/a.conf.tpl"
}
declare -a required=("lib/nginx_core.sh")
_manifest_union_sidecar_into required nginx
printf 'count=%s\n' "\${#required[@]}"
printf '%s\n' "\${required[@]}"
EOF
  run /bin/bash "$tmp_script"
  rm -f "$tmp_script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"count=2"* ]]
  [[ "$output" == *"lib/only_in_manifest.sh"* ]]
  [[ "$output" != *"snippets"* ]]
  # 已有条目不得重复
  [ "$(printf '%s\n' "$output" | grep -c "lib/nginx_core.sh")" -eq 1 ]
}
