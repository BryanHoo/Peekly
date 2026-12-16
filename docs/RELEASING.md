# Developer ID 签名与 Apple 公证

[Release 工作流](../.github/workflows/release.yml) 在 Apple 芯片运行器上生成 `Peekly-v<版本>-macOS-arm64.zip`。应用使用 Developer ID 签名，启用加固运行时并添加安全时间戳，然后提交 Apple 公证、装订票据并通过 Gatekeeper 复核。ZIP 文件名与应用内更新匹配。

## GitHub Actions 凭据

在 Peekly 仓库的 Settings › Secrets and variables › Actions 中配置与 Reclip 相同的仓库 Secrets。

| Secret | 内容 |
| --- | --- |
| `APPLE_CERTIFICATE` | 包含 Developer ID Application 证书和私钥的 Base64 编码 `.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | `.p12` 导出密码 |
| `APPLE_SIGNING_IDENTITY` | Developer ID Application 证书完整名称或 SHA-1 指纹 |
| `APPLE_ID` | 公证使用的 Apple 账户 |
| `APPLE_PASSWORD` | 该账户的 App 专用密码 |
| `APPLE_TEAM_ID` | Developer ID 证书所属的 Apple Developer 团队 ID |

## 验证与发版

1. 验证打包时，在 Actions › Release › Run workflow 选择要验证的分支。运行结束后从 Artifacts 下载经过签名和公证的 ZIP。
2. 发版时，更新 `scripts/bundle.sh` 中的 `VERSION`，提交并推送到 `main`，再创建并推送匹配的版本标签，例如 `v1.3.2`。工作流会创建或更新对应的草稿 Release。
3. 在 Releases 页面打开草稿，补上更新说明后发布。首次从旧版 ad-hoc 签名切换时，在说明中提醒用户按系统提示重新授予屏幕录制和辅助功能权限。

临时网络或公证服务故障可在 Actions 重新运行。签名或公证失败时，查看对应步骤的日志。已发布的 Release 会拒绝覆盖安装包。

## 本机公证

将公证凭据存进钥匙串，然后在 Apple 芯片 Mac 上执行以下命令。

```bash
MSNIP_NOTARY_PROFILE=peekly-notary bash scripts/bundle.sh --release
```

本机安装多张 Developer ID Application 证书时，可以设置 `MSNIP_SIGN_IDENTITY` 以选择证书。脚本也接受 `APPLE_ID`、`APPLE_PASSWORD`、`APPLE_TEAM_ID`，或 `MSNIP_NOTARY_KEY`、`MSNIP_NOTARY_KEY_ID`、`MSNIP_NOTARY_ISSUER`。
