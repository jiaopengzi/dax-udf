# FilePath    : dax-udf\.gitalias\package-version.ps1
# Author      : jiaopengzi
# Blog        : https://jiaopengzi.com
# Copyright   : Copyright (c) 2026 by jiaopengzi, All Rights Reserved.
# Description : 从单包更新日志准备清单版本, 或核对指定 Git 提交中的包名和版本.

#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[A-Za-z_][A-Za-z0-9_]*([.-][A-Za-z0-9_]+)*$')]
    [string]$Package,
    [Parameter(Mandatory, ParameterSetName = 'Prepare')]
    [switch]$Prepare,
    [Parameter(Mandatory, ParameterSetName = 'Verify')]
    [ValidatePattern('^([0-9a-fA-F]{40}|[0-9a-fA-F]{64})$')]
    [string]$Commit
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$versionPattern = '[0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9]+)?'

# 从首个二级标题读取纯版本号, 拒绝重复版本和空说明. 送审与打标签使用同一份更新日志.
function Get-ChangelogVersion([string]$Text) {
    $markdown = $Text -replace '(?s)<!--.*?-->', ''
    $sections = [regex]::Split($markdown, '(?m)^##[ \t]+')
    if ($sections.Count -lt 2) { throw 'CHANGELOG.md 缺少版本章节.' }
    $title, $body = $sections[1] -split '\r?\n', 2
    $version = $title.Trim()
    if ($version -cnotmatch "\A$versionPattern\z") {
        throw 'CHANGELOG.md 首个二级标题只写版本号, 例如 ## 1.0.0 或 ## 1.1.0-beta1.'
    }
    if ($version.Length -gt 64) { throw '版本号超过 64 个字符.' }
    foreach ($older in ($sections | Select-Object -Skip 2)) {
        if (($older -split '\r?\n', 2)[0].Trim() -ceq $version) {
            throw "CHANGELOG.md 版本 $version 的章节重复."
        }
    }
    if ([string]::IsNullOrWhiteSpace(($body -replace '(?m)^#{3,6}[ \t]+.*$', ''))) {
        throw 'CHANGELOG.md 最新章节的变更说明不能为空.'
    }
    return $version
}

# 使用 JSON 解析器确认顶层字段唯一且类型正确, 避免重复键掩盖错误的包名或版本.
function Get-ManifestVersion([string]$Text) {
    $json = [Text.Json.JsonDocument]::Parse($Text)
    try {
        $fields = @($json.RootElement.EnumerateObject() | ForEach-Object { $_.Name })
        foreach ($key in 'id', 'version') {
            if (@($fields -ceq $key).Count -ne 1 -or $json.RootElement.GetProperty($key).ValueKind -ne 'String') {
                throw "manifest.daxlib 必须包含唯一的字符串字段 $key."
            }
        }
        if ($json.RootElement.GetProperty('id').GetString() -cne $Package) {
            throw 'manifest.daxlib 的 id 与指定包名不一致, 请核对大小写.'
        }
        $version = $json.RootElement.GetProperty('version').GetString()
        if ($version.Length -gt 64 -or $version -cnotmatch "\A$versionPattern\z") {
            throw 'manifest.daxlib 的版本格式无效.'
        }
        return $version
    } finally {
        $json.Dispose()
    }
}

# 只替换版本值, 保留 JSON 排版、换行、编码和其他字段. 同版本不写文件.
function Set-ManifestVersion([string]$Path, [string]$Text, [string]$Version, [string]$LogText) {
    $tokens = [regex]::Matches($Text, '(?<="version"\s*:\s*")[^"]*(?=")')
    if ($tokens.Count -ne 1) { throw '无法唯一定位清单中的 version 字段.' }
    $updated = $Text.Remove($tokens[0].Index, $tokens[0].Length).Insert($tokens[0].Index, $Version)
    if ((Get-ManifestVersion $updated) -cne $Version) { throw '准备清单版本失败.' }
    $temp = Join-Path (Split-Path $Path) ([IO.Path]::GetRandomFileName())
    try {
        $bom = [IO.File]::ReadAllBytes($Path)[0] -eq 0xef
        [IO.File]::WriteAllText($temp, $updated, [Text.UTF8Encoding]::new($bom))
        if ([IO.File]::ReadAllText($Path) -cne $Text -or [IO.File]::ReadAllText($logPath) -cne $LogText) {
            throw '准备期间清单或更新日志已变化, 请重新核对.'
        }
        [IO.File]::Move($temp, $Path, $true)
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

# 固定从目标提交读取, 即使索引与工作区内容不同也不将未提交内容用于打标签.
function Read-CommitFile([string]$Path) {
    $lines = git cat-file blob ($Commit + ":" + $Path) 2>$null
    if ($LASTEXITCODE -ne 0) { throw "无法读取指定提交中的 $Path." }
    return $lines -join [Environment]::NewLine
}

try {
    $logPath = "$Package/CHANGELOG.md"
    $manifestPath = "$Package/src/manifest.daxlib"
    if ($Prepare) {
        foreach ($path in $Package, "$Package/src", $logPath, $manifestPath) {
            $item = Get-Item -LiteralPath $path -Force
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "不能通过链接准备版本: $path." }
        }
        $log = [IO.File]::ReadAllText($logPath)
        $manifest = [IO.File]::ReadAllText($manifestPath)
    } else {
        $tree = git ls-tree -r $Commit -- "$Package/" 2>$null
        if ($LASTEXITCODE -ne 0) { throw '无法核对指定提交的包目录.' }
        foreach ($path in $logPath, $manifestPath, "$Package/src/lib/functions.tmdl", "$Package/src/README.md", "$Package/src/icon.png") {
            if (!($tree -cmatch ('^100(?:644|755) blob [0-9a-f]+\t' + [regex]::Escape($path) + '$'))) {
                throw "指定提交缺少普通文件 $path."
            }
        }
        $log = Read-CommitFile $logPath
        $manifest = Read-CommitFile $manifestPath
    }
    $version = Get-ChangelogVersion $log
    $declared = Get-ManifestVersion $manifest
    if ($declared -cne $version) {
        if (!$Prepare) { throw "清单版本 $declared 与更新日志 $version 不一致, 请先运行 git savetag $Package --prepare 并提交." }
        Set-ManifestVersion $manifestPath $manifest $version $log
    }
    [Console]::Write($version)
} catch {
    [Console]::Error.WriteLine("$Package - " + $_.Exception.Message)
    exit 1
}
