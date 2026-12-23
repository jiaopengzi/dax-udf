# Power BI UDF 函数库

`dax-udf` 在一个仓库中维护多个 DAX Lib 包。各包独立编号、记录变更和发布。只修改一个包时，其他包保留原版本。

| 包 | 使用说明 | 更新日志 | 前置依赖 |
| --- | --- | --- | --- |
| JPZ.Str | [包文档](JPZ.Str/src/README.md) | [更新日志](JPZ.Str/CHANGELOG.md) | 无 |
| JPZ.Color | [包文档](JPZ.Color/src/README.md) | [更新日志](JPZ.Color/CHANGELOG.md) | JPZ.Str |

## 维护包源码

每个一级包目录沿用 [DAX Lib 快速模板](https://github.com/daxlib/lib-quickstart-template)的 `src` 结构。仓库只维护每个包的当前源码，历史版本通过 Git 标签追溯。

| 包内路径 | 维护方式 |
| --- | --- |
| `CHANGELOG.md` | 手工记录本包历次变更，最新版本在前。此文件保留在开发仓库中。 |
| `src/manifest.daxlib` | 维护整个包的名称、作者、说明、标签和项目链接。用 `git savetag <包名> --prepare` 从更新日志同步版本。 |
| `src/icon.png` | 手工维护包图标，使用不超过 100 KB 的 PNG 文件。 |
| `src/lib/functions.tmdl` | 由 pbi-utils 导出，保留包名和版本占位符。 |
| `src/README.md` | 手工维护包介绍、安装依赖和使用示例。pbi-utils 仅更新标记之间的函数索引。 |
| `docs/functions/<函数名>.md` | 每个函数的完整说明，由 pbi-utils 从本地函数库导出。 |
| `functions.lock.json` | 由 pbi-utils 记录选定的函数版本、函数摘要、标签、作者、变更说明、依赖和内容指纹。与源码一起提交。 |

包清单中的 `description` 和 `tags` 描述整个包的用途和分类。每个函数版本在 pbi-utils 中单独维护同名字段。导出时，函数摘要进入包文档的索引，函数标签留在锁文件中。函数版本的变更说明也不会覆盖包清单的 `releaseNotes` 或包的更新日志。

### 开发与导出

1. 在 pbi-utils 的本地函数库中维护实现和说明。函数名以包名加英文句点开头，使用 PascalCase 命名函数、camelCase 命名参数。用 `/// @param` 和 `/// @returns` 说明参数与返回值，并提供可运行的示例，写明空值和边界条件。
2. 在 **UDF → 本地 → 导出到 DAX Lib** 中选择包目录。选择仓库根目录可同时导出多个包。首次按包名前缀匹配函数，默认选择最新稳定版。只有预发行版的函数需明确选版。再次导出沿用锁定组合，新增函数需要主动选入。
3. 核对函数清单、精确版本、跨包依赖和文档索引。若被依赖的函数升级，请同步检查调用方的依赖声明，再从仓库根目录预览两个包。锁定版本缺失时需重新选版或明确排除。分别确认覆盖和移除。函数实现及详细说明应先在本地函数库中修改，以免下次导出覆盖。
4. 检查源码、函数锁和文档的差异，在测试模型中验证示例、边界值和依赖。源文件保留 `__PLACEHOLDER_PACKAGE_ID__` 与 `__PLACEHOLDER_PACKAGE_VERSION__`，不含 `createOrReplace`，不能直接作为安装脚本执行。

也可以使用 CLI 的 `udf local export-preview` 和 `udf local export`，或 MCP 的 `udf_local_export_preview` 和 `udf_local_export`。先预览并解决问题，再用相同目录、选项和预览摘要执行导出。

### 编辑包文档

在 `src/README.md` 中用下面两个独占一行的标记指定索引位置。首次导出时若尚未添加标记，可以选择将索引插入开头或末尾。保留一对标记，手写内容放在标记外。

```markdown
<!-- pbi-utils:functions:start -->
<!-- pbi-utils:functions:end -->
```

开发仓库中的索引使用相对链接，指向包内的 `docs/functions/`。发布时，工作流仅把发布副本中的索引链接改为指向该标签对应提交的 GitHub 链接。即使后续修改了函数说明，旧版本仍能打开当时的文档。函数锁和独立文档留在本仓库中。

预览标签、打标签和发布时，脚本都会核对提交中各函数文档的内容与 `functions.lock.json` 的 `documentHash`。校验时统一换行符，保留 UTF-8 BOM、空白和末尾换行。若摘要不一致，请先在本地函数库核对说明，再重新导出并提交。

### 新增包

先创建与清单 `id` 大小写一致的一级目录，准备清单、图标、包文档和 `src/lib/`。导出函数后补齐更新日志与上方包索引，并将包名加入[发布工作流](.github/workflows/publish-package.yml)的 `Validate package tag` 校验。

## 管理版本和更新日志

**每个包以自己的 `CHANGELOG.md` 确定版本。** 按照 SemVer 选择版本号，在更新日志顶部写好本版变更，二级标题只写版本号，例如 `## 1.0.0`。锁文件中的版本属于各个函数，可以与包版本不同。导出函数不会自动提升包版本。

先同步清单并提交源码，再为当前提交打标签。以 `JPZ.Str` 为例，更新日志中的 `1.0.0` 对应清单版本 `1.0.0` 和 Git 标签 `JPZ.Str/v1.0.0`。发版时使用这个标签。

### 使用 git savetag

[savetag 脚本](.gitalias/savetag.sh)需要 Git Bash 和 PowerShell 7。每次克隆仓库后，在仓库根目录配置一次本地别名。

```bash
git config --local alias.savetag '!bash ./.gitalias/savetag.sh'
git savetag -h
```

每次指定一个包。以下命令对应不同阶段，按发布进度分别执行。

| 阶段 | 命令 | 作用 |
| --- | --- | --- |
| 提交前 | `git savetag JPZ.Str --prepare` | 从工作区更新日志的首个版本章节同步清单的 `version`，无需访问远端。 |
| 提交后 | `git savetag JPZ.Str --dry-run` | 核对当前提交中的包名、版本、函数锁、文档索引、发布文件和本地及远端同名标签，显示目标 SHA，不创建标签。 |
| 发版 | `git savetag JPZ.Str` | 为当前 `HEAD` 创建注释标签，只向 `origin` 推送该标签。标签推送后自动触发发布工作流。 |

将 `JPZ.Str` 换成 `JPZ.Color` 即可操作另一个包。即使两个包的版本相同，也要分别打标签、分别发版。

预览和打标签前，所选包目录应无未提交改动。其他包的草稿可以保留。脚本不会暂存文件、创建提交或推送分支。标签推送到 `origin` 后，GitHub 会自动运行发布工作流。若同名标签已存在，脚本会停止。推送失败时本地标签会保留，先核对远端状态再处理。

## 按包发布

### 首次配置

按照 [DAX Lib 官方贡献指南](https://docs.daxlib.org/contribute/github-repo)将 `daxlib/daxlib` 复刻到与本仓库相同的 GitHub 账号下，保留仓库名 `daxlib`。在本仓库的 Actions Secrets 中配置 `DAXLIBFORK_PAT`，只授予它对该复刻仓库所需的内容读写权限。

### 每次发布

1. 同步个人复刻仓库的默认分支。在[官方包目录](https://github.com/daxlib/daxlib/tree/main/packages)确认目标版本尚未发布。当前工作流不会自动拦截已发布的版本号。
2. 写好包内更新日志，运行 `git savetag <包名> --prepare`。核对清单、源码、函数锁、包文档和各函数的说明，自行提交并推送开发分支。
3. 运行 `git savetag <包名> --dry-run`，核对标签和提交 SHA，再运行 `git savetag <包名>` 创建并推送标签。
4. 标签推送后，`publish-package` 工作流自动运行。工作流从标签检出源码，复核版本和函数文档，替换发布副本中的链接和 TMDL 占位符，再将清单、图标、包文档和 TMDL 推送到个人复刻仓库的独立分支。需要重跑或自动运行未触发时，打开 **Actions → publish-package → Run workflow**，填写完整标签，例如 `JPZ.Str/v1.0.0`。
5. 打开工作流摘要中的链接，核对差异，向 `daxlib/daxlib` 创建 PR 并等待审核。**PR 通过并合并后，本仓库保持不变。**

如果审核要求修改源码，保留原标签，在包内记录新版本，再按上述流程打新标签并送审。[已发布的 DAX Lib 版本不可修改](https://docs.daxlib.org/contribute/fork-daxlib)。

### 查找历史版本

以 `JPZ.Str` 的 `1.1.0` 为例，各处记录的用途如下。

| 位置 | 示例 | 用途 |
| --- | --- | --- |
| 开发仓库 | `JPZ.Str/CHANGELOG.md` | 查看该包各版本的变化 |
| 开发仓库的 Git 标签 | `JPZ.Str/v1.1.0` | 找到生成这次发布的源码提交 |
| 个人复刻仓库的分支 | `dax-udf/publish-JPZ.Str-1.1.0` | 提交和更新本次 PR |
| 官方仓库合并后的目录 | `packages/j/jpz.str/1.1.0/` | 获取该版本的完整发布文件 |

Git 标签指向整个仓库的一次提交。标签中的包名标明本次发布的范围，同一提交可以分别对应 `JPZ.Str/v1.0.0` 和 `JPZ.Color/v1.0.0`。当前工作流不会创建标签或自动发布其他包。
