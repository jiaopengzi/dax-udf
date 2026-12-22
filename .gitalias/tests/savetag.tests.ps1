# FilePath    : dax-udf\.gitalias\tests\savetag.tests.ps1
# Author      : jiaopengzi
# Blog        : https://jiaopengzi.com
# Copyright   : Copyright (c) 2026 by jiaopengzi, All Rights Reserved.
# Description : 通过隔离的 Git 工作仓库与本地裸仓库验证按包准备版本、预览和推送标签.

#Requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$source = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$sandbox = Join-Path $temp ('dax-udf-savetag-' + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $sandbox 'source repo'
$origin = Join-Path $sandbox 'origin.git'

<# .SYNOPSIS 在隔离目录运行 Git, 返回标准输出. Reject 表示预期失败, 退出码不符时抛错. #>
function Invoke-FixtureGit([string]$Directory, [string[]]$Arguments, [switch]$Reject) {
    $start = [Diagnostics.ProcessStartInfo]::new('git')
    $start.WorkingDirectory = $Directory
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $start.StandardErrorEncoding = [Text.Encoding]::UTF8
    foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }
    # 屏蔽调用方的 Git 仓库、索引和 URL 重写配置, 仅允许本地文件传输.
    foreach ($key in @($start.Environment.Keys)) {
        if ($key -like 'GIT_*') { $null = $start.Environment.Remove($key) }
    }
    $start.Environment['GIT_CONFIG_NOSYSTEM'] = '1'
    $start.Environment['GIT_CONFIG_GLOBAL'] = Join-Path $sandbox 'empty.gitconfig'
    $start.Environment['GIT_ALLOW_PROTOCOL'] = 'file'
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        if (($process.ExitCode -ne 0) -ne $Reject.IsPresent) {
            throw "git $Arguments 退出码 $($process.ExitCode). $($stdout.Result) $($stderr.Result)"
        }
        return $stdout.Result.Trim()
    } finally {
        $process.Dispose()
    }
}

<# .SYNOPSIS 按场景名报告检查结果, 断言失败时立即停止. #>
function Assert-TagTest([bool]$Condition, [string]$Name) {
    if (!$Condition) { throw "FAIL $Name" }
    Write-Host "PASS $Name"
}

<# .SYNOPSIS 仅提交临时仓库中的测试数据, 返回该次提交的完整 SHA, Git 失败时抛错. #>
function Save-FixtureRevision([string]$Message) {
    $null = Invoke-FixtureGit $repo @('add', '--', '.')
    $null = Invoke-FixtureGit $repo @('commit', '-qm', $Message)
    return Invoke-FixtureGit $repo @('rev-parse', 'HEAD')
}

<# .SYNOPSIS 记录两包更新日志的字节摘要、当前 HEAD 及可达提交数, 读取失败时抛错. #>
function Get-FixtureHistory {
    $logs = (Get-FileHash -LiteralPath $strLog, $colorLog).Hash
    $count = Invoke-FixtureGit $repo @('rev-list', '--all', '--count')
    $head = if ($count -ceq '0') { 'unborn' } else { Invoke-FixtureGit $repo @('rev-parse', 'HEAD') }
    return "$logs $head $count"
}

<# .SYNOPSIS 检查本地与远端的同名标签都是指向预期提交的注释标签, 不匹配时抛错. #>
function Assert-PackageTag([string]$Tag, [string]$Commit) {
    foreach ($directory in $repo, $origin) {
        $kind = Invoke-FixtureGit $directory @('cat-file', '-t', "refs/tags/$Tag")
        $target = Invoke-FixtureGit $directory @('rev-parse', "refs/tags/$Tag^{}")
        Assert-TagTest ($kind -ceq 'tag' -and $target -ceq $Commit) "$(Split-Path $directory -Leaf) 的 $Tag 指向预期提交"
    }
}

$null = New-Item -ItemType Directory -Path $sandbox
try {
    $null = Invoke-FixtureGit $sandbox @('init', '-q', '--bare', '--template=', $origin)
    $null = Invoke-FixtureGit $sandbox @('init', '-q', '-b', 'main', '--template=', $repo)
    foreach ($setting in @(
        @('user.name', 'Tag Test'), @('user.email', 'tag@example.invalid'),
        @('core.autocrlf', 'true'), @('push.followTags', 'true'),
        @('alias.savetag', '!bash ./.gitalias/savetag.sh')
    )) {
        $null = Invoke-FixtureGit $repo @('config', '--local', $setting[0], $setting[1])
    }
    Copy-Item -LiteralPath (Join-Path $source '.gitalias') -Destination $repo -Recurse
    Copy-Item -LiteralPath (Join-Path $source '.gitattributes') -Destination $repo
    foreach ($package in 'JPZ.Str', 'JPZ.Color') {
        $folder = Join-Path $repo $package
        $null = New-Item -ItemType Directory -Path $folder
        Copy-Item -LiteralPath (Join-Path $source "$package/src") -Destination $folder -Recurse
        $manifest = Join-Path $folder 'src/manifest.daxlib'
        $json = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
        $json.version = if ($package -ceq 'JPZ.Str') { '1.0.0' } else { '1.1.0' }
        [IO.File]::WriteAllText($manifest, ($json | ConvertTo-Json -Depth 20) + "`n")
        # 正式版本与同前缀的预发行版本是不同章节.
        $log = "# $package 更新日志`n`n## 1.1.0`n`n- 新功能.`n`n## 1.1.0-rc1`n`n- 预发行.`n`n## 1.0.0`n`n- 首版.`n"
        [IO.File]::WriteAllText((Join-Path $folder 'CHANGELOG.md'), $log)
    }

    # 在没有 HEAD 和 origin 时, 从子目录运行准备命令, 保留另一包及已有暂存内容.
    $str = Join-Path $repo 'JPZ.Str/src/manifest.daxlib'
    $color = Join-Path $repo 'JPZ.Color/src/manifest.daxlib'
    $strLog = Join-Path $repo 'JPZ.Str/CHANGELOG.md'
    $colorLog = Join-Path $repo 'JPZ.Color/CHANGELOG.md'
    $original = [IO.File]::ReadAllText($str)
    $other = [IO.File]::ReadAllText($color)
    $null = Invoke-FixtureGit $repo @('add', '--', 'JPZ.Color')
    $index = Invoke-FixtureGit $repo @('ls-files', '--stage')
    $before = Get-FixtureHistory
    $null = Invoke-FixtureGit (Split-Path $color) @('savetag', '--prepare', 'JPZ.Str')
    $expected = $original.Replace('"version": "1.0.0"', '"version": "1.1.0"')
    Assert-TagTest ($expected -cne $original -and [IO.File]::ReadAllText($str) -ceq $expected) '准备仅更新所选包的版本字段'
    Assert-TagTest ((Get-FixtureHistory) -ceq $before) '正式版与同前缀预发行版可共存, 首次准备保留日志且不创建提交'
    Assert-TagTest ([IO.File]::ReadAllText($color) -ceq $other -and (Invoke-FixtureGit $repo @('ls-files', '--stage')) -ceq $index) '准备保留另一包和暂存区'

    $first = Save-FixtureRevision 'Both packages at 1.1.0'
    $shellPath = Join-Path $repo '.gitalias/savetag.sh'
    $checkedOut = Invoke-FixtureGit $repo @('check-attr', 'eol', '--', '.gitalias/savetag.sh')
    Assert-TagTest ($checkedOut.EndsWith('eol: lf') -and ![IO.File]::ReadAllText($shellPath).Contains("`r")) 'Git Bash 脚本在 Windows 上使用 LF'
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str', '--dry-run') -Reject
    $null = Invoke-FixtureGit $repo @('remote', 'add', 'origin', $origin)
    $null = Invoke-FixtureGit $repo @('remote', 'set-url', '--push', 'origin', (Join-Path $sandbox 'another.git'))
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str') -Reject
    $null = Invoke-FixtureGit $repo @('config', '--unset-all', 'remote.origin.pushurl')
    Assert-TagTest (!(Invoke-FixtureGit $repo @('tag', '-l'))) '缺少 origin 或读写目标不一致时不创建本地标签'
    $null = Invoke-FixtureGit $repo @('savetag') -Reject
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str', '--prepare', '--commit', $first) -Reject
    $null = Invoke-FixtureGit $repo @('savetag', '../JPZ.Str') -Reject
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str', 'JPZ.Color') -Reject
    # 即使传入的 SHA 与当前 HEAD 相同, 也不接受手动指定提交.
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str', '--commit', $first, '--dry-run') -Reject
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str', '--commit', $first) -Reject
    $before = Get-FixtureHistory
    $preview = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str', '--dry-run')
    Assert-TagTest ($preview.Contains('JPZ.Str/v1.1.0') -and $preview.Contains($first)) '预览包含包名、版本和完整提交'
    Assert-TagTest ((Get-FixtureHistory) -ceq $before) '预览保留两包日志和提交历史'
    Assert-TagTest (!(Invoke-FixtureGit $repo @('tag', '-l')) -and !(Invoke-FixtureGit $origin @('for-each-ref'))) '拒绝与预览均不创建标签或推送'

    $null = Invoke-FixtureGit $repo @('tag', '-a', 'unrelated', '-m', 'Do not publish')
    $draft = Join-Path $repo 'JPZ.Color/draft.md'
    [IO.File]::WriteAllText($draft, 'untracked')
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color') -Reject
    Remove-Item -LiteralPath $draft
    $initialLog = [IO.File]::ReadAllText($colorLog)
    $newLog = $initialLog.Replace('## 1.1.0' + "`n", "## 2.0.0`n`n- 调整接口.`n`n## 1.1.0`n")
    [IO.File]::WriteAllText($colorLog, $newLog)
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color') -Reject
    $null = Invoke-FixtureGit $repo @('add', '--', 'JPZ.Color/CHANGELOG.md')
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color') -Reject
    $index = Invoke-FixtureGit $repo @('ls-files', '--stage')
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str')
    Assert-PackageTag 'JPZ.Str/v1.1.0' $first
    Assert-TagTest ((Invoke-FixtureGit $repo @('rev-parse', 'HEAD')) -ceq $first -and (Invoke-FixtureGit $repo @('ls-files', '--stage')) -ceq $index) '所选包可独立打标且不提交另一包的变更'
    Assert-TagTest ((Invoke-FixtureGit $origin @('for-each-ref', '--format=%(refname)')) -ceq 'refs/tags/JPZ.Str/v1.1.0') '只推所选标签, 不推分支或其他本地标签'
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str') -Reject
    $null = Invoke-FixtureGit $repo @('tag', '-d', 'JPZ.Str/v1.1.0')
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Str') -Reject
    Assert-TagTest (!(Invoke-FixtureGit $repo @('tag', '-l', 'JPZ.Str/*'))) '本地和远端标签冲突均拒绝, 远端冲突不会留下本地标签'

    # 恢复隔离仓库的原始标签及 Color 夹具, 同一 HEAD 独立发布第二个包的同一版本.
    $null = Invoke-FixtureGit $repo @('fetch', '--no-tags', 'origin', 'refs/tags/JPZ.Str/v1.1.0:refs/tags/JPZ.Str/v1.1.0')
    [IO.File]::WriteAllText($colorLog, $initialLog)
    $null = Invoke-FixtureGit $repo @('add', '--', 'JPZ.Color/CHANGELOG.md')
    $before = Get-FixtureHistory
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color')
    Assert-PackageTag 'JPZ.Color/v1.1.0' $first
    Assert-TagTest ((Get-FixtureHistory) -ceq $before) '为同一 HEAD 打第二个包的标签, 日志与提交历史不变'
    $tags = Invoke-FixtureGit $origin @('tag', '-l', '--sort=refname')
    Assert-TagTest ($tags -ceq "JPZ.Color/v1.1.0`nJPZ.Str/v1.1.0") '同一提交上两个包的同版本标签共存'
    $oldRefs = @('show-ref', '--tags', 'JPZ.Str/v1.1.0', 'JPZ.Color/v1.1.0')
    $oldTags = Invoke-FixtureGit $origin $oldRefs

    [IO.File]::WriteAllText($colorLog, $newLog)
    $null = Save-FixtureRevision 'Color version mismatch'
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color', '--dry-run') -Reject
    foreach ($invalid in @(
        $newLog.Replace('## 2.0.0', '## 2.0.0（待发布）'),
        $newLog.Replace('## 2.0.0', '## 2.0.0（YYYY-MM-DD）'),
        $newLog.Replace('## 2.0.0', '## 2.0.0（2026-01-02）'),
        $newLog.Replace('- 调整接口.', "### 修复`n<!-- 尚未填写 -->"),
        ($newLog + "`n## 2.0.0`n`n- 重复版本.`n")
    )) {
        [IO.File]::WriteAllText($colorLog, $invalid)
        $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color', '--prepare') -Reject
    }
    Assert-TagTest ([IO.File]::ReadAllText($color) -ceq $other) '待发布标记、日期、空说明、重复版本均拒绝且不改写清单'
    [IO.File]::WriteAllText($colorLog, $newLog.Replace('## 2.0.0', '## 2.0.0-rc2'))
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color', '--prepare')
    Assert-TagTest ((Get-Content -LiteralPath $color -Raw | ConvertFrom-Json).version -ceq '2.0.0-rc2') '清单保留预发行版本后缀'
    [IO.File]::WriteAllText($colorLog, $newLog)
    [IO.File]::WriteAllText($color, $other.Replace('"JPZ.Color"', '"JPZ.Str"'))
    $null = Invoke-FixtureGit $repo @('savetag', '--prepare', 'JPZ.Color') -Reject
    [IO.File]::WriteAllText($color, $other)
    $before = Get-FixtureHistory
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color', '--prepare')
    Assert-TagTest ((Get-FixtureHistory) -ceq $before) '准备新版本时保留日志和原 HEAD, 不新增提交'
    $latest = Save-FixtureRevision 'Color at 2.0.0'
    $before = Get-FixtureHistory
    $next = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color', '--dry-run')
    Assert-TagTest ($next.Contains('JPZ.Color/v2.0.0') -and $next.Contains($latest)) '预览使用当前 HEAD 对应的包版本'
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color')
    Assert-PackageTag 'JPZ.Color/v2.0.0' $latest
    Assert-TagTest ((Get-FixtureHistory) -ceq $before) '打新版本标签时保留日志、HEAD 和提交数'
    Assert-TagTest ((Invoke-FixtureGit $repo $oldRefs) -ceq $oldTags -and (Invoke-FixtureGit $origin $oldRefs) -ceq $oldTags) '单包升级保留两包原有的本地和远端标签对象'

    # 用本地裸仓库拒收新标签, 核验失败后本地标签可供人工核对.
    [IO.File]::WriteAllText($colorLog, $newLog.Replace('## 2.0.0', "## 2.0.1`n`n- 修复问题.`n`n## 2.0.0"))
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color', '--prepare')
    $patch = Save-FixtureRevision 'Color at 2.0.1'
    $remoteRefs = Invoke-FixtureGit $origin @('show-ref')
    $null = Invoke-FixtureGit $origin @('config', 'receive.hideRefs', 'refs/tags/JPZ.Color/v2.0.1')
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color') -Reject
    Assert-TagTest ((Invoke-FixtureGit $repo @('rev-parse', 'refs/tags/JPZ.Color/v2.0.1^{}')) -ceq $patch -and (Invoke-FixtureGit $origin @('show-ref')) -ceq $remoteRefs) '推送失败保留本地标签, 远端不变'
} finally {
    $resolved = (Resolve-Path -LiteralPath $sandbox).ProviderPath
    if ($resolved -cne $sandbox -or [IO.Path]::GetDirectoryName($resolved) -cne [IO.Path]::TrimEndingDirectorySeparator($temp)) {
        throw '临时目录路径异常, 已停止清理.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
