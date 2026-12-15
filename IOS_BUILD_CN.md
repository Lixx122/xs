# 用 GitHub Actions 云编译 iOS 版（无需 Mac）

本工程已内置工作流 `.github/workflows/build-ipa.yml`，可在 GitHub 免费的 macOS 机器上
自动编译出**未签名 IPA**。个人 Apple ID 签名的应用有效期 7 天，过期需重新签名安装。

## 一、上传到 GitHub
1. 注册 / 登录 GitHub，右上角 **+ → New repository**，仓库名随意（如 `jianshan-ios`），
   选 **Private** 或 **Public** 均可，**创建时不要勾选 README / .gitignore / License**（保持空仓库）。
2. 解压 `Jianshan-1.0-iOS-MOD.zip`，得到 `Jianshan-1.0` 文件夹。
3. **推荐：用脚本一键上传并触发编译**
   - 在 `Jianshan-1.0` 文件夹里双击 `上传并编译.bat`（或在终端里执行
     `python upload_and_build.py`）；
   - 按提示输入仓库地址，例如 `你的用户名/jianshan-ios`（也可以粘贴 `https://github.com/你的用户名/jianshan-ios.git`）；
   - 脚本会自动初始化 git、提交全部文件（含隐藏的 `.github` 工作流）、推送到 `main` 分支并打开 Actions 页面；
   - 推送（push）会自动触发 `Build iOS IPA (unsigned)` 工作流，无需再手动点 Run workflow。
   - 需要本机已安装 Git 和 Python 3；如果双击 bat 没反应，可在终端运行
     `python upload_and_build.py --repo 你的用户名/仓库名`。
4. **手动上传（备选）**：把该文件夹**里面**的全部内容（`Folio.xcodeproj`、`Reader`、`Android`、
   `docs`、`Tools`、`LICENSE`、`NOTICE.md`、`README.md`、`IOS_BUILD_CN.md`、`upload_and_build.py`、
   `上传并编译.bat`，以及隐藏文件夹 `.github`）上传到仓库根目录。注意不要多套一层
   `Jianshan-1.0/` 文件夹。
   - 命令行方式（在解压后的 `Jianshan-1.0` 目录里执行）：
     ```bash
     git init
     git add -A
     git commit -m "init"
     git branch -M main
     git remote add origin https://github.com/<你的用户名>/<仓库名>.git
     git push -u origin main
     ```
   - 不想装 git：网页上传时如果 `.github` 目录没被带上，可在仓库页面点 **Actions →
     New workflow → set up a workflow yourself**，把工程里 `.github/workflows/build-ipa.yml`
     的全部内容粘贴进去，右上角 Commit changes 即可（文件名保持 `build-ipa.yml`）。

## 二、运行工作流并下载 IPA
1. 打开仓库的 **Actions** 标签页，若提示启用 Actions 就点启用。
2. 左侧点 **Build iOS IPA (unsigned)**，右侧点 **Run workflow**，分支选 `main`，点绿色按钮。
3. 等待约 3–8 分钟，任务变绿后点进去，页面底部 **Artifacts** 下载
   `Jianshan-1.0-unsigned-ipa`，解压得到 `Jianshan-1.0-unsigned.ipa`。
   - 如果任务是红的，展开失败的步骤，把报错行（`error:` 所在行）发给我即可修复。
4. 同一个 Artifacts 里的 `build-log` 是完整编译日志，排查问题时可以发给我。

## 三、在 Windows 上把 IPA 装到 iPhone
未签名的 IPA 不能直接安装，需要用你的 Apple ID 签名：
1. 在 Windows 安装 **Sideloadly**（官网 sideloadly.io）；也可以选用 AltStore、爱思助手。
2. 手机连电脑，打开 Sideloadly，把 `Jianshan-1.0-unsigned.ipa` 拖进去，
   输入你的 Apple ID，点 Start 完成签名安装。
3. 手机上首次安装后，到 **设置 → 通用 → VPN 与设备管理** 信任你的开发者证书；
   若系统提示需要开启开发者模式（设置 → 隐私与安全性 → 开发者模式），开启并重启。
4. 免费 Apple ID 签名的应用 7 天后失效，到期用 Sideloadly 重新签一次即可。

## 四、说明
- 工程 Bundle ID 已改为 `com.jianshan.folio.mod`，显示名仍为「见山」，版本号 1.0（构建号 30）。
  若签名时提示 Bundle ID 不可用，可在 `Folio.xcodeproj/project.pbxproj` 里搜索
  `com.jianshan.folio.mod` 换成其他唯一值（两处），或在 Sideloadly 里修改 Bundle ID。
- 工作流只做编译打包，不涉及 Apple 账号和签名；签名只在你本机用 Sideloadly 完成。
