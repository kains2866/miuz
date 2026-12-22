# miuz 应用内更新发布指南

miuz 面向 Apple Silicon，最低系统为 macOS 26.0。正式安装身份是 `com.kains.miuz`。Sparkle 2.11.0 负责检查、验证和安装。自动检查按 24 小时间隔调度，可在设置中关闭。App 菜单支持随时手动检查和打开浏览器下载。下载完成后可查看更新说明、跳过本版或退出安装。

## 首次配置

源码仓库 `kains2866/miuz` 保持私有。发行构建通过 `kains2866/miuz-releases` 的正式 Latest Release 获取 `appcast.xml`。部署前需创建并确认该分发仓库可匿名访问。源码构建未配置正式公钥时，App 菜单链接到源码仓库现有的 Releases 页面。

| 内容 | 发布约定 |
| --- | --- |
| Release 标签 | `vX.Y.Z`，对应 `CFBundleShortVersionString` |
| 构建号 | `CFBundleVersion` 为递增的正整数 |
| 手动安装 | `miuz-X.Y.Z-macOS-arm64.dmg` |
| 应用内安装 | `miuz-X.Y.Z-macOS-arm64.zip`，顶层为 `miuz.app` |
| 清单 | `appcast.xml`，签名并内嵌更新说明，ZIP URL 固定到版本标签 |
| 校验和 | `miuz-X.Y.Z-macOS-arm64.sha256`，记录上面三件附件 |

从 [Sparkle 2.11.0 Release](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0) 下载 `Sparkle-2.11.0.tar.xz`，验证 GitHub 列出的 SHA-256，将 `MIUZ_SPARKLE_BIN` 设为解压后的 `bin` 路径。生产账号使用 `com.kains.miuz`，与测试密钥及其他产品独立。首次设置前核对是否已有本产品正式签名密钥与加密备份。仅在确认从未配置时运行 `generate_keys --account com.kains.miuz`。使用 `-p` 读取公钥。保留私钥于发布机钥匙串，并在受控位置保留加密备份。

2.6.1 的发行构建没有 miuz 签名更新源。发布启用更新的首版时，通过现有渠道提供一次 DMG 过渡安装。保持 Bundle ID，并用临时资料库验证历史版本升级后仍能打开数据。

## 每次发版

1. 固定源码提交，递增版本和构建号。用 `scripts/verify.sh` 验证该提交，并按[发布审计](../scripts/README.md#发布与仓库审计)核对实际发布内容。
2. 通过既有 Release 构建脚本签名，并为产物注入已核对的 Sparkle 公钥。保留构建匹配的 dSYM 归档。可选 Developer ID Application 公证发行，或按 epicz 的方式使用 Apple Development 签名。使用后者时，将下方签名身份改为发布机的 Apple Development 证书，并在发行说明注明未经过 Apple 公证。

   ```bash
   export MIUZ_UPDATE_PUBLIC_ED_KEY="$("$MIUZ_SPARKLE_BIN/generate_keys" --account com.kains.miuz -p)"
   export CODE_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)'
   export DEVELOPMENT_TEAM='TEAMID'
   export CRASH_SYMBOL_ARCHIVE_DIR='/path/to/symbols/archive'
   export CRASH_SYMBOL_BACKUP_DIR='/path/to/symbols/backup'
   CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Manual CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
     OUTPUT_DIR='/path/to/release-build' ./scripts/build_app.sh Release
   ```

3. 打包签名 App。Apple Development 发行使用 `./scripts/package_updates.sh --apple-development "$app" /path/to/release-notes.md /path/to/new-output-directory`，跳过下方 Apple 公证命令。该模式同样验证 App 签名、对应的 Sparkle 公钥、签名 appcast 和 ZIP，并签名 DMG。使用 Developer ID 时，先公证并装订 App，再运行默认打包流程公证和装订 DMG。

   ```bash
   export MIUZ_UPDATE_NOTARY_PROFILE='your-notarytool-profile'
   app='/path/to/release-build/miuz.app'
   ditto -c -k --sequesterRsrc --keepParent "$app" /path/to/notary-submission.zip
   xcrun notarytool submit /path/to/notary-submission.zip \
     --keychain-profile "$MIUZ_UPDATE_NOTARY_PROFILE" --wait
   xcrun stapler staple "$app"
   ./scripts/package_updates.sh "$app" /path/to/release-notes.md /path/to/new-output-directory
   ```

4. 在分发仓库创建草稿，上传四件更新附件。核对版本、源码提交、附件名、大小和 GitHub digest。按仓库许可条款随发行提供对应源码。首次公开分发前，审计附件和对应源码，确认分发范围。发布为正式 Latest 后，从匿名会话重新下载附件并运行 `shasum -a 256 -c`。首次发布可访问后，将 `pages/index.html` 的下载按钮指向分发仓库，同时更新 `pages/version.json` 中的发布和 DMG URL。保留已发布标签的原始文件。
5. 在隔离资料库和签名一致的旧版上，验证检查、安装、重启、版本和数据。若需要撤回有问题的版本，先阻止继续分发，再以更高的短版本和构建号发修复；已经升级的客户端不会自动降级。

## 隔离验收

使用图形会话、Apple Development 签名和 Sparkle 2.11.0 的工具。测试通过系统辅助功能操作临时应用的菜单和提示框。以下流程使用 Debug App 的临时副本、单独的 Bundle ID、测试资料库、一次性签名密钥和回环 HTTP 服务。正式构建仅接受配置好的 GitHub HTTPS 更新源。

```bash
./scripts/build_app.sh Debug
MIUZ_SPARKLE_BIN='/path/to/Sparkle/bin' \
  python3 scripts/test_update_install.py /path/to/Debug/miuz.app
```

脚本验证错误清单签名、错误 Bundle ID、降级、暂缓下载、网络中断、打开导入 sheet 时阻止安装，以及安装成功后重启并保留测试资料库。在正式发行前，使用旧发行版补测下载途中取消、编辑草稿和活动资料库写入。

已到安装阶段时，应用会保护打开的 sheet、批量歌曲编辑器、标记为已编辑的窗口、进行中的资料库任务和已排队的变更。解除阻塞后可再次确认安装。App 原有退出准备负责保存播放记忆、偏好统计和 DSP 设置，并停止 QQ 音乐 helper。
