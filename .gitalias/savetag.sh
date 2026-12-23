#!/usr/bin/env bash
# FilePath    : dax-udf\.gitalias\savetag.sh
# Author      : jiaopengzi
# Blog        : https://jiaopengzi.com
# Copyright   : Copyright (c) 2026 by jiaopengzi, All Rights Reserved.
# Description : 按包同步更新日志中的版本, 发版前为当前 HEAD 创建并推送单个注释标签.

# 配置: git config --local alias.savetag '!bash ./.gitalias/savetag.sh'
# Git Bash 负责 Git 操作, PowerShell 7 校验包版本、函数锁和文档索引.
set -euo pipefail

# 输出用法和不同模式的写入范围.
usage() {
    cat <<'EOF'
git savetag <包名> --prepare
git savetag <包名> [--dry-run]

示例: git savetag JPZ.Str --dry-run
--prepare  提交前从包内 CHANGELOG.md 的首个版本标题 (如 ## 1.0.0) 同步清单版本.
--dry-run  核对当前 HEAD、包版本、函数锁、文档索引和本地及 origin 标签, 不写入.
只传包名时为当前 HEAD 创建并推送 <包名>/v<版本> 注释标签, 不提交文件、不推送分支.
推送成功后 publish-package 工作流自动发版, 也可在 Actions 中填写该标签手动运行.
EOF
}

# 只输出安全诊断, 不回显传输错误中的地址或凭据.
fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

# 读取 Git 输出, 出错时保留退出码用于诊断. 首参为失败说明, 其余为 Git 参数.
read_git() {
    local message=$1 result
    shift
    result=$(git "$@" 2>/dev/null) || fail "$message (Git 退出码 $?)."
    printf '%s' "$result"
}

# 只检查当前包, 允许其他包有独立的在途改动. 始终使用固定的源码提交.
assert_baseline() {
    local current changes
    current=$(read_git '无法读取 HEAD' rev-parse --verify HEAD)
    [[ "$current" == "$head" ]] || fail '执行期间 HEAD 已变化, 请重新核对.'
    changes=$(read_git '无法核对包目录' status --porcelain=v1 --untracked-files=all -- "$package/")
    [[ -z "$changes" ]] || fail "$package 目录存在未提交的改动, 请先审阅并处理."
}

# 预检与推送必须使用同一唯一目标. 在创建标签前后复核 origin, 避免误推到另一仓库.
read_origin() {
    local fetch push
    fetch=$(read_git '无法读取 origin' remote get-url --all origin)
    push=$(read_git '无法读取 origin 推送目标' remote get-url --push --all origin)
    [[ -n "$fetch" && "$fetch" != *$'\n'* && "$fetch" == "$push" ]] ||
        fail 'origin 必须使用同一唯一读取与推送目标.'
    printf '%s' "$push"
}

# 校验本地和远端精确引用. 仅将 Git 明确的无匹配返回码视为可用.
check_tag_available() {
    local code
    if git show-ref --verify --quiet "$tag_ref" >/dev/null 2>&1; then
        fail "本地标签已存在: $tag. 不会覆盖或重用."
    else
        code=$?
        ((code == 1)) || fail "无法核验本地标签 (Git 退出码 $code)."
    fi
    if git ls-remote --exit-code --refs origin "$tag_ref" >/dev/null 2>&1; then
        fail "远端标签已存在: $tag. 不会覆盖或重用."
    else
        code=$?
        ((code == 2)) || fail "无法核验远端标签 (Git 退出码 $code)."
    fi
}

# 标签创建后的失败可能涉及未知远端状态, 保留本地标签, 不自动重试或清理.
report_retained_tag() {
    if (($? != 0)); then
        printf '本地标签 %s 已保留, 请核验 origin 的标签状态后再处理.\n' "$tag" >&2
    fi
}

package=''
action=''
while (($#)); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --prepare|--dry-run)
            [[ -z "$action" ]] || fail '--prepare 和 --dry-run 只能选择一种且不可重复.'
            action=$1 ;;
        *)
            [[ -z "$package" && ${#1} -le 128 && "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*([.-][A-Za-z0-9_]+)*$ ]] ||
                fail '每次只能指定一个包名, 不接受路径或版本号. 请运行 git savetag -h.'
            package=$1 ;;
    esac
    shift
done
[[ -n "$package" ]] || { usage >&2; exit 1; }

repository=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd -- "$repository"
root=$(read_git '无法定位 Git 仓库' rev-parse --show-toplevel)
[[ "$(cd -- "$root" && pwd -P)" == "$repository" ]] || fail '脚本必须位于仓库根目录下的 .gitalias.'
command -v pwsh >/dev/null || fail '请先安装 PowerShell 7 (pwsh).'
spec=(pwsh -NoProfile -NonInteractive -File .gitalias/package-version.ps1 -Package "$package")

if [[ "$action" == --prepare ]]; then
    version=$("${spec[@]}" -Prepare) || exit 1
    printf '已准备 %s 的清单版本 %s. 请审阅并提交该包的更新日志、清单、源码、函数锁和文档.\n' "$package" "$version"
    exit 0
fi

head=$(read_git '请先提交需要打标签的源码' rev-parse --verify HEAD)
assert_baseline
version=$("${spec[@]}" -Commit "$head") || exit 1
tag="$package/v$version"
tag_ref="refs/tags/$tag"
git check-ref-format "$tag_ref" || fail '标签格式无效.'
origin=$(read_origin)
check_tag_available
assert_baseline
if [[ "$action" == --dry-run ]]; then
    printf 'DRY RUN: 将为提交 %s 创建注释标签 %s, 仅推送该标签到 origin.\n' "$head" "$tag"
    exit 0
fi

git tag --annotate --message "Release: $tag" -- "$tag" "$head" >/dev/null 2>&1 ||
    fail "创建本地注释标签失败 (Git 退出码 $?), 未执行推送."
trap report_retained_tag EXIT
assert_baseline
current_origin=$(read_origin)
[[ "$current_origin" == "$origin" ]] || fail '执行期间 origin 已变化, 未执行推送.'
# 固定标签对象, 防止推送时引用已被替换. 不附带其他包的标签或分支.
object=$(read_git '无法读取注释标签' rev-parse --verify "$tag_ref^{tag}")
actual=$(read_git '无法核验标签目标' rev-parse --verify "$object^{}")
[[ "$actual" == "$head" ]] || fail '本地标签目标已变化, 未执行推送.'
git push --no-follow-tags --recurse-submodules=no origin "$object:$tag_ref" >/dev/null 2>&1 ||
    fail "标签推送失败 (Git 退出码 $?)."
printf '已将注释标签 %s 推送到 origin, 对应提交 %s.\n' "$tag" "$head"
printf 'publish-package 工作流将自动发版. 如未运行, 请在 Actions 中填写标签 %s 手动运行.\n' "$tag"
