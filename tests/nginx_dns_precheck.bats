#!/usr/bin/env bats

setup() {
	export REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
}

@test "dns precheck warns and continues when no A record" {
  tmp_script=$(mktemp /tmp/nginx.dns.precheck.empty.XXXXXX.sh)
  cat >"$tmp_script" <<"EOF"
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin"

SCRIPT_PATH="$REPO_ROOT/nginx.sh"
LIB_PATH=$(mktemp /tmp/nginx.dns.precheck.lib.XXXXXX.sh)
sed '$d' "$SCRIPT_PATH" >"$LIB_PATH"

realpath() { printf '%s\n' "$REPO_ROOT/nginx.sh"; }

source "$LIB_PATH"

log_message() { printf '%s\n' "$2"; }
get_vps_ip() { VPS_IP="1.2.3.4"; }
dig() { return 0; }

_check_dns_resolution "example.com"
EOF
  run /bin/bash "$tmp_script"
  rm -f "$tmp_script"
  [ "$status" -eq 0 ]
  [[ "$output" =~ DNS\ 解析失败 ]]
  [[ "$output" =~ 本机\ IP ]]
  [[ "$output" =~ 解析\ IP\ :\ 无 ]]
}

@test "dns precheck warns and continues on mismatched A record" {
  tmp_script=$(mktemp /tmp/nginx.dns.precheck.mismatch.XXXXXX.sh)
  cat >"$tmp_script" <<"EOF"
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin"

SCRIPT_PATH="$REPO_ROOT/nginx.sh"
LIB_PATH=$(mktemp /tmp/nginx.dns.precheck.lib.XXXXXX.sh)
sed '$d' "$SCRIPT_PATH" >"$LIB_PATH"

realpath() { printf '%s\n' "$REPO_ROOT/nginx.sh"; }

source "$LIB_PATH"

log_message() { printf '%s\n' "$2"; }
get_vps_ip() { VPS_IP="1.2.3.4"; }
dig() { printf '%s\n' "5.6.7.8"; return 0; }

_check_dns_resolution "example.com"
EOF
  run /bin/bash "$tmp_script"
  rm -f "$tmp_script"
  [ "$status" -eq 0 ]
  [[ "$output" =~ DNS\ 解析异常 ]]
  [[ "$output" =~ 本机\ IP ]]
  [[ "$output" =~ 解析\ IP ]]
}

@test "dns precheck only runs once per domain within one operation" {
  tmp_script=$(mktemp /tmp/nginx.dns.precheck.once.XXXXXX.sh)
  cat >"$tmp_script" <<"EOF"
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin"

SCRIPT_PATH="$REPO_ROOT/nginx.sh"
LIB_PATH=$(mktemp /tmp/nginx.dns.precheck.once.lib.XXXXXX.sh)
sed '$d' "$SCRIPT_PATH" >"$LIB_PATH"

realpath() { printf '%s\n' "$REPO_ROOT/nginx.sh"; }

source "$LIB_PATH"

log_message() { printf '%s\n' "$2"; }
get_vps_ip() { VPS_IP="1.2.3.4"; }
dig() { printf '%s\n' "1.2.3.4"; return 0; }
_prompt_update_cf_ips_if_missing() { return 1; }

tmpd=$(mktemp -d)
OP_ID="op-1"
_check_dns_resolution "example.com" >"$tmpd/1"
_check_dns_resolution "example.com" >"$tmpd/2"
OP_ID="op-2"
_check_dns_resolution "example.com" >"$tmpd/3"
printf 'first=%s\n' "$(grep -c '正在预检域名解析' "$tmpd/1" || true)"
printf 'second=%s\n' "$(grep -c '正在预检域名解析' "$tmpd/2" || true)"
printf 'third=%s\n' "$(grep -c '正在预检域名解析' "$tmpd/3" || true)"
rm -rf "$tmpd"
EOF
  run /bin/bash "$tmp_script"
  rm -f "$tmp_script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"first=1"* ]]
  [[ "$output" == *"second=0"* ]]
  [[ "$output" == *"third=1"* ]]
}

@test "issue certificate keeps OP_ID for dns precheck cache" {
  tmp_script=$(mktemp /tmp/nginx.dns.precheck.opid.XXXXXX.sh)
  cat >"$tmp_script" <<"EOF"
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin"

SCRIPT_PATH="$REPO_ROOT/nginx.sh"
LIB_PATH=$(mktemp /tmp/nginx.dns.precheck.opid.lib.XXXXXX.sh)
sed '$d' "$SCRIPT_PATH" >"$LIB_PATH"

realpath() { printf '%s\n' "$REPO_ROOT/nginx.sh"; }

source "$LIB_PATH"

log_message() { printf '%s\n' "$2"; }
get_vps_ip() { VPS_IP="1.2.3.4"; }
dig() { printf '%s\n' "1.2.3.4"; return 0; }
_prompt_update_cf_ips_if_missing() { return 1; }
_require_safe_path() { return 0; }

OP_ID="op-1"
cert=$(mktemp)
key=$(mktemp)
json=$(jq -n --arg c "$cert" --arg k "$key" \
  '{domain:"example.com", acme_validation_method:"reuse", cert_file:$c, key_file:$k}')
_issue_and_install_certificate "$json" >/dev/null 2>&1
printf 'op_id=%s\n' "$OP_ID"
rm -f "$cert" "$key"
EOF
  run /bin/bash "$tmp_script"
  rm -f "$tmp_script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"op_id=op-1"* ]]
}
