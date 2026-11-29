#!/usr/bin/env bash

_nginx_conf_snapshot_file() {
	local name="${1:-}"
	local type="${2:-http}"
	if [ -z "$name" ]; then return 1; fi
	printf '%s\n' "${CONF_BACKUP_DIR}/${type}_${name}_$(date +%Y%m%d_%H%M%S).conf.bak"
}

snapshot_nginx_conf() {
	local src_conf="${1:-}"
	local name="${2:-}"
	local type="${3:-http}"
	if [ -z "$src_conf" ] || [ -z "$name" ]; then return "$ERR_CFG_INVALID_ARGS"; fi
	if ! _require_safe_path "$src_conf" "配置快照"; then return 1; fi
	if [ ! -f "$src_conf" ]; then return 0; fi
	local snap
	snap=$(_nginx_conf_snapshot_file "$name" "$type") || return 1
	mkdir -p "$CONF_BACKUP_DIR"
	cp "$src_conf" "$snap"
	_cleanup_conf_backups "$name" "$type"
}

_cleanup_conf_backups() {
	local name="${1:-}"
	local type="${2:-http}"
	if [ -z "$name" ]; then return 0; fi
	local keep="$CONF_BACKUP_KEEP"
	local remove_count=0
	local i
	local -a backups=()
	if ! [[ "$keep" =~ ^[0-9]+$ ]] || [ "$keep" -lt 1 ]; then keep=10; fi
	shopt -s nullglob
	backups=("$CONF_BACKUP_DIR/${type}_${name}_"*.conf.bak)
	shopt -u nullglob
	if [ "${#backups[@]}" -le "$keep" ]; then return 0; fi
	remove_count=$((${#backups[@]} - keep))
	for ((i = 0; i < remove_count; i++)); do
		if _require_safe_path "${backups[i]}" "清理配置备份"; then
			rm -f -- "${backups[i]}" 2>/dev/null || true
		fi
	done
}

_get_latest_conf_backup() {
	local name="${1:-}"
	local type="${2:-http}"
	local latest_idx=0
	local -a backups=()
	if [ -z "$name" ]; then return 1; fi
	shopt -s nullglob
	backups=("$CONF_BACKUP_DIR/${type}_${name}_"*.conf.bak)
	shopt -u nullglob
	if [ "${#backups[@]}" -eq 0 ]; then return 1; fi
	latest_idx=$((${#backups[@]} - 1))
	printf '%s\n' "${backups[$latest_idx]}"
}

_apply_nginx_conf_with_validation() {
	local temp_conf="${1:-}"
	local target_conf="${2:-}"
	local name="${3:-}"
	local type="${4:-http}"
	local skip_test="${5:-false}"
	local rollback_owner="${6:-render}"
	if [ -z "$temp_conf" ] || [ -z "$target_conf" ] || [ -z "$name" ]; then return "$ERR_CFG_INVALID_ARGS"; fi
	if ! _require_safe_path "$target_conf" "配置写入"; then return "$ERR_CFG_INVALID_ARGS"; fi
	if [ "${DRY_RUN:-false}" = "true" ]; then
		log_message INFO "[DRY-RUN] 跳过配置应用: ${target_conf}"
		return 0
	fi
	if [ ! -f "$temp_conf" ] || [ ! -s "$temp_conf" ]; then
		log_message ERROR "配置写入失败: 临时配置不存在或为空。"
		return "$ERR_CFG_INVALID_ARGS"
	fi
	if grep -q '\\n' "$temp_conf" 2>/dev/null; then
		rm -f "$temp_conf"
		log_message ERROR "检测到非法字面量 \\n，已拒绝写入。"
		return "$ERR_CFG_VALIDATE"
	fi
	# shellcheck disable=SC2016
	if grep -Fq '\$cf_ip' "$temp_conf" 2>/dev/null; then
		rm -f "$temp_conf"
		log_message ERROR "$(printf '检测到非法转义变量 \\$cf_ip，已拒绝写入。')"
		return "$ERR_CFG_VALIDATE"
	fi
	if [ -f "$target_conf" ] && cmp -s "$temp_conf" "$target_conf"; then
		log_message INFO "配置未变化，跳过写入与重载: $target_conf"
		rm -f "$temp_conf"
		return 0
	fi
	_tx_emit_marker "APPLY_STAGE" "target=${target_conf}, owner=${rollback_owner}"
	snapshot_nginx_conf "$target_conf" "$name" "$type" || true
	mv "$temp_conf" "$target_conf"
	_tx_emit_marker "APPLY_PROMOTE" "target=${target_conf}"
	_mark_nginx_conf_changed
	if [ "$skip_test" != "true" ]; then
		local test_output=""
		local test_rc=0
		test_output=$(nginx -t 2>&1) || test_rc=$?
		if [ "$test_rc" -eq 0 ]; then
			_tx_emit_marker "APPLY_VERIFY_OK" "target=${target_conf}"
			_nginx_store_test_result 0
			chmod 640 "$target_conf" || true
			return 0
		fi
		_tx_emit_marker "APPLY_VERIFY_FAILED" "target=${target_conf}, owner=${rollback_owner}" "ERROR"

		local rollback_conf=""
		if [ "$rollback_owner" = "render" ]; then
			rollback_conf=$(_get_latest_conf_backup "$name" "$type" || true)
			if [ -n "$rollback_conf" ] && [ -f "$rollback_conf" ]; then
				cp "$rollback_conf" "$target_conf"
			else
				rm -f "$target_conf"
			fi
			_mark_nginx_conf_changed
		else
			_tx_emit_marker "RENDER_VALIDATE_FAILED" "rollback_owner=transaction, conf=${target_conf}" "ERROR"
		fi
		_nginx_store_test_result 1
		nginx -t >/dev/null 2>&1 || true
		if [ "$rollback_owner" = "render" ]; then
			log_message ERROR "Nginx 配置检查失败,已回滚 (snapshot: ${rollback_conf:-none})"
		else
			log_message ERROR "Nginx 配置检查失败,交由事务层回滚 (snapshot: skipped)"
		fi
		if [ -n "$test_output" ]; then
			printf '%s\n' "$test_output" >&2
		fi
		return "$ERR_CFG_VALIDATE"
	fi
	chmod 640 "$target_conf" || true
	return 0
}

# WebSocket 升级需要的 $connection_upgrade 必须定义在 http 级。
# 站点配置落在 ${NGINX_HTTP_CONF_DIR}/<domain>.conf 并被主配置的 http 块 include，
# 因此把 map 单独写入 ${NGINX_HTTP_CONF_DIR}/00-upgrade-map.conf（字母序最先加载）。
# 返回 0 表示 map 已可用；非 0 表示不可用，调用方须退回写死 "upgrade" 的兼容模式。
_ensure_connection_upgrade_map() {
	local conf_dir="${NGINX_HTTP_CONF_DIR:-/etc/nginx/conf.d}"
	local map_file="${conf_dir}/00-upgrade-map.conf"

	if [ -f "$map_file" ]; then
		# 已有同名文件：只在确实定义了 $connection_upgrade 时认可，避免覆盖用户自定义内容
		if grep -q 'connection_upgrade' "$map_file" 2>/dev/null; then
			return 0
		fi
		log_message WARN "已存在 ${map_file} 但未定义 \$connection_upgrade，保留该文件并退回兼容模式。"
		return 1
	fi

	if ! _require_safe_path "$map_file" "写入 WebSocket 升级映射"; then
		return 1
	fi
	mkdir -p "$conf_dir" 2>/dev/null || true

	local tmp_file
	tmp_file=$(mktemp "${map_file}.tmp.XXXXXX" 2>/dev/null) || return 1
	{
		printf '%s\n' "# 由 vps-kit-mcp 自动生成：WebSocket 升级映射，请勿手动修改"
		printf '%s\n' "# 普通请求 Connection 置空，升级请求置 upgrade，避免普通流量携带 Connection: upgrade"
		printf '%s\n' 'map $http_upgrade $connection_upgrade {'
		printf '%s\n' '    default upgrade;'
		printf '%s\n' "    ''      close;"
		printf '%s\n' '}'
	} >"$tmp_file" || { rm -f "$tmp_file"; return 1; }
	chmod 644 "$tmp_file" 2>/dev/null || true
	mv "$tmp_file" "$map_file" || { rm -f "$tmp_file"; return 1; }

	# 写入后立即校验整份配置：失败则撤销，避免留下引用未定义变量的坏文件
	if ! nginx -t >/dev/null 2>&1; then
		rm -f "$map_file"
		log_message ERROR "写入 ${map_file} 后 nginx 配置校验失败，已撤销该文件。"
		return 1
	fi
	return 0
}

_build_proxy_common_directives() {
	local proxy_host_header="${1:-\$host}"
	local upstream_scheme="${2:-http}"
	# 第 3 参为连接头模式：map 用 $connection_upgrade；其余情况写死 "upgrade" 兼容
	local connection_mode="${3:-upgrade}"
	local connection_value='"upgrade"'
	local ssl_server_name_line=""
	if [ "$connection_mode" = "map" ]; then
		connection_value='$connection_upgrade'
	fi
	if [ "$upstream_scheme" = "https" ]; then
		ssl_server_name_line=' proxy_ssl_server_name on;'
	fi
	cat <<EOF
        proxy_set_header Host ${proxy_host_header}; proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for; proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_http_version 1.1; proxy_set_header Upgrade \$http_upgrade; proxy_set_header Connection ${connection_value};${ssl_server_name_line}
        proxy_read_timeout 600s; proxy_send_timeout 600s;
EOF
}

_resolve_http_proxy_pass_target() {
	local target_type="${1:-}"
	local target_value="${2:-}"

	if [ -z "$target_value" ] || [ "$target_value" = "null" ]; then
		log_message ERROR "HTTP 上游目标为空。"
		return 1
	fi

	case "$target_type" in
	"" | local_port | docker)
		if _is_valid_port "$target_value"; then
			printf 'http://127.0.0.1:%s\n' "$target_value"
			return 0
		fi
		;;
	remote_host)
		if _is_valid_target "$target_value"; then
			printf 'http://%s\n' "$target_value"
			return 0
		fi
		;;
	remote_url)
		if [[ "$target_value" =~ ^https?:// ]] && _is_valid_http_backend_target "$target_value"; then
			printf '%s\n' "$target_value"
			return 0
		fi
		;;
	esac

	if _is_valid_port "$target_value"; then
		printf 'http://127.0.0.1:%s\n' "$target_value"
		return 0
	fi
	if _is_valid_target "$target_value"; then
		printf 'http://%s\n' "$target_value"
		return 0
	fi
	if [[ "$target_value" =~ ^https?:// ]] && _is_valid_http_backend_target "$target_value"; then
		printf '%s\n' "$target_value"
		return 0
	fi

	log_message ERROR "HTTP 上游目标无效: ${target_value}"
	return 1
}

_render_proxy_location_block() {
	local location_expr="${1:-/}"
	local proxy_pass_target="${2:-}"
	local guard_token="${3:-}"
	local proxy_host_override="${4:-}"
	local connection_mode="${5:-${_NGINX_CONNECTION_UPGRADE_MODE:-upgrade}}"
	local guard_line=""
	local upstream_scheme="http"
	if [[ "$proxy_pass_target" =~ ^https:// ]]; then
		upstream_scheme="https"
	fi
	if [ -n "$guard_token" ]; then
		# shellcheck disable=SC2016
		printf -v guard_line '        if ($http_x_oenmcp_token != "%s") { return 403; }' "$guard_token"
	fi
	cat <<EOF
    location ${location_expr} {
${guard_line}
        proxy_pass ${proxy_pass_target};
$(_build_proxy_common_directives "$proxy_host_override" "$upstream_scheme" "$connection_mode")
    }
EOF
}

_write_and_enable_nginx_config() {
	local domain="${1:-}"
	local json="${2:-}"
	local conf="$NGINX_HTTP_CONF_DIR/$domain.conf"
	if ! _require_valid_domain "$domain"; then return 1; fi
	if ! _require_safe_path "$conf" "配置写入"; then return 1; fi
	if [ -z "$json" ]; then
		log_message ERROR "配置生成失败: 传入 JSON 为空。"
		return 1
	fi
	local target_type port cert key max_body custom_cfg cf_strict mcp_path mcp_token proxy_host_override proxy_pass_target
	target_type=$(jq -r '.type // empty' <<<"$json" 2>/dev/null || true)
	port=$(jq -r '.resolved_port // empty' <<<"$json" 2>/dev/null || true)
	cert=$(jq -r '.cert_file // empty' <<<"$json" 2>/dev/null || true)
	key=$(jq -r '.key_file // empty' <<<"$json" 2>/dev/null || true)
	max_body=$(jq -r '.client_max_body_size // empty' <<<"$json" 2>/dev/null || true)
	custom_cfg=$(jq -r '.custom_config // empty' <<<"$json" 2>/dev/null || true)
	cf_strict=$(jq -r '.cf_strict_mode // "n"' <<<"$json" 2>/dev/null || true)
	mcp_path=$(jq -r '.mcp_protect_path // empty' <<<"$json" 2>/dev/null || true)
	mcp_token=$(_resolve_mcp_token_from_json "$json" "$domain" 2>/dev/null || true)
	proxy_host_override=$(jq -r '.proxy_host_override // empty' <<<"$json" 2>/dev/null || true)
	if [ -z "$port" ] || [ -z "$cert" ] || [ -z "$key" ]; then
		log_message ERROR "配置生成失败: 关键字段缺失(端口/证书/密钥)。"
		return 1
	fi
	if [ "$port" == "cert_only" ]; then return 0; fi
	if ! proxy_pass_target=$(_resolve_http_proxy_pass_target "$target_type" "$port"); then return 1; fi

	if ! _require_safe_path "$cert" "证书文件"; then return 1; fi
	if ! _require_safe_path "$key" "密钥文件"; then return 1; fi
	local body_cfg=""
	local normalized_max_body=""
	local body_from_field="false"
	if [ -n "$max_body" ] && [ "$max_body" != "null" ]; then
		normalized_max_body=$(_normalize_max_body_size "$max_body" 2>/dev/null || true)
		if [ -z "$normalized_max_body" ]; then
			log_message ERROR "client_max_body_size 值无效: ${max_body}"
			return 1
		fi
		body_cfg="client_max_body_size ${normalized_max_body};"
		body_from_field="true"
	fi
	if [ -z "$body_cfg" ]; then
		body_cfg="client_max_body_size 0;"
	fi
	if [ -n "$mcp_path" ] && ! _is_valid_location_path "$mcp_path"; then
		log_message ERROR "MCP 接口路径无效: ${mcp_path}"
		return 1
	fi
	if [ -n "$mcp_token" ] && ! _is_valid_mcp_token "$mcp_token"; then
		log_message ERROR "MCP Token 无效: 仅允许安全字符且长度 16-128"
		return 1
	fi
	if [ -n "$mcp_path" ] && [ -z "$mcp_token" ]; then
		log_message ERROR "MCP 接口路径已配置但 Token 为空。"
		return 1
	fi
	if [ -n "$mcp_token" ] && [ -z "$mcp_path" ]; then
		log_message ERROR "MCP Token 已配置但接口路径为空。"
		return 1
	fi
	if [ -n "$proxy_host_override" ] && ! _is_valid_proxy_host_override "$proxy_host_override"; then
		log_message ERROR "Host 头覆盖值无效: ${proxy_host_override}"
		return 1
	fi
	if [ "${DRY_RUN:-false}" = "true" ]; then
		log_message INFO "[DRY-RUN] 跳过站点配置写入: ${domain}"
		return 0
	fi
	# WebSocket 连接头：优先使用 http 级 map，避免普通请求被标 Connection: upgrade；
	# map 不可用时退回写死的 "upgrade"，保证生成出的配置始终能通过 nginx -t。
	local _NGINX_CONNECTION_UPGRADE_MODE="upgrade"
	if _ensure_connection_upgrade_map; then
		_NGINX_CONNECTION_UPGRADE_MODE="map"
	fi

	local mcp_protect_cfg=""
	if [ -n "$mcp_path" ] && [ -n "$mcp_token" ]; then
		mcp_protect_cfg="$(_render_proxy_location_block "= ${mcp_path}" "$proxy_pass_target" "$mcp_token" "$proxy_host_override")
$(_render_proxy_location_block "^~ ${mcp_path}/" "$proxy_pass_target" "$mcp_token" "$proxy_host_override")"
	fi
	local extra_cfg=""
	local custom_cfg_effective="$custom_cfg"
	if [ -n "$custom_cfg" ] && [ "$custom_cfg" != "null" ]; then
		if printf '%s\n' "$custom_cfg" | grep -Eq '^[[:space:]]*client_max_body_size[[:space:]]+'; then
			if [ "$body_from_field" = "true" ]; then
				custom_cfg_effective=$(printf '%s\n' "$custom_cfg" | awk '
          {
            line=$0
            trimmed=line
            sub(/^[ \t]+/, "", trimmed)
            if (trimmed ~ /^client_max_body_size[ \t]+/) next
            print line
          }
        ')
				if ! printf '%s\n' "$custom_cfg_effective" | grep -q '[^[:space:]]'; then
					custom_cfg_effective=""
				fi
				log_message INFO "检测到 custom_config 中的 client_max_body_size，已以字段值为准。"
			else
				body_cfg=""
			fi
		fi
	fi
	if [ -n "$custom_cfg_effective" ] && [ "$custom_cfg_effective" != "null" ]; then
		if _is_valid_custom_directive_silent "$custom_cfg_effective"; then
			extra_cfg="$custom_cfg_effective"
		else
			local custom_as_max_body=""
			custom_as_max_body=$(_normalize_max_body_size "$custom_cfg_effective" 2>/dev/null || true)
			if [ -z "$body_cfg" ] && [ -n "$custom_as_max_body" ]; then
				body_cfg="client_max_body_size ${custom_as_max_body};"
				log_message WARN "检测到旧格式 custom_config 中的请求体大小配置，已自动迁移。"
			else
				log_message WARN "检测到无效 custom_config，已忽略以防止 Nginx 配置损坏。"
			fi
		fi
	fi
	local cf_strict_cfg=""
	if [ "$cf_strict" == "y" ]; then
		if [ ! -f "/etc/nginx/conf.d/cf_geo.conf" ]; then
			_update_cloudflare_ips || true
		fi
		if [ -f "/etc/nginx/conf.d/cf_geo.conf" ]; then
			cf_strict_cfg=$'\n    if ($cf_ip = 0) { return 444; }'
		else
			log_message WARN "Cloudflare 严格防御依赖项缺失(cf_geo.conf)，本次已跳过严格防御指令。"
		fi
	fi

	if [[ -z "$port" || "$port" == "null" ]]; then
		log_message ERROR "端口为空,请检查项目配置。"
		return 1
	fi
	get_vps_ip

	# http2 写法按 nginx 版本自适应：>= 1.25.1 用独立指令，否则用旧 listen 写法；版本未知时回退旧写法（新旧都兼容）
	local http2_listen_opt="" http2_directive=""
	if _nginx_supports_http2_directive; then
		http2_directive="    http2 on;"
	else
		http2_listen_opt=" http2"
	fi

	local temp_conf
	temp_conf=$(mktemp "${conf}.tmp.XXXXXX")
	cat >"$temp_conf" <<EOF
server {
    listen 80; $([[ -n "$VPS_IPV6" ]] && printf '%s' "listen [::]:80;")
    server_name ${domain};
    location /.well-known/acme-challenge/ { root ${NGINX_WEBROOT_DIR}; }
    location / { return 301 https://\$host\$request_uri; }
}
server {
    listen 443 ssl${http2_listen_opt}; $([[ -n "$VPS_IPV6" ]] && printf '%s' "listen [::]:443 ssl${http2_listen_opt};")
${http2_directive}
    server_name ${domain};
    ssl_certificate ${cert}; ssl_certificate_key ${key};
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ecdh_curve X25519:prime256v1:secp384r1;
    ssl_ciphers 'TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256:ECDHE+AESGCM:ECDHE+CHACHA20';
    add_header Strict-Transport-Security "max-age=31536000;" always;
    ${body_cfg}${cf_strict_cfg}
    ${extra_cfg}
${mcp_protect_cfg}
$(_render_proxy_location_block "/" "$proxy_pass_target" "" "$proxy_host_override")
}
EOF
	local skip_test="false"
	# 回滚归属由调用方显式传入（第 3 参），默认 render；不再依赖动态作用域
	local rollback_owner="${3:-render}"
	if [ "${SKIP_NGINX_TEST_IN_APPLY:-false}" = "true" ]; then skip_test="true"; fi
	_apply_nginx_conf_with_validation "$temp_conf" "$conf" "$domain" "http" "$skip_test" "$rollback_owner"
	local apply_ret=$?
	if [ $apply_ret -ne 0 ]; then
		return $apply_ret
	fi
	chmod 640 "$conf" 2>/dev/null || true
	if ! _health_check_nginx_config "$domain"; then
		_tx_emit_marker "POST_VERIFY_FAILED" "domain=${domain}, owner=${rollback_owner}" "ERROR"
		if [ "$rollback_owner" = "render" ]; then
			local rollback_conf
			rollback_conf=$(_get_latest_conf_backup "$domain" "http" || true)
			if [ -n "$rollback_conf" ] && [ -f "$rollback_conf" ]; then
				cp "$rollback_conf" "$conf"
				_nginx_config_changed
				control_nginx_reload_if_needed || true
				log_message ERROR "健康检查失败,已回滚配置 (snapshot: ${rollback_conf:-none})"
			else
				log_message ERROR "健康检查失败且无可用快照: $domain"
			fi
		else
			_tx_emit_marker "HEALTHCHECK_FAILED" "rollback_owner=transaction, domain=${domain}" "ERROR"
			log_message ERROR "健康检查失败,交由事务层回滚: $domain"
		fi
		return "$ERR_CFG_VALIDATE"
	fi
	_tx_emit_marker "POST_VERIFY_OK" "domain=${domain}"
}

_remove_and_disable_nginx_config() {
	local domain="${1:-}"
	if ! _require_valid_domain "$domain"; then return 1; fi
	if ! _require_safe_path "$NGINX_HTTP_CONF_DIR/${domain}.conf" "删除"; then return 1; fi
	rm -f "$NGINX_HTTP_CONF_DIR/${domain}.conf"
}
