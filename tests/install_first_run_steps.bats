#!/usr/bin/env bats

# 首次安装引导块（install.sh 的 REAL_SCRIPT_PATH != FINAL_SCRIPT_PATH 段）的步骤编号输出。

setup() {
  REPO_ROOT="${BATS_TEST_DIRNAME%/tests}"
  TMP_DIR="$(mktemp -d /tmp/install.firstrun.XXXXXX)"
}

teardown() {
  rm -rf "$TMP_DIR"
}

# 造一个干净机器的 PATH：除 curl/jq/apt-get 外的系统命令都软链，apt-get 假安装 curl + jq
_make_minbin() {
  local dir="$1" d f b
  mkdir -p "$dir"
  for d in /usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin; do
    [ -d "$d" ] || continue
    for f in "$d"/*; do
      b="${f##*/}"
      case "$b" in curl|jq|apt-get) continue ;; esac
      [ -e "$dir/$b" ] || ln -s "$f" "$dir/$b" 2>/dev/null || true
    done
  done
  cat >"$dir/apt-get" <<'EOF'
#!/bin/bash
echo 'Get:1 http://deb.debian.org/debian bookworm InRelease' >&2
bin="$(cd "$(dirname "$0")" && pwd)"
for c in curl jq; do
	printf '#!/bin/sh\nexit 0\n' >"$bin/$c"
	chmod +x "$bin/$c"
done
exit 0
EOF
  chmod +x "$dir/apt-get"
}

@test "首次安装缺依赖时按 [n/总数] 编号输出步骤，apt 输出不再刷屏" {
  local dir="$TMP_DIR"
  mkdir -p "$dir/modules" "$dir/localbin"
  _make_minbin "$dir/minbin"
  sed -e "s#/opt/vps_install_modules#$dir/modules#g" \
      -e "s#^export PATH=.*#export PATH=\"$dir/minbin\"#" \
      -e "s#BIN_DIR=\"/usr/local/bin\"#BIN_DIR=\"$dir/localbin\"#" \
      "$REPO_ROOT/install.sh" >"$dir/install.sh"

  COLUMNS=60 run bash "$dir/install.sh" --help
  local out
  out="$(printf '%s' "$output" | sed 's/\x1b\[[0-9;]*m//g')"

  [ "$status" -eq 0 ]
  [[ "$out" == *"VPS-Kit 首次安装"* ]]
  [[ "$out" == *"[1/5] 核心依赖 · curl jq 已就绪"* ]]
  [[ "$out" == *"[2/5] 主程序 · install.sh"* ]]
  [[ "$out" == *"[3/5] 工具库 · utils.sh"* ]]
  [[ "$out" == *"[4/5] 配置文件 · config.json"* ]]
  [[ "$out" == *"[5/5] 快捷指令 · cc"* ]]
  [[ "$out" == *"✔ 安装完成，即将进入主菜单"* ]]
  [[ "$out" != *"Get:1"* ]]
}
