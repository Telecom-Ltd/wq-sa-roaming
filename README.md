# WQ Files + SA 漫游（一体版）

作者：[Telecom-Ltd](https://github.com/Telecom-Ltd) · 仓库：[Telecom-Ltd/wq-sa-roaming](https://github.com/Telecom-Ltd/wq-sa-roaming) · [发行版下载](https://github.com/Telecom-Ltd/wq-sa-roaming/releases)

把 SA 漫游功能直接做进 WQ Files，用它现有的沙盒外访问能力一键完成替换，不再需要 Acrobat 中转、手动搬文件。支持 iOS 27.0.1 及以上（WQ 本身支持 iOS 15–27）。

## 功能（App 内新增「SA漫游」入口）

- **当前状态**：卡1/卡2 当前指向、BundleLinks 权限、系统版本，实时读取
- **选项**：卡槽（卡1/卡2/双卡）、基带（高通/苹果，高通自动锁定 NonPublic）、替换目标（NonPublicNetwork / CMCC 46000 / 自定义）、替换后锁定目录开关、直达设置跳转方式
- **数据修改**：
  - 自定义目标路径（校验必须在 `/System/Library/Carrier Bundles/iPhone/` 下）
  - 卡1/卡2 原指向记录、APN 记录、备份后缀（默认 `.bak`）
  - 手动改链接指向（切换目标时保留原备份）
  - BundleLinks 权限锁定 / 解锁
  - 复制 BundleLinks 路径、carrier.plist 路径（系统分区只读，plist 只能查看，APN 在设置里核对）
- **操作**：一键开启 SA（备份原链接 → 替换指向 → 校验 → 锁定目录，失败自动回滚）、一键还原、刷新状态
- **直达设置**：蜂窝网络、蜂窝数据选项、双卡移动数据、个人热点、飞行模式、关于本机、通用、传输或还原

安全规则：原链接只改名备份、绝不删除；当前文件不是符号链接时拒绝修改；备份已存在且当前不是 SA 链接时拒绝覆盖；还原只删 SA 链接。

## 编译（GitHub + Xcode）

把本目录内容放到你的 GitHub 仓库根目录（含 `.github/workflows/build-wq-sa.yml`），在 Actions 页手动运行 **Build WQ Files + SA roaming**，或 push 到 main 自动触发。流水线会：

1. 拉取上游 `kolbicz/WQFiles`
2. 注入 `WQSA.h` / `WQSA.m` 并把 `WQSA.m` 加进 `build.sh` 编译列表
3. 用 macOS 上的 Xcode 工具链编译，产出两个 IPA（Artifacts 下载）：
   - `WQFiles-SA.ipa`：worse_query 版，签名必须保留 App Group
   - `WQFiles-SA-hotd0g.ipa`：hotd0g 权限版

下载后用 AltStore / SideStore 或你的签名工具签名安装（保留 App Group），打开 App 就能看到「SA漫游」入口。

本地 Mac 编译：把 `WQSA.h`、`WQSA.m` 放进 WQ Files 源码根目录，在 `build.sh` 的 clang 源文件列表里加上 `WQSA.m`，运行 `./build.sh`。

## 使用

1. 把要开启 SA 的卡设为上网卡（SA漫游页 → 直达设置 → 双卡移动数据）。
2. 选卡槽和基带，点「一键开启 SA 漫游」，确认。
3. 重启手机，到蜂窝设置确认 5G / 独立 5G，APN 仍为记录值（如 cmhk），打电话不掉 5G 即成功。
4. 出问题点「一键还原」再重启。系统更新、换卡后可能被还原，重做一遍即可。

## 开源声明

本项目以 **GPL-3.0-or-later** 发布，完整许可文本见 `LICENSE`，署名与上游说明见 `NOTICE.md`。

- 上游：[WQ Files](https://github.com/kolbicz/WQFiles) by kolbicz，GPL-3.0-or-later
- worse_query 技术：forcequit (Taj C)，GPL-3.0-or-later
- hotd0g 技术：lost (@lost_fnm)，GPL-3.0-or-later
- 本项目改动：新增 `WQSA.h` / `WQSA.m` SA 漫游模块与 GitHub Actions 编译/发布流水线，同样以 GPL-3.0-or-later 发布；对应源码即本仓库与上游仓库。

只在自己的手机上操作，不提供任何担保。
