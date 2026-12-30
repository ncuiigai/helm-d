# Release 说明（fork）

Release 由 `.github/workflows/release.yml` 在 `v*` tag push 时创建；不要用 `gh release create` 上传本地 tgz，也不要手工覆盖已有 Release。完整契约与操作步骤见 [开发指南的打包与发布节](development.md#打包与发布)。

## 固定字段

- **标题**：`helm-d v<version> (fork)`
- **资产**：恰好一个 `helm-d.tgz`；tag 固定，不提供 `helmd.tgz` 或版本化 tgz 别名。
- **正文**：由 workflow 生成，包含构建 tag、commit、`helm-d.tgz` 的 sha256；当前格式如下。

```text
Sealed bundle built from v<version> (<commit-sha>).

`helm-d.tgz` sha256: `<sha256>`

This is a fork build: it carries the creative-writing profiles (fiction / fiction-t5 / fiction-t2) and leaves upstream's security tooling intact.
```

About 页“更新日志”读取 Release 正文；`checks: 45/45 PASS` 等验证数字以 CHANGELOG 对应版本段为准。

## 发布后核验

```powershell
gh release view v<version> --repo ncuiigai/helm-d --json assets
gh run list --repo ncuiigai/helm-d --workflow release.yml --limit 5
```

workflow 创建 Release 后会自行下载 `helm-d.tgz`、核对唯一资产名与 sha256；该步骤失败即该次发布失败。需要修正时发新版本，不覆盖已发布资产。
