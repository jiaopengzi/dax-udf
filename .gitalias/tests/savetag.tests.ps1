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

<# .SYNOPSIS 为隔离包生成独立锁、索引和函数文档, 函数版本独立于测试包版本. #>
function New-FixtureDocuments([string]$Folder, [string]$Package) {
    $docs = Join-Path $Folder 'docs/functions'
    $null = New-Item -ItemType Directory -Path $docs
    [string[]]$functions = if ($Package -ceq 'JPZ.Str') { 'JPZ.Str.Unquote', 'JPZ.Str.文本' } else { 'JPZ.Color.Sentiment' }
    $lock = [ordered]@{ schemaVersion = 1; packageId = $Package; functions = @() }
    $readme = "# $Package`n`n[自定义链接](../docs/functions/$($functions[0]).md)`n`n<!-- pbi-utils:functions:start -->`n"
    foreach ($name in $functions) {
        $url = [Uri]::EscapeDataString($name)
        $readme += "| ``$name`` | 简介 | [查看文档](../docs/functions/$url.md) |`n"
        # 独立计算 LF 版本的文件摘要, 再用 CRLF 落盘. 中文示例包含 UTF-8 BOM.
        $path = Join-Path $docs "$name.md"
        $encoding = [Text.UTF8Encoding]::new($name -ceq 'JPZ.Str.文本')
        $text = "# $name`n`n说明`n"
        [IO.File]::WriteAllText($path, $text, $encoding)
        $digest = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        [IO.File]::WriteAllText($path, $text.Replace("`n", "`r`n"), $encoding)
        $entry = [ordered]@{
            name = $name; version = '1.0.0'; hash = 'a' * 64; documentHash = $digest
            description = '简介'; tags = '测试'; authors = 'Test'; releaseNotes = ''; dependencies = @()
        }
        if ($Package -ceq 'JPZ.Color') {
            $entry.dependencies += @{ name = 'JPZ.Str.Unquote'; source = 'local'; version = '1.0.0' }
        }
        $lock.functions += $entry
    }
    [IO.File]::WriteAllText((Join-Path $Folder 'functions.lock.json'), ($lock | ConvertTo-Json -Depth 10) + "`n")
    [IO.File]::WriteAllText((Join-Path $Folder 'src/README.md'), $readme + "<!-- pbi-utils:functions:end -->`n`n使用说明`n", [Text.UTF8Encoding]::new($true))
}

<# .SYNOPSIS 用既有标签在临时目录执行实际发布工作流的准备步骤, 不访问 GitHub 或推送. #>
function Test-ReleaseReadme([string]$Commit) {
    $check = Join-Path $sandbox 'source-repo'
    $null = Invoke-FixtureGit $sandbox @('init', '-q', '--template=', $check)
    $tag = 'refs/tags/JPZ.Str/v1.1.0'
    $null = Invoke-FixtureGit $check @('fetch', '--depth=1', $origin, "${tag}:$tag")
    $null = Invoke-FixtureGit $check @('checkout', '-q', '--detach', $tag)
    $workflow = Get-Content -LiteralPath (Join-Path $source '.github/workflows/publish-package.yml') -Raw
    $step = [regex]::Match($workflow, '(?m)^        id: package\r?\n        shell: bash\r?\n        run: \|\r?\n((?:          .*\n)+)')
    if (!$step.Success) { throw '找不到工作流的发布准备步骤.' }
    $body = ($step.Groups[1].Value -replace '(?m)^          ', '').Replace("`r`n", "`n")
    [IO.File]::WriteAllText((Join-Path $sandbox 'prepare.sh'), $body)
    $alias = 'alias.prepare-test=!cd .. && PATH=/usr/bin:$PATH RELEASE_TAG=JPZ.Str/v1.1.0 PACKAGE=JPZ.Str GITHUB_REPOSITORY=test/dax-udf GITHUB_OUTPUT=output.txt bash prepare.sh'
    $null = Invoke-FixtureGit $check @('-c', $alias, 'prepare-test')
    $published = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes((Join-Path $sandbox 'release/README.md')))
    $url = "https://github.com/test/dax-udf/blob/$Commit/JPZ.Str/docs/functions/"
    # Windows 检出时可能转为 CRLF, 发布内容以提交中的 LF 原文为准.
    $original = (Invoke-FixtureGit $check @('cat-file', 'blob', 'HEAD:JPZ.Str/src/README.md')) + "`n"
    $expected = [string][char]0xfeff + $original.TrimStart([char]0xfeff).Replace('[查看文档](../docs/functions/', "[查看文档]($url")
    Assert-TagTest ([string]::Equals($published, $expected, [StringComparison]::Ordinal)) '发布副本保留 BOM 且仅改写索引内链接, 按标签提交固定中文与英文文档地址'
    $files = Get-ChildItem -LiteralPath (Join-Path $sandbox 'release') -Recurse -File
    Assert-TagTest (($files.Name | Sort-Object) -join ',' -ceq 'functions.tmdl,icon.png,manifest.daxlib,README.md') '官方包仅含四个发布文件, 不含函数锁和独立文档'
    Assert-TagTest (!(Invoke-FixtureGit $check @('status', '--porcelain'))) '发布准备不改写检出的源码'
}

<# .SYNOPSIS 依次提交单个错误, 检查预览拒绝不完整或失配的函数锁、索引与文档. #>
function Test-InvalidFunctionFiles {
    $lock = Join-Path $repo 'JPZ.Color/functions.lock.json'
    $readme = Join-Path $repo 'JPZ.Color/src/README.md'
    $document = Join-Path $repo 'JPZ.Color/docs/functions/JPZ.Color.Sentiment.md'
    $json = [IO.File]::ReadAllText($lock)
    $markdown = [IO.File]::ReadAllText($readme)
    $content = [IO.File]::ReadAllText($document)
    $digest = ($json | ConvertFrom-Json).functions[0].documentHash
    # 直接核对提交文件, 避免已有标签冲突遮盖锁文件校验的实际结果.
    $command = @('-c', 'alias.check-package=!pwsh -NoProfile -NonInteractive -File .gitalias/package-version.ps1 -Package JPZ.Color -Commit', 'check-package')
    $baseline = Invoke-FixtureGit $repo @('rev-parse', 'HEAD')
    [IO.File]::WriteAllText($document, '尚未提交的编辑')
    $valid = Invoke-FixtureGit $repo ($command + $baseline)
    Assert-TagTest ($valid -ceq '2.0.1') '文档摘要只使用目标提交的内容, 不受工作区编辑影响'
    [IO.File]::WriteAllText($document, $content)
    foreach ($case in @(
        @($lock, $json.Replace('"JPZ.Color"', '"JPZ.Str"')),
        @($lock, $json.Replace('"1.0.0"', '"latest"')),
        @($lock, $json.Replace(('a' * 64), 'invalid')),
        @($lock, $json.Replace($digest, '0' * 64)),
        @($lock, $json.Replace('"local"', '"source:private"')),
        @($readme, $markdown.Replace('functions:end', 'functions:start')),
        @($readme, $markdown.Replace('Sentiment.md', 'Other.md')),
        @($document, ''),
        @($document, $content.Replace('说明', '已改变的正文')),
        @($document, $content.TrimEnd()),
        @($document, ([string][char]0xfeff + $content))
    )) {
        $original = [IO.File]::ReadAllBytes($case[0])
        [IO.File]::WriteAllText($case[0], $case[1])
        $invalid = Save-FixtureRevision 'Invalid package file'
        [IO.File]::WriteAllBytes($case[0], $original)
        $null = Invoke-FixtureGit $repo ($command + $invalid) -Reject
    }
    $restored = Invoke-FixtureGit $repo ($command + $baseline)
    Assert-TagTest ($restored -ceq '2.0.1') '拒绝损坏的锁或索引以及文档正文、BOM、末尾换行与摘要不一致的提交'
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
    # Str 按原始 CRLF 提交, Color 按 Git 默认文本转换为 LF, 两者都应匹配 LF 摘要.
    [IO.File]::AppendAllText((Join-Path $repo '.gitattributes'), "`nJPZ.Str/docs/functions/*.md -text`n")
    foreach ($package in 'JPZ.Str', 'JPZ.Color') {
        $folder = Join-Path $repo $package
        $null = New-Item -ItemType Directory -Path $folder
        Copy-Item -LiteralPath (Join-Path $source "$package/src") -Destination $folder -Recurse
        New-FixtureDocuments $folder $package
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
    Test-ReleaseReadme $first

    # 用本地裸仓库拒收新标签, 核验失败后本地标签可供人工核对.
    [IO.File]::WriteAllText($colorLog, $newLog.Replace('## 2.0.0', "## 2.0.1`n`n- 修复问题.`n`n## 2.0.0"))
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color', '--prepare')
    $patch = Save-FixtureRevision 'Color at 2.0.1'
    $remoteRefs = Invoke-FixtureGit $origin @('show-ref')
    $null = Invoke-FixtureGit $origin @('config', 'receive.hideRefs', 'refs/tags/JPZ.Color/v2.0.1')
    $null = Invoke-FixtureGit $repo @('savetag', 'JPZ.Color') -Reject
    Assert-TagTest ((Invoke-FixtureGit $repo @('rev-parse', 'refs/tags/JPZ.Color/v2.0.1^{}')) -ceq $patch -and (Invoke-FixtureGit $origin @('show-ref')) -ceq $remoteRefs) '推送失败保留本地标签, 远端不变'
    Test-InvalidFunctionFiles
} finally {
    $resolved = (Resolve-Path -LiteralPath $sandbox).ProviderPath
    if ($resolved -cne $sandbox -or [IO.Path]::GetDirectoryName($resolved) -cne [IO.Path]::TrimEndingDirectorySeparator($temp)) {
        throw '临时目录路径异常, 已停止清理.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
