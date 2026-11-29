# vps-kit-mcp 开发任务入口
# 用法：make / make test / make test-ci / make lint

SHELL := /bin/bash

.DEFAULT_GOAL := help
.PHONY: help test test-ci lint

help:
	@echo "make test     跑全部 Bats 用例（含依赖宿主环境的用例，本地全量验证用）"
	@echo "make test-ci  跑 CI 子集（跳过 tests/ci-skip.list 里的既有失败文件）"
	@echo "make lint     shellcheck（error 级）+ 全部 .sh 的 bash 语法检查"

test:
	bats tests

test-ci:
	@mapfile -t files < <(ls tests/*.bats | grep -vxF -f tests/ci-skip.list || true); \
	echo "CI 子集：$${#files[@]} 个文件"; \
	bats "$${files[@]}"

lint:
	@mapfile -t sh < <(git ls-files '*.sh' | grep -v '^tests/'); \
	echo "shellcheck：$${#sh[@]} 个文件（error 级）"; \
	shellcheck -S error "$${sh[@]}"; \
	for f in "$${sh[@]}"; do bash -n "$$f" || exit 1; done; \
	echo "语法检查通过"
