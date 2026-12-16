# 发版：Developer ID 签名与 Apple 公证

配置完成后，推送 `v*` 标签就会由 `.github/workflows/release.yml` 自动完成以下步骤：

1. 构建 Apple 芯片（arm64）和 Intel（x86_64）两个安装包。
2. 用 Developer ID 签名，开启加固运行时和安全时间戳。
3. 提交 Apple 公证并把公证票据盖章进 App。
4. 上传到一个草稿 Release。

在下面的配置做完之前，这个 workflow 显示为「跳过」，原来的发版方式不受影响。

## 一次性配置

### 1. Apple 开发者证书与公证密钥

1. **加入 Apple Developer Program。** 个人账号即可，99 美元/年。
2. **创建「Developer ID Application」证书。** 只有账号持有人（Account Holder）能创建，任选一种方式：
   - 在 Xcode 里：Settings › Accounts › 选中团队 › Manage Certificates › 左下角 + › **Developer ID Application**。
   - 在网页上：developer.apple.com › Certificates › + › **Developer ID Application**（选 G2 Sub-CA）。证书签名请求（CSR）用「钥匙串访问 › 证书助理 › 从证书颁发机构请求证书」生成。
3. **导出证书为 `.p12`。** 打开「钥匙串访问 › 登录 › 我的证书」，右键「Developer ID Application: 名字 (TEAMID)」› 导出，格式选 `.p12`，并设一个密码。
4. **创建公证用的 API Key。** 打开 App Store Connect › 用户和访问 › 集成 › App Store Connect API › 团队密钥 › 生成，访问权限选「开发者」。
   - 下载 `AuthKey_XXXXXXXXXX.p8`，**只能下载一次**。
   - 记下 Key ID，以及页面上方的 Issuer ID。

### 2. GitHub 仓库设置

1. **创建 `release` 环境：** Settings › Environments › New environment，名称填 `release`。
   - **Required reviewers：** 勾选自己。之后每次发版都要你在 Actions 页面点批准，才能用到证书。
   - **Deployment branches and tags：** 选 Selected branches and tags，添加一条 Tag 规则 `v*`。
   - **Environment secrets：** 添加下面 5 项。

     | Secret | 内容 |
     | --- | --- |
     | `DEVELOPER_ID_P12_BASE64` | `base64 -i DeveloperID.p12 \| pbcopy` 复制出的内容 |
     | `DEVELOPER_ID_P12_PASSWORD` | 导出 `.p12` 时设的密码 |
     | `NOTARY_KEY_P8_BASE64` | `base64 -i AuthKey_XXXXXXXXXX.p8 \| pbcopy` 复制出的内容 |
     | `NOTARY_KEY_ID` | API Key 的 Key ID |
     | `NOTARY_ISSUER_ID` | Issuer ID |

2. **打开发版开关：** Settings › Secrets and variables › Actions › Variables，新建仓库变量 `MSNIP_RELEASE_SIGNING`，值为 `true`。不设这个变量，workflow 就不会运行。
3. **处理本机副本：** 把本机的 `.p12` 和 `.p8` 存进密码管理器，然后删除。

### 3. 本机（可选）

- **在本机打公证包：** 先把公证凭据存进钥匙串，再用 `--release` 构建。
  ```bash
  xcrun notarytool store-credentials peekly-notary \
    --key AuthKey_XXXXXXXXXX.p8 --key-id <Key ID> --issuer <Issuer ID>
  MSNIP_NOTARY_PROFILE=peekly-notary bash scripts/bundle.sh --release --arch arm64   # Intel 版换成 --arch x86_64
  ```
- **日常构建也用 Developer ID 证书签名（推荐）：** 在 `~/.zshrc` 里加一行：
  ```bash
  export MSNIP_SIGN_IDENTITY="Developer ID Application: 名字 (TEAMID)"
  ```
  - 这样本机编译版和正式版的签名身份一致，两者来回安装时不用重新授予「屏幕录制」和「辅助功能」。
  - 从现在的「Peekly Local Signer」切换过来后，需要重新授权一次。
  - 本机构建不需要公证。

## 每次发版

1. **改版本号：** 修改 `scripts/bundle.sh` 里的 `VERSION`，提交并推送到 `main`。
2. **打标签并推送：** `git tag v1.0.0 && git push origin v1.0.0`。不要先用 `gh release create` 建 Release，workflow 会自己建草稿。
3. **批准运行：** 在 Actions › Release 里批准 `release` 环境，然后等它跑完。编译加两次公证大约需要 15–30 分钟。
4. **发布 Release：** 在 Releases 页面打开草稿，补上更新说明后发布。

**公证失败时：**
- Job 日志里会打印 Apple 返回的公证日志。
- 如果代码没改，只是网络或 Apple 服务的临时问题，直接 Re-run 即可。
- 如果需要改代码，改完后删除这个标签再重新打标签推送。
- workflow 只会覆盖草稿 Release 里的安装包。

## 第一个公证版需要顺带做的事

- **README：** 在 `README.md` 和 `README_ZH.md` 里删掉 `xattr -cr` 和「ad-hoc 签名」相关的说明和常见问题，改成下载解压后直接打开。
- **Release 说明：** 写明从旧版本升级后，要重新授予一次「屏幕录制」和「辅助功能」，因为签名身份从 ad-hoc 换成了 Developer ID。
  - 如果系统设置里 Peekly 的开关是打开的但不生效，先用 − 删掉这一项，再重新添加。
  - 之后的版本不用再授权。

## 到期、泄露与安全

- **证书到期：** Developer ID 证书有效期 5 年。签名时带了时间戳，所以证书过期或会员到期后，已发布的版本仍能正常打开，只是不能再签新版本。
- **吊销证书：** 证书一旦吊销，用它签过的版本可能会被 Gatekeeper 拦截。所以只有 `.p12` 泄露时才吊销，然后重新签发证书，并更新 Secret。
- **API Key 泄露：** 在 App Store Connect 里撤销这个密钥，再生成一个新的。
- **Secrets 隔离：** Secrets 只在 `release` 环境里可见，PR 和普通推送触发的 workflow 都拿不到。
- **第三方 action：** workflow 只用了固定到 commit 的 `actions/checkout`。
- **签名材料：** 证书导入到临时钥匙串里，job 结束时会删除。
