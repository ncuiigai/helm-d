# 维护指南（MAINTENANCE）

面向 helmd 仓库维护者的操作手册：改什么、怎么发、哪里有坑。所有流程均在本仓库实测过。

---

## 1. 架构速查

```
用户会话
   └── Preset = bundle 声明的一行组合（dsh >= 0.1.7，无部署目录）
          └── 引用 @adwmc/helm-d bundle
                 └── Profile (~/.dsh/profiles/web/node_modules/)  ← 包（能力层）
```

| 层 | 谁写入 | 内容 |
|----|--------|------|
| Profile | `dsh plugin add` / `update.ps1` | 14 个编排工具（路由/知识 4 + Case 生命周期/假设 8 + toolbox 2）、bootstrap 收窄、运行时钩子层、封印参考资料与工作台 UI |
| Preset | 随包分发 `preset.generated.patch.yml`（宿主经 `dsh.bundle.patch` 读取） | 一行 `@deepseek-ai/dsh-agent-preset` 组合：luna persona、激活词 `helmd`、宿主全套工具行 + `@adwmc/helm-d/agent` |

**单一事实源表**

| 数据 | 唯一编辑点 | 自动流向 |
|------|-----------|---------|
| persona 文本 | `packages/helmd/presets/profiles/ds4.1f.md` | `build-profiles.mjs` → `profiles.dat` → 运行时 section；`persona.txt` 仅做 preset sanity，不是运行时文本源 |
| preset 平台行 | 宿主内置 `standard` | `gen-preset.mjs` 读取宿主 `standard.patch.yml`（npm 全局/PATH 的 `<dsh>/node_modules/@deepseek-ai/dsh-web-app/presets/`，或桌面版 `resources/app.asar` 内的 `dsh/node_modules/…`，见「受支持宿主区间」），保留宿主全部行，只替换 persona 行内容、改写组合行头（`preset-helmd` / `id: helmd` / `order` / `description` 取自 `packages/helmd/presets/preset.yml`）、末尾追加 `@adwmc/helm-d/agent` 行。安装/更新脚本在目标机再次生成（bundle 内 `scripts/gen-preset.mjs` 走 `--out`），生成失败才保留 tgz 快照 |
| 工具代码 | `packages/helmd/src/*.ts` | `pnpm build` → dist |
| 依赖 cohort | `pnpm-workspace.yaml` `overrides`（编译期全家 + cordis + schemastery；与目标宿主同代，当前 `0.3.0-rc.2` / cordis `4.2.0` / schemastery `3.20.0`） | `pnpm install` → `pnpm-lock.yaml` + node_modules；`pnpm peers check` 必须无问题（跨 cohort peer = 迁移未完成）。宿主真实形状由 `pnpm test:checks` 的 host-seam 那几份直接跑在装机宿主包上把关，编译期 cohort 落后不会伪装成绿。钉宿主时留意 launcher 的 `^0.2.0-rc.N` 会让嵌套宿主包上浮一档，`dsh --version` 只反映 launcher。0.2 起 peer 必须按元组分段、每段带该元组最低预发布比较子（当前区间见 `packages/helmd/package.json`：0.2.x / 0.3.x / 0.4.x 分段，止于 `>=0.4.1-alpha.1 <0.4.2-0`）——plain node-semver 只有比较子与版本同 [major,minor,patch] 元组且带预发布时才准入预发布，宽范围会漏掉整个 0.2.1/0.2.2 预发布线；`dsh-code-runtime` 已改名为 `dsh-ptc-runtime` |
| 领域文档 | `packages/helmd/references/` | 直接打包 |
| 工作台 UI | `packages/helmd/client.js`（浏览器半，免构建）+ `cordis.patch.yml` 的 `dsh.client.inject` | 破甲、Case、Team、拦截、设置与关于数据走 `/api/helmd/*` HTTP 投影 |
| 安装脚本 | 根目录 `install.{ps1,sh,bat}` | 随仓库分发（不进 tgz） |
| 更新脚本 | `scripts/update.{ps1,sh}` | 仅仓库，随 git 分发 |

> ⚠️ **禁止手改 `packages/helmd/preset.generated.patch.yml`**。平台行必须从当前宿主 `standard` 生成，否则 `pwsh`、`read` 等工具会缺失或在升级后漂移。两面的归属是分开的：host 面 `cordis.patch.yml` 挂**裸包名** `helm-d`（导出解析到 `dist/health.js`，只注册设置命名空间），agent 面主插件由 preset 末行的 `@adwmc/helm-d/agent` 声明（2026-09-11 起如此。此前 host 行写深路径 `helm-d/dist/health.js`，宿主 `client-modules` 的 `exactPackageSpecifier` 只认 `@scope/name` 两段，于是包的 `dsh.client` 从未被发现、设置卡片永远不出现——浏览器半边不是没跑，是没进模块图）。生成器内建断言：输出行集合 = 宿主 standard 行 + `helmd`、无重复 id、组合行已改写为 `preset-helmd` / `id: helmd`、声明 `@deepseek-ai/dsh-agent-preset`、persona 含激活词 `helmd online`、且 `helm-d` 恰好出现一次，违者构建即红。

### 1.1 宿主兼容样本（`0.2.0-rc.1` – `0.2.2-rc.5` 全部已发布版本，另含 `0.2.3-alpha.1`–`.4`、`0.3.0-alpha.1` / `rc.1`–`rc.5`、`0.4.0-alpha.1` 与 `0.4.1-alpha.1`）

- **事实源**：`scripts/checks/fixtures/dsh-host-manifest.json`——31 个宿主样本逐一记录兄弟包钉版（dsh-web-app / dsh-settings / dsh-tools 与宿主锁步）、cordis/schemastery 的 pin 与 floor/resolved、`standard` 内容哈希与 fixture、前端 token 契约 fixture（12 份唯一 standard、13 份唯一 token 契约）。新增宿主版本：追加 host 条目及其 fixture，检查无需改。fixture 取法：`standard` = 该版 `@deepseek-ai/dsh-web-app` 的 `presets/standard.patch.yml`（按 LF 文本 sha256 命名）；token 契约 = 该版 `dsh-web-frontend` 的 `dist/assets/*.css` 与 `dsh-client-ui-theme` 的 `lib/client.js` 里提取的 `--dsw-*: value` 去重排序，`tokens.sha256` 记的是这些源文本以 LF 连接的哈希。
- **验证深度（如实）**：peer 准入（两种 semver 语义）、preset 生成与跨宿主自愈（12 份唯一 standard）、UI token（13 份唯一契约）经样本回归；v0.7.1 在 Node 26.13.1 / dsh 0.2.3-alpha.2 上验证真实提示词/工具服务及发布包隔离安装、冷启动、核心工具执行，健康接口 HTTP 200 / OK；上游 v0.7.5 在 Windows / Node 26.14.0 上对 `0.3.0-rc.4/.5` 与 `0.4.0-alpha.1` 验证隔离安装、真实 shell、核心工具、HTTP 接口与重启（本 fork 未单独重跑）。
- **编译期 cohort 对齐宿主样本 `0.3.0-rc.2`**：区间内插件 API 面（`defineTool` / cordis `Context` / schemastery）跨代稳定，编译期与运行时解耦；cohort 只影响类型与 lockfile，不构成运行时兼容面。
- **桌面版（Electron）**：宿主树打包在 `resources/app.asar` 的 `dsh/node_modules/…` 内（asarUnpack 只解原生模块），npm/PATH 探测看不到。`locateHostStandard()` 先探桌面安装根：宿主自身可执行文件旁（`<dirname(process.execPath)>/resources/app.asar`，`ELECTRON_RUN_AS_NODE` 下 `process.execPath` 仍是打包后的 exe）与 Electron 的 `process.resourcesPath/app.asar` 优先，其后才是 `%LOCALAPPDATA%\Programs\DeepSeek Harness\resources\app.asar` 等默认根与 bundled CLI 所在 PATH 条目上溯三级；命中后以 `archive!entry` 形式返回并由零依赖 asar 读取器读取；`DSH_DESKTOP_APP_ASAR` 可显式钉一个归档。失败不抛，按未定位处理。自定义安装根（如 `D:\…`）靠自锚定即可命中，不需要手工 pin。
- **新区间边界**：`0.4.2` 起与 `0.5.0` 等后续元组显式排除（末段 `>=0.4.1-alpha.1 <0.4.2-0` 只准入 0.4.1 线的预发布与正式版；0.4.0 线由 `>=0.4.0-alpha.1 <0.4.1-0` 准入）；0.2.3 线与 0.3.0 线扩为 `<0.2.4-0` / `<0.3.1-0`；alpha.2 要求宿主 Node `^24.22.3 || >=26.13.1`。
- **0.3.0-rc.1/.2 样本来源**：桌面版 `D:\Apply\Software\deepseek-harness`（自定义安装根）的 `resources/app.asar` 内 `@deepseek-ai/dsh-web-app/presets/standard.patch.yml` 与 `dsh-web-frontend` + `dsh-client-ui-theme` 的 token 源文本，二者 hash 均已记进 manifest。宿主内 cordis 4.2.0、schemastery 3.20.0；桌面宿主运行在 Node 24.22.3 / Electron 44.11.5 上。该版 UI token 的声明全部来自 `dsh-client-ui-theme/lib/client.js`（`dsh-web-frontend` 的 css 产物已不含 `--dsw-*` 声明）。rc.2 的 standard / token 源文本 hash 与 rc.1 完全相同（`c218f397bd59…` / `b1a5b9b4b468…`），复用同一对 fixture；cordis / schemastery 仍是 4.2.0 / 3.20.0。
- **0.3.0-rc.1/.2 的验证深度（如实）**：样本回归（peer 准入两种语义、preset 生成与跨宿主自愈、token 契约覆盖）之外，把桌面 asar 的 0.3.0-rc.2 宿主包解到临时目录，设 `DSH_NODE_MODULES` 指到解出的 `node_modules`，用真实宿主模块跑通了 44 项检查（含 8 项 host-seam，覆盖提示词契约与 0.3.0 的 per-Agent `tools.restrict` 首轮限制）；未在隔离 profile 安装发布包、未冷启动、未跑真实模型任务，也未在真机 Web 前端上目视工作台 UI。
- **0.3.0-rc.3/.4/.5 样本来源**：上游 v0.7.5 补充的已发布字节；standard 指纹与 0.3.0-rc.2 相同（`c218f397bd59…`），token 声明与 rc.1/.2 同内容（fixture `host-tokens-62c6887b826b.css`，源哈希 `62c6887b826b…`），cordis / schemastery 见 manifest。隔离安装、真实 shell、核心工具、HTTP 接口与重启的验证深度见上游 v0.7.5 条目；本 fork 未单独重跑。
- **0.4.0-alpha.1 样本来源**：桌面版 `D:\Apply\Software\deepseek-harness` 的 `resources/app.asar` 内 `dsh/node_modules` 的 `@deepseek-ai/dsh-web-app/presets/standard.patch.yml` 与 `dsh-client-ui-theme/lib/client.js`。standard 指纹 `9319099c4137…`（126 行 fixture），tokens 源哈希 `7e6dc173d24a…`（586 条声明，与 0.3.0 token 契约同内容，fixture `host-tokens-7e6dc173d24a.css`）；宿主内 cordis `4.2.2-alpha.3`、schemastery `3.20.2-alpha.3`。
- **0.4.0-alpha.1 验证深度（如实）**：把桌面 asar 的 0.4.0-alpha.1 宿主 `node_modules` 解到临时目录、设 `DSH_NODE_MODULES` 后，用真实宿主模块跑通 45/45 检查（含 8 项 host-seam）；`preset.generated.patch.yml` 按 0.4 standard 重新生成。上游 v0.7.5 另有隔离安装与重启验证；本 fork 未单独重跑。
- **0.4.1-alpha.1 样本来源**：桌面版 `D:\Apply\Software\deepseek-harness` 的 `resources/app.asar` 内 `dsh/node_modules` 的 `@deepseek-ai/dsh-web-app/presets/standard.patch.yml`（指纹 `f5e092409871…`，131 行）与 `dsh-web-frontend/dist/assets/*.css` + `dsh-client-ui-theme/lib/client.js` 的 token 源文本（`c81925810c20…`，590 条声明）；宿主内 cordis `4.3.1-alpha.1`、schemastery `3.21.1-alpha.1`。
- **0.4.1-alpha.1 验证深度（如实）**：把桌面 asar 的 0.4.1-alpha.1 宿主 `node_modules` 解到临时目录、设 `DSH_NODE_MODULES` 后，用真实宿主模块跑通 45/45 检查（含 8 项 host-seam）；`preset.generated.patch.yml` 按 0.4.1 standard 重新生成。未在隔离 profile 安装新 tgz、未冷启动、未跑真实模型任务，也未在真机 Web 前端目视工作台 UI。
- 新标准从发布包或宿主归档取得并校验 hash；独立桌面 asar 快照固定为 `0.3.0-rc.1`（`host-asar` 用它校验「自锚定宿主 + 发布产物指纹一致」）；alpha.2 的冷启动实测不代表区间外兼容。

## 2. 发布流程（fork）

固定契约与完整说明见 [开发指南的打包与发布节](docs/development.md#打包与发布)。日常只跑两个命令：

```powershell
.\scripts\release.ps1            # preflight（不推送、不上传）
.\scripts\release.ps1 -Publish   # 再跑 preflight，推 fiction-mode 与 annotated tag
```

- **唯一流程**：版本提交 → `release.ps1` → `release.ps1 -Publish` → GitHub Actions `Release` workflow 在 windows-latest 构建并创建 Release。本地不 `gh release create`，不上传本地 tgz。
- **版本与 tag**：唯一来源是 `packages/helmd/package.json` 的 `version`；fork 用 `<upstream-base>-fork.<n>`；annotated tag 必须恰好 `v<version>`。`release.ps1` 会检查 CHANGELOG 标题和两个 README 的版本化 URL。
- **名称**：Release 标题 `helm-d v<version> (fork)`；资产恰好一个 `helm-d.tgz`；安装 URL `https://github.com/ncuiigai/helm-d/releases/download/v<version>/helm-d.tgz`。
- **本地产物**：`dist-tgz/helm-d.tgz` 是待发布的唯一名字；同目录 `adwmc-helm-d-<version>.tgz` 只是 `pnpm pack` 的中间产物。封印使用随机 IV，本地与 CI 的 sha256 不同是正常的，以 Release 正文的 CI sha256 为准。
- **不可变**：已存在 tag 或同 tag Release 时本地 preflight / workflow 直接失败，不覆盖已上传 asset。需要修正就 bump 版本发新版本。
- **构建后自检**：workflow 创建 Release 后会下载 `helm-d.tgz` 并核对发布资产只有它、sha256 等于本次构建；不通过则该 run 失败。

### 发布后核验

```powershell
gh release view v<version> --repo ncuiigai/helm-d --json assets  # 恰好一个 helm-d.tgz
gh run list --repo ncuiigai/helm-d --workflow release.yml --limit 5
```

> 安装/更新文档一律使用带版本的 `releases/download/v<version>/helm-d.tgz`。不要把 `releases/latest/download/*` 写进 profile 依赖：滚动资产会让 pnpm 的 sha512 失配（Issue #5，`ERR_PNPM_TARBALL_INTEGRITY`）。
## 3. 改人格 / preset 的流程

1. **运行时人格编辑 `packages/helmd/presets/profiles/ds4.1f.md`**，overlay 编辑同目录对应档位；`persona.txt` 仅做 preset sanity。`presets/preset.yml` 提供 picker 字段。**不要手改 `preset.generated.patch.yml`**——它是生成物
2. 本地验收用 `.\scripts\repack.ps1 -Development`（输出 `dist-tgz/dev/`；自动执行 gen-preset 生成 `packages/helmd/preset.generated.patch.yml`）
3. 本机生效：重启 dsh 即可——preset 随包组合，没有部署目录要抄。现役 profile 若是指向 `packages/helmd` 的开发符号链接，repack 完就是最新；商店/压缩包安装的用户跑一次
   ```powershell
   & "$env:USERPROFILE\.dsh\profiles\web\node_modules\@adwmc\helm-d\scripts\setup-preset.ps1"
   ```
   （它只在包内重生成 `preset.generated.patch.yml`，不写 `~/.dsh` 任何位置）
4. 重启会话选 `helmd` preset 验证（见 §8 护栏断言）

> 单源规则：运行时正文以 profiles 为准，`persona.txt` 不承担运行时注入。
>
> 宿主升级后必须重跑一次 repack（或 `node scripts\gen-preset.mjs && node scripts\gen-preset.mjs --check`），否则生成物还停留在旧宿主形状。`gen-preset --check` 非 0 时**按状态区分**：
> - **`HOST UPGRADED`**（生成物头部指纹 `# gen-preset: host=<sha256>` 与现宿主 standard 不一致）＝宿主 dsh 已升级，平台行过期，重新生成/重装即可；
> - **`STALE … content drifted`**（指纹一致但产物与生成不符）＝persona.txt 或手改导致漂移，走本流程第一步同步；
> - **`NOT GENERATED`**＝产物缺失（未跑过生成）；**`LEGACY_PRESET`**＝产物没有头部指纹，来源不可证，只报告不覆写。
>
> 宿主低于 0.1.7 时生成器**直接报错且不写任何文件**（旧宿主读不到 `plugins:` 组合行），此时保留 tgz 内随包产物。

## 4. Registry（awesome-dsh-plugin）维护

- 入口文件：上游 `data/plugins/ADWMC__helm-d--packages-helmd.yml`（subpackage 形态，monorepo 必须）
- 描述里的**数字声明会被 reviewer 和 decay scan 对照代码核验**（工具数、版本号）。改了工具集必须同步：
  - README.md / README.en.md 的徽章行和目录树行
  - registry yml 的 en/zh description（需向上游提 PR）
- 当前计数基准：14 个工具（路由/知识 4 + Case 生命周期/假设 8 + toolbox 2）。自写的领域执行器、主动侦察/PoC/OOB 和重复参考读取入口不再注册；专业分析通过外部工具执行，原始输出入 Case。`tool-catalog` 检查将本行数字与实际注册名核对。
- fork `ADWMC/awesome-dsh-plugin`：PR 合并后即可删（`gh repo delete --yes`）；再提 PR 时重新 fork 即可

### 4.1 各商店收录台账（2026-09-14/15，v0.3.1）

| 商店 | 机制 | 凭据 | 状态 |
|------|------|------|------|
| dshmarket.com（awesome-dsh-plugin） | 条目 yml PR，CI 校验 READMEs 与 data 一致 | [#5111](https://github.com/awesome-dsh-plugin/awesome-dsh-plugin/pull/5111) | CI 绿，待合并；合并后删 fork |
| dsh-plugin.shop（losebird/dsh-plugin-market） | `registry/curated/*.json` PR（站点 JS 表单最终落这里；爬虫按 `dsh-plugin` topic 扫描 + curated） | [#31](https://github.com/losebird/dsh-plugin-market/pull/31) | 待合并；合并后删 fork `ADWMC/dsh-plugin-market` |
| DSH-Store（AI-Scarlett） | 开 issue 只填仓库地址 + monorepo 子路径，机器人静态预检 → 8h Catalog 周期全过自动上架（fail-closed） | [#877](https://github.com/AI-Scarlett/DSH-Store/issues/877) | 待机器人预检；被拒看 issue 评论补材料 |
| DSH Market（2BingLing） | 开 issue 模板字段，每日 06:00 自动收录管道（topic `dsh-plugin` 也可被扫描进候选池） | [#157](https://github.com/2BingLing/dsh-market/issues/157) | 待次日管道 |

台账维护规则：

- 每次发版后四家都要走一遍同步：描述里的数字（工具数/参考文档数）必须与 `tool-catalog` 基准和打包树实测一致——CONTRIBUTING 明文「描述与代码核对，夸大即打回」
- awesome-dsh-plugin 的 PR 若改了 `data/plugins/*.yml`，**必须同时重新生成 READMEs**（`node scripts/generate-readme.mjs`，须在 fork 目录里跑——脚本按 cwd 找 README）；CI 会机械比对
- 商店搜索命中靠条目文本：README 首屏与各条目 description 里保留「逆向 / 渗透 / 破解 / 脱壳 / reverse / pentest / bypass」等真实能力词（均有 references/ 实据），改文案时别删

## 5. 已知坑位表（全部踩过）

| 坑 | 症状 | 对策 |
|----|------|------|
| pnpm 同版本跳装 | add 显示 Done 但内容没换 | bump 版本，或删 `profiles\web\node_modules\@adwmc\helm-d` + 删 deps 条目再 add |
| 相对路径 ENOENT | `dsh plugin add ..\x.tgz` 找不到文件 | dsh 在 profile 目录里解析路径，**永远绝对路径** |
| `node -e` argv 索引 | 内联脚本报 bad-path/静默失败 | `-e` 模式参数从 `process.argv[1]` 起；脚本文件模式才是 `[2]` |
| PowerShell `(if ...)` 表达式 | PS5 运行时报 "'if' is not recognized" | if 结果赋变量再拼接；发布前用 Parser::ParseFile 验语法 |
| GitHub API 匿名限流 | update.ps1 报 403 | `$env:GH_TOKEN = gh auth token` 再跑 |
| bash 测 Windows 路径 | WSL 报 No such file | 用 `/mnt/c/...` 形式传给 `bash -n` |
| 强降级 | dev 新版被 latest release 覆盖 | update 脚本自带守卫；绕过需显式 `-AllowDowngrade` |
| 手抄 preset 平台行 | 宿主升级后组合出残废工具目录（2026-08-26：44 工具、零平台工具、bootstrap 两件套消失） | preset 一律由 `gen-preset.mjs` 从宿主 standard 派生；重生成产物后**必须**开测试会话断言（§8 护栏） |
| 重复运行安装器 | 内容未变却改写文件 ⇒ 运行中宿主按文件戳重建 standing mount，可能报 `already registered` | 生成器对相同内容保持文件 mtime；内容实际变化后仍须重启 dsh 再开新会话 |
| 以为插件会盲修 preset | 有指纹头（`STALE` / `HOST_UPGRADED`）的开机自动重生成；无指纹头（`LEGACY_PRESET`）只报告 | 自动修复只认"能证明是本包产物"的文件（指纹头即证明），写前留 `.bak`，改完仍须重启 + §8 断言；`HELMD_AUTO_HEAL=0` 全部只报告，`=1` 连手写文件也覆盖 |

## 6. 更新脚本用法（自用/分发同一套）

### 终端调用契约

- Windows 会话的原生终端工具名是 `pwsh`，需要执行 PowerShell、文件、进程、
  包管理或网络命令时直接调用它。
- WSL 不是独立的 helmd 工具；通过 `pwsh` 执行 `wsl.exe -- bash -lc 'command'`，
  指定发行版时使用 `wsl.exe -d <distro> -- ...`。
- Linux 会话使用工具列表中的 `bash`。不要因为不存在 `powershell`、`shell`、
  `exec` 或 `terminal` 这些别名，就推断终端不可用。

```powershell
.\scripts\update.ps1                # 有新版才更新（含旧包卸载）
.\scripts\update.ps1 -CheckOnly     # 只看两版号
.\scripts\update.ps1 -Force         # 等版本强制重装
./scripts/update.sh [--check|--force|--allow-downgrade]
PROFILE=headless ./scripts/update.sh   # 非 web profile
```

update 每次运行都执行旧包清扫：剥 deps 里非 helmd 的 `@helm-d/*` 条目 + 删 node_modules 残留（含 pnpm tmp 目录）。

## 7. 本机环境速查

```
repo            <clone>\helm-d（origin=ncuiigai/helm-d，默认分支 fiction-mode）
profile         %DSH_HOME%\profiles\<profile>\
工具链          .\scripts\release.ps1 通过 _env.ps1 定位 Node >=22.19 与 pnpm 11.7.0
宿主样本        scripts/checks/fixtures/dsh-host-manifest.json（最新 0.4.1-alpha.1）
preset          随包 packages\helmd\preset.generated.patch.yml（由 gen-preset 从宿主 standard 派生）
tgz 缓存        %USERPROFILE%\.dsh\.tgz-cache\
版本化下载      https://github.com/ncuiigai/helm-d/releases/download/v<version>/helm-d.tgz（profile 依赖用这个）
商店页          https://dshmarket.com/p/ADWMC/helm-d--packages-helmd/
PR #2708        已合并 (2026-08-23)
当前版本        见 packages/helmd/package.json（以它为准，勿信记忆）
```

## 8. 改动后必须过的验证

- [ ] `pnpm build` 无错
- [ ] `pnpm peers check` 无问题（依赖图 cohort 与宿主一致，无跨 cohort peer）
- [ ] `pnpm test:checks` 全部绿（自动跑 `scripts/checks/*.check.mjs`；host seam 那几份直接跑在宿主真实 `dsh-session` 包上，宿主换访问器即红，不必等真机会话才暴露）
- [ ] 手工验收脚本（不进 run-all，按需跑）：`node scripts/checks/session-timing.mjs`（解压 session.v3.jsonl.zstd 做 step/turn 耗时归因）
- [ ] mock-ctx 工具数与 README/registry 一致（由 `pnpm test:checks` 的 `tool-catalog` 机械核对，无需手数）
- [ ] `repack` 后 tgz 为 13 文件封印形态（含 pnpm pack 自动带入的 LICENSE）：`payload.dat` 仅含运行时 `.real/` 模块与预设/安装脚本（不含旧领域工具或领域脚本），不含 `presets/persona.txt`、`presets/profiles/`、明文 `scripts/`；含 `preset.generated.patch.yml` + `presets/preset.yml` + `presets/profiles.dat`，且**不再**含任何 `agent.cordis.yml`
- [ ] `verify-pack --require-sealed` 解封 `payload.dat`，确认 `scripts/gen-preset.mjs` / `setup-preset.{ps1,sh}` 与两个真实入口都在（缺失即红）
- [ ] setup-preset 从安装位置跑通，输出 `unchanged:`（即与仓库产物逐字节一致）
- [ ] `dsh web --dump-config` 里出现 `- id: preset-helmd` / `config: id: helmd` / 末行 `@adwmc/helm-d/agent`，且 preset 的 plugins 行集合 = 宿主 standard 行 + `helmd`（0.1.7 的挂载证明，不需要开真机会话）
- [ ] release 恰好一个资产 `helm-d.tgz`，sha256 与 Release 正文一致（workflow 自动下载核对）
- [ ] **preset 护栏**（每次改动 `preset.generated.patch.yml` 产物后）：新开 helmd-preset 测试会话，读首条 `request/header`——首轮 tools 恰为 `[pwsh, read]`（Windows）或 `[bash, read]`（Linux/macOS），晋升后全量目录含 helmd 域工具 + 平台工具且 ≥60 个。不达标立即回滚 `.bak` 并查 `dev-docs/incident-2026-08-26-preset-stale-generation.md` §4（本地归档，不入库）
  - 产物结构那一半已自动跑：自动修复后 `health.autoHeal` 会带 `artifact check OK (N rows …)`（行集合 = 宿主 standard + helmd、无重复 id、helmd 行恰好一次、persona 激活行在）——失败会写成 `ARTIFACT CHECK FAILED: …`
  - 真机会话那一半（首轮平台 shell + read）仍需操作者手跑：它要在重启后的宿主里发起请求，无法由宿主进程自证
- [ ] **破甲热切换**（改动 persona / profile overlay 后）：`POST /api/helmd/profile {"id":"stealth"}` 应返回 200 且 `activeId=stealth`，`$DSH_HOME/storages/helmd/profile.json` 同步写入；再发下一条消息应携带 stealth body（= core + overlay），全程无需重启。`profile-switch.check.mjs` 覆盖 section 替换与持久化

## 封印内容检查

在仓库根目录执行 `pwsh -File scripts/repack.ps1 -Development` 生成并校验封印包（内部执行 `verify-pack --require-sealed`），输出到 `dist-tgz/dev/`，不可上传为正式 release；再用 `node scripts/verify-pack.mjs --require-sealed` 复核。fork 不把封印产物入库，上游 `scripts/check-sealed.mjs` 对照入库产物的检查不适用于本 fork。正式打包要求干净的版本 tag checkout（`release.ps1` 的 preflight 用 `-Preflight` 在打 tag 前调用），拒绝覆盖已有的同版本 tgz。
