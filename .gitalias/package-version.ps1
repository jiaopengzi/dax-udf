# FilePath    : dax-udf\.gitalias\package-version.ps1
# Author      : jiaopengzi
# Blog        : https://jiaopengzi.com
# Copyright   : Copyright (c) 2026 by jiaopengzi, All Rights Reserved.
# Description : 从更新日志准备包版本, 或核对已提交的清单、函数锁及索引并按需生成发布文档.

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
    [string]$Commit,
    [Parameter(ParameterSetName = 'Verify')]
    [string]$ReleaseReadme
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

# 直接读取目标提交的 UTF-8 文本, 保留 README 的原有行尾和末尾换行.
function Read-CommitFile([string]$Path, [switch]$KeepBom) {
    $start = [Diagnostics.ProcessStartInfo]::new('git')
    $start.WorkingDirectory = $PWD.ProviderPath
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    foreach ($argument in 'cat-file', 'blob', ("${Commit}:$Path")) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $reader = [IO.StreamReader]::new($process.StandardOutput.BaseStream, [Text.UTF8Encoding]::new($false, $true), $false)
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "无法读取指定提交中的 $Path." }
        if (!$KeepBom) { $text = $text.TrimStart([char]0xFEFF) }
        return $text
    } finally {
        $process.Dispose()
    }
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
        $tree = git -c core.quotePath=false ls-tree -lr $Commit -- "$Package/" 2>$null
        if ($LASTEXITCODE -ne 0) { throw '无法核对指定提交的包目录.' }
        # 只接受 Git 中有内容的普通文件, 不跟随链接. 中文路径按 UTF-8 原样比对.
        $files = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($entry in $tree) {
            if ($entry -cmatch '^100(?:644|755) blob [0-9a-f]+ +[1-9][0-9]*\t(.+)$') { $null = $files.Add($Matches[1]) }
        }
        $lockPath = "$Package/functions.lock.json"
        $readmePath = "$Package/src/README.md"
        foreach ($path in $logPath, $manifestPath, $lockPath, $readmePath, "$Package/src/lib/functions.tmdl", "$Package/src/icon.png") {
            if (!$files.Contains($path)) { throw "指定提交缺少非空普通文件 $path." }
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
    if (!$Prepare) {
        . "$PSScriptRoot/package-functions.ps1"
        $links = Get-FunctionDocumentLinks $Package (Read-CommitFile $lockPath) $files
        $prefix = '../docs/functions/'
        if ($ReleaseReadme) {
            if ($env:GITHUB_REPOSITORY -cnotmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw '缺少有效的 GitHub 仓库名.' }
            $prefix = "https://github.com/$env:GITHUB_REPOSITORY/blob/$Commit/$Package/docs/functions/"
        }
        $readme = Resolve-FunctionIndex (Read-CommitFile $readmePath -KeepBom) $links $prefix
        if ($ReleaseReadme) {
            # 仅流水线提供此参数, 独占新建发布副本, 不可覆盖来源文件.
            $stream = [IO.File]::Open($ReleaseReadme, [IO.FileMode]::CreateNew)
            try { $stream.Write([Text.Encoding]::UTF8.GetBytes($readme)) } finally { $stream.Dispose() }
        }
    }
    [Console]::Write($version)
} catch {
    [Console]::Error.WriteLine("$Package - " + $_.Exception.Message)
    exit 1
}
