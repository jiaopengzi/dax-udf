# FilePath    : dax-udf\.gitalias\package-functions.ps1
# Author      : jiaopengzi
# Blog        : https://jiaopengzi.com
# Copyright   : Copyright (c) 2026 by jiaopengzi, All Rights Reserved.
# Description : 校验单包锁定的函数和说明文档, 仅转换包说明索引中的链接.

# 校验锁中函数和依赖的精确 SemVer, 允许预发行后缀和构建元数据. 包版本单独由清单确定.
function Assert-FunctionVersion([string]$Version) {
    $number = '(?:0|[1-9][0-9]*)'
    $pre = "(?:$number|[0-9]*[a-zA-Z-][a-zA-Z0-9-]*)"
    $pattern = "\A$number\.$number\.$number(?:-$pre(?:\.$pre)*)?(?:\+[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*)?\z"
    if ($Version.Length -gt 100 -or $Version -cnotmatch $pattern) { throw 'functions.lock.json 含无效的函数版本.' }
}

# 按锁文件 v1 的固定字段读取对象. 字段数和区分大小写的 GetProperty 同时拒绝未知、缺失及重复字段.
function Read-LockObject([Text.Json.JsonElement]$Entry, [string[]]$Fields, [string]$List) {
    $values = @{}
    foreach ($field in $Fields) {
        $property = $Entry.GetProperty($field)
        if ($property.ValueKind -ne 'String') { throw "functions.lock.json 中 $field 必须为字符串." }
        $values[$field] = $property.GetString()
    }
    if ($List) {
        $array = $Entry.GetProperty($List)
        if ($array.ValueKind -ne 'Array') { throw "functions.lock.json 中 $List 必须为数组." }
        $values[$List] = $array
        if ($List -ceq 'functions') { $values.schemaVersion = $Entry.GetProperty('schemaVersion').GetInt32() }
    }
    if (@($Entry.EnumerateObject()).Count -ne $values.Count) { throw 'functions.lock.json 含未知或重复字段.' }
    return $values
}

# 对齐 pbi-utils 的 DocumentHash. 仅按 .NET ReplaceLineEndings 的规则统一行尾, 保留 BOM、空白和末尾换行.
function Assert-FunctionDocumentHash([string]$Path, [string]$Expected) {
    $text = Read-CommitFile $Path -KeepBom
    $canonical = $text -replace '\r\n|[\r\n\f\u0085\u2028\u2029]', "`n"
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($canonical))
        $actual = [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
    if ($actual -cne $Expected) { throw "$Path 与 functions.lock.json 中的 documentHash 不一致, 请核对并重新导出." }
}

# 对照同一提交中非空普通文件的路径及内容, 返回每个函数唯一的、经过 URL 编码的文档文件名.
function Get-FunctionDocumentLinks([string]$Package, [string]$Text, [Collections.Generic.HashSet[string]]$Files) {
    if ([Text.Encoding]::UTF8.GetByteCount($Text) -gt 8MB) { throw 'functions.lock.json 超出大小限制.' }
    $json = [Text.Json.JsonDocument]::Parse($Text)
    try {
        $root = Read-LockObject $json.RootElement 'packageId' 'functions'
        $count = $root.functions.GetArrayLength()
        if ($root.schemaVersion -ne 1 -or $root.packageId -cne $Package -or $count -lt 1 -or $count -gt 1024) {
            throw 'functions.lock.json 格式版本、包名或函数数量无效.'
        }
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $links = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $fields = 'name', 'version', 'hash', 'documentHash', 'description', 'tags', 'authors', 'releaseNotes'
        foreach ($entry in $root.functions.EnumerateArray()) {
            $item = Read-LockObject $entry $fields 'dependencies'
            $name = $item.name
            if ($name.Length -gt 128 -or !$name.StartsWith("$Package.", [StringComparison]::OrdinalIgnoreCase) -or
                $name -match '[\x00-\x1F\\/:*?"<>|]|[. ]$' -or !$names.Add($name)) {
                throw 'functions.lock.json 有重复、无效或不属于本包的函数名.'
            }
            Assert-FunctionVersion $item.version
            if ($item.description.Length -gt 300 -or $item.tags.Length -gt 128 -or $item.authors.Length -gt 128 -or
                $item.releaseNotes.Length -gt 1000 -or $item.dependencies.GetArrayLength() -gt 128) {
                throw "functions.lock.json 中 $name 的元数据长度或依赖数量超出限制."
            }
            # hash 包含本地函数定义及元数据, 无法由发布 TMDL 复算. documentHash 另按提交原文核验.
            foreach ($digest in 'hash', 'documentHash') {
                if ($item[$digest] -cnotmatch '\A[0-9a-f]{64}\z') {
                    throw "functions.lock.json 中 $name 的 $digest 格式无效."
                }
            }
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($dependency in $item.dependencies.EnumerateArray()) {
                $dep = Read-LockObject $dependency @('name', 'version', 'source')
                if ([string]::IsNullOrWhiteSpace($dep.name) -or $dep.name.Length -gt 128 -or
                    !$seen.Add($dep.name) -or $dep.source -cnotin 'local', 'daxlib', 'custom') {
                    throw "functions.lock.json 中 $name 的依赖名称或来源无效."
                }
                Assert-FunctionVersion $dep.version
            }
            $path = "$Package/docs/functions/$name.md"
            if (!$Files.Contains($path)) { throw "指定提交缺少函数文档 docs/functions/$name.md." }
            Assert-FunctionDocumentHash $path $item.documentHash
            $null = $links.Add([Uri]::EscapeDataString($name) + '.md')
        }
        return ,$links
    } finally {
        $json.Dispose()
    }
}

# 按首尾标记限定索引范围. 检查索引与锁定文档逐一对应, 只改写索引里的文档路径.
function Resolve-FunctionIndex([string]$Readme, [Collections.Generic.HashSet[string]]$Links, [string]$Prefix) {
    $bom = if ($Readme.StartsWith([char]0xfeff)) { [string][char]0xfeff } else { '' }
    $Readme = $Readme.Substring($bom.Length)
    $markers = [regex]::Matches($Readme, '(?m)^<!-- pbi-utils:functions:(start|end) -->\r?$')
    if ($markers.Count -ne 2 -or [regex]::Matches($Readme, 'pbi-utils:functions:').Count -ne 2 -or
        $markers[0].Groups[1].Value -cne 'start' -or $markers[1].Groups[1].Value -cne 'end') {
        throw 'src/README.md 需要一对有序且独占一行的函数索引标记.'
    }
    $start = $markers[0].Index + $markers[0].Length
    $end = $markers[1].Index
    $index = $Readme.Substring($start, $end - $start)
    $missing = [Collections.Generic.HashSet[string]]::new($Links, [StringComparer]::Ordinal)
    $index = [regex]::Replace($index, '\]\(\.\./docs/functions/([^)\r\n]+\.md)\)', {
        param($match)
        $file = $match.Groups[1].Value
        if (!$missing.Remove($file)) { throw '函数索引含重复链接或未锁定的函数文档.' }
        return "]($Prefix$file)"
    })
    if ($missing.Count) { throw '函数索引缺少已锁定的函数文档链接.' }
    $result = $bom + $Readme.Substring(0, $start) + $index + $Readme.Substring($end)
    if ([Text.Encoding]::UTF8.GetByteCount($result) -gt 100KB) { throw '发布版 src/README.md 超过 100 KiB.' }
    return $result
}
