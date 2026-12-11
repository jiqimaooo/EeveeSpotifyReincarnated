# EeveeSpotifyReincarnated — Enhanced Fork (@jiqimaooo)

<p align="center">
  <a href="https://github.com/jiqimaooo/EeveeSpotifyReincarnated/releases/latest"><img src="https://img.shields.io/github/v/release/jiqimaooo/EeveeSpotifyReincarnated?label=Latest%20Release&color=1ED760&style=flat-square" alt="Latest Release" /></a>
  <a href="https://github.com/jiqimaooo/eevee-spotify-hotreload"><img src="https://img.shields.io/badge/Hot--Reload-Dev%20Test%20Channel-orange?style=flat-square" alt="Hot-Reload Dev Builds" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPLv3-blue?style=flat-square" alt="License GPLv3" /></a>
  <a href="https://github.com/SideloadLabs/EeveeSpotifyReincarnated"><img src="https://img.shields.io/badge/Fork%20of-SideloadLabs%2FEeveeSpotifyReincarnated-black?style=flat-square" alt="Upstream Repo" /></a>
</p>

<p align="center">
  <a href="#中文说明">简体中文</a> · <a href="#real-device-previews--真机实拍效果">实拍效果 / Previews</a> · <a href="#english-overview">English</a> · <a href="#上游溯源致谢与开源协议--attribution-license--disclaimer">溯源与协议 / Attribution &amp; License</a>
</p>

> [!IMPORTANT]
> **项目来源与独立维护声明 / Attribution & Fork Notice**
>
> 本项目派生自开源项目 [**SideloadLabs/EeveeSpotifyReincarnated**](https://github.com/SideloadLabs/EeveeSpotifyReincarnated)（承袭 `whoeevee/EeveeSpotify` → `Meeep1/EeveeSpotifyRevivedPublic` → `SideloadLabs/EeveeSpotifyReincarnated` 的社区开源脉络），并严格遵循原项目的 [**GNU GPLv3**](LICENSE) 协议继续开源分发。
>
> 本仓库由 [@jiqimaooo](https://github.com/jiqimaooo) **作为独立增强分支持续维护**（**并非上游官方版本**），重点围绕 **自适应深浅色主题**、**iOS 26+ 液态玻璃（Liquid Glass）视觉与交互体验**、**性能调优** 及 **自定义歌词页** 等方向迭代，并按需同步上游底层 Spotify 适配。
>
> This repository is an **independently maintained enhanced fork** of [**SideloadLabs/EeveeSpotifyReincarnated**](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) (originally descended from `whoeevee/EeveeSpotify` and `Meeep1/EeveeSpotifyRevivedPublic`), maintained by [@jiqimaooo](https://github.com/jiqimaooo) under the original [**GNU General Public License v3.0**](LICENSE). It includes independent UI/UX modifications and is **not an official upstream release**; upstream compatibility updates are merged as needed.

---

## 中文说明

### ✨ 本 Fork 核心增强特性

1. **自适应深浅色主题（跟随系统 / 浅色 / 深色）**
   - 在 `外观 → 外观模式` 中支持 **跟随系统 / 浅色 / 深色** 实时无重启热切换，完整覆盖 **开启 / 关闭液态玻璃 × 浅色 / 深色** 四种组合，切回深色时无损还原 Spotify 原生深色界面。
   - **沉浸页面深色保护**：全屏播放页、歌词、卡拉 OK、Canvas、封面大图查看器（`CoverArtTiltKit`）与全幅深色推荐卡保持深色视觉与白色状态栏文字。
   - **非液态玻璃浅色深度适配**：拦截底层 `SPTEncoreIconView` 渲染实现原生底栏高对比度零闪烁切换，同步完善搜索页浅色键盘、个人中心/歌单页渐变、筛选标签胶囊、深色专辑迷你播放条智能保白字与冷启动防闪黑。
2. **统一浅色液态玻璃弹层**
   - 适配「添加到歌单 / 保存到」、「连接设备（DevicePicker）」、「音乐库 `+` 创建菜单」、「上下文菜单（含倍速变调控制）」等系统底弹层，统一呈现 iOS 26 原生浅色液态玻璃质感与柔和遮罩。
3. **iOS 26+ 液态玻璃底栏与迷你播放条增强**
   - **上滑折叠融合底栏**：列表下滑时底栏自动折叠为左右「主页 / 搜索」圆形液态玻璃按钮，并将迷你播放条无缝融入中间；支持 2–3 个 Tab 防重叠保护及侧边栏展开对称保护。
   - **迷你播放条等宽对齐 & 通透玻璃底栏（Clear Glass Dock）**：展开态胶囊与底栏精确等宽对齐，支持实时切换 `.regular` / `.clear` 玻璃材质与隐藏迷你条底部细进度条。
   - **状态横幅高度保护 & 冷启动零闪预热**：开启离线模式 / 私人听歌房出现底部横幅时保持底栏完整胶囊高度与无缝背景过渡；启动第 0 帧即预热液态玻璃，消除原生底栏闪现。
4. **首页滚动与切换 Tab 深度性能优化**
   - 主题引擎新增深色模式零遍历快路径、类标志位掩码与单帧拓扑表面缓存；`UserDefault` 新增线程安全内存解码缓存；全面削减滑动与切 Tab 期间的热路径视图遍历开销。
5. **标准三段语义化版本与自动化 `.deb` 发布**
   - 自下一大版本 **`v8.0.0`** 起采用标准三段语义化版本号（`主.次.修`），自动生成附带增量中文更新日志与 SHA-256 校验值的公开 `.deb` Release（同时保留 `rootless` 构建产物）。

### 📦 下载与使用

- **稳定正式版（推荐日常听歌）**：前往本仓库 [**Latest Release**](https://github.com/jiqimaooo/EeveeSpotifyReincarnated/releases/latest) 免鉴权下载最新 `.deb` 插件包，配合 LiveContainer / SideStore / 越狱环境注入使用。
- **⚡ 抢先测试与热更新通道（更新最快 · 体验待发 `v8.0.0`）**：
  - 前往配套测试仓库 [**jiqimaooo/eevee-spotify-hotreload**](https://github.com/jiqimaooo/eevee-spotify-hotreload)，第一时间体验尚未发布至正式 Release 的新功能与修复（当前正在高频公测 **`v8.0.0` 的 1:1 Apple Music 沉浸式自定义歌词页、原生歌词全入口零闪烁接管、迷你播放器防点击穿透** 等改动）；
  - 搭配 **LiveContainer 纯原版未注入 Spotify IPA + 两款官方匿名签名 iOS 快捷指令**（① 首次一键安装与体检 + ② 日常 2 秒极速热更新），无需反复重打包或重签名，详见测试仓库 3 步图文教程。
- **侧载配套工具建议**：侧载可使用 [LiveContainer](https://github.com/LiveContainer/LiveContainer)、[SideStore](https://sidestore.io)、[FlareStore](https://flarestore.app) 或 [RyukSign](https://github.com/faroukbmiled/RyukSign)；Safari 跳转 Spotify 链接可搭配 [OpenSpotifySafariExtension](https://github.com/BillyCurtis/OpenSpotifySafariExtension)。
- **合规红线**：本仓库及配套热更新仓库 **仅公开开源插件产物**（`.deb` / `.dylib` / 开源运行时依赖），**绝不托管或分发包含闭源 Spotify 二进制的 `.ipa` 文件**。

### ⚠️ 已知服务端限制与歌词源说明

以下功能受限于 Spotify 服务端鉴权，插件**永远无法解锁**，请勿就此提交 Issue：
- **极高 / 无损音质（Very High / Lossless）**
- **Spotify Jam**：发起或远程加入需付费订阅（仅面对面本地加入可用）
- **AI DJ / AI Playlist**
- **Spotify Connect**：投屏远控其他设备时由服务端接管播放，行为等同于 Free 账号

自定义歌词支持 4 个歌词源（可在 App 内 `EeveeSpotify → 歌词` 中切换）：**SpicyLyrics**（逐字卡拉 OK）、**LRCLIB**（开源时间轴歌词）、**PetitLyrics**（日文/多语时间轴歌词）、**Genius**（曲库最全，非时间轴同步）。常见问题排查可先查看 [common_issues.md](common_issues.md)。

---

## Real-Device Previews / 真机实拍效果

> Captured on **iPhone 18 Pro Max · iOS 27.3 · Spotify 9.2.6 (LiveContainer)**

| 浅色液态玻璃主页<br /><sub>Light Mode · Liquid Glass Home</sub> | 上滑折叠融合底栏<br /><sub>Scroll-to-Collapse Dock</sub> | 统一浅色液态玻璃弹层<br /><sub>Unified Light Liquid Glass Sheet</sub> | 非液态玻璃浅色底栏<br /><sub>Non-Glass Stock Light Mode</sub> |
| :---: | :---: | :---: | :---: |
| <img src="https://raw.githubusercontent.com/jiqimaooo/EeveeSpotifyReincarnated/pr-assets/01b_home_light.png" width="195" /> | <img src="https://raw.githubusercontent.com/jiqimaooo/EeveeSpotifyReincarnated/pr-assets/03a_dock_collapsed.png" width="195" /> | <img src="https://raw.githubusercontent.com/jiqimaooo/EeveeSpotifyReincarnated/pr-assets/02b_sheet_connect_light.png" width="195" /> | <img src="https://raw.githubusercontent.com/jiqimaooo/EeveeSpotifyReincarnated/pr-assets/07a_nonglass_home_light.png" width="195" /> |

<details>
  <summary>查看更多对比效果图 / More Previews (Clear Glass · Dark Player · Offline Banner · Settings)</summary>
  <br />
  <table>
    <tr>
      <th align="center">通透玻璃底栏<br /><sub>Clear Glass Dock</sub></th>
      <th align="center">全屏播放器深色保护<br /><sub>Protected Dark Player</sub></th>
      <th align="center">离线横幅底栏高度保护<br /><sub>Banner Height Protection</sub></th>
      <th align="center">外观模式实时热切换<br /><sub>Live Appearance Settings</sub></th>
    </tr>
    <tr>
      <td align="center"><img src="https://raw.githubusercontent.com/jiqimaooo/EeveeSpotifyReincarnated/pr-assets/04c_clear_glass_home_on.png" width="195" /></td>
      <td align="center"><img src="https://raw.githubusercontent.com/jiqimaooo/EeveeSpotifyReincarnated/pr-assets/01f_npv_dark_protected.png" width="195" /></td>
      <td align="center"><img src="https://raw.githubusercontent.com/jiqimaooo/EeveeSpotifyReincarnated/pr-assets/06a_offline_banner_on.png" width="195" /></td>
      <td align="center"><img src="https://raw.githubusercontent.com/jiqimaooo/EeveeSpotifyReincarnated/pr-assets/01a_theme_settings_light.png" width="195" /></td>
    </tr>
  </table>
</details>

---

## English Overview

### ✨ Key Fork Enhancements

1. **Adaptive Light / Dark Theme (`System` / `Light` / `Dark`)**
   - Live hot-switching under `Appearance → Appearance Mode` without restarting Spotify across all 4 combinations (**Liquid Glass ON/OFF × Light/Dark**), with lossless stock Dark mode restoration.
   - Protects immersive dark surfaces (full-screen Now Playing, Lyrics, Karaoke, Canvas, `CoverArtTiltKit` cover viewer, and editorial dark cards) and provides full non-Liquid Glass Light mode compatibility (`SPTEncoreIconView` flicker-free tinting, Light keyboard, profile/search header polish, and zero-flash cold launch).
2. **Unified Light Liquid Glass Sheets**
   - Adapts modal sheets (Add to Playlist, Connect Device Picker, Library `+`, Context Menus, and Speed/Pitch controls) to consistent iOS 26 Light Liquid Glass styling.
3. **iOS 26+ Liquid Glass Dock & Mini Player Refinements**
   - **Scroll-to-Collapse Dock** with 2–3 tab overlap & sidebar alignment protection, **mini player width alignment**, live **Clear Glass Dock** (`.clear` vs. `.regular`), **hide mini player progress bar**, **status banner height protection**, and **zero-flash cold launch prewarming**.
4. **Scroll & Tab-Switch Performance Optimization**
   - Dark-mode zero-traversal fast path, class flag bitmasking & per-frame topology caching in the theme engine, plus thread-safe in-memory caching for `UserDefault` settings.
5. **Standard SemVer & Automated `.deb` Releases**
   - Transitions to standard 3-part SemVer starting at **`v8.0.0`**, publishing open-source `.deb` releases with incremental changelogs and SHA-256 verification (no closed-source `.ipa` files are ever hosted here).

### 📦 Downloads & Dev Hot-Reload Channel

- **Stable Releases**: Download the latest public `.deb` from [**Latest Release**](https://github.com/jiqimaooo/EeveeSpotifyReincarnated/releases/latest) for LiveContainer, SideStore, or jailbreak setups.
- **⚡ Dev Hot-Reload Channel (Fastest Updates)**: Try upcoming **`v8.0.0`** features early (including the 1:1 Apple Music-style custom lyrics view, zero-flicker native lyrics entry takeover, and mini player tap-through fixes) at [**jiqimaooo/eevee-spotify-hotreload**](https://github.com/jiqimaooo/eevee-spotify-hotreload) with **zero-reinstall LiveContainer + iOS Shortcuts** hot-reloading.

### ⚠️ Server-Side Restrictions & Lyrics Providers

Server-sided features that can **never** be unlocked by a client tweak: **Very High / Lossless audio**, **remote Spotify Jam hosting/joining** (in-person join works), **AI DJ / AI Playlist**, and **Spotify Connect** remote playback behavior (server treats it as Free).

Custom lyrics providers supported: **SpicyLyrics** (word-by-word karaoke), **LRCLIB** (synced), **PetitLyrics** (Japanese/international synced), and **Genius** (unsynced). See [common_issues.md](common_issues.md) before opening an issue.

<details>
<summary>🛠️ Building an IPA via GitHub Actions / 使用 GitHub Actions 自建 IPA 说明</summary>

1. Fork this repository and enable **Read and Write** permissions under **Settings → Actions → General**.
2. Go to the **Actions** tab → **Create IPA Packages** → **Run workflow**.
3. Provide a direct download URL to your own clean decrypted Spotify `.ipa` *(not distributed here for legal reasons)* and the corresponding `.deb` release URL.
4. Download the generated IPA from your own repository once the workflow completes.

</details>

---

## 上游溯源、致谢与开源协议 / Attribution, License & Disclaimer

### 🙏 上游脉络与致谢 / Upstream Lineage & Acknowledgements

本项目建立在多位开源作者长期贡献的坚实地基之上，谨向全部上游项目与开发者致以诚挚感谢：

- **开源继承脉络 / Project Lineage**：
  `whoeevee/EeveeSpotify` → `Meeep1/EeveeSpotifyRevivedPublic` → [**`SideloadLabs/EeveeSpotifyReincarnated`**](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) → **`jiqimaooo/EeveeSpotifyReincarnated`**（本独立增强 Fork）
- **致谢全部上游维护者与贡献者 / Credits**：
  [jaydenjcpy](https://github.com/jaydenjcpy)、[Ryuk (@faroukbmiled)](https://github.com/faroukbmiled)、[Mod4](https://github.com/M0d-4)、[estrogencat](https://github.com/estrogencat)、[Skye (@Meeep1)](https://github.com/Meeep1)、[whoeevee](https://github.com/whoeevee)、[Spikerko](https://github.com/Spikerko)、[Glonq](https://github.com/Glongq) 以及所有参与代码与翻译贡献的社区成员（详见 [contributors.json](contributors.json)）。
- **与上游的关系 / Relationship with Upstream**：
  早期的浅色模式与部分液态玻璃改动已提交至上游（[#332](https://github.com/SideloadLabs/EeveeSpotifyReincarnated/pull/332)）；自 `v8.0.0` 起的新特性与细节打磨主要在本仓库独立维护，同时按需跟进上游兼容性更新。
  *(Earlier Light Mode and Liquid Glass changes were submitted upstream in [#332](https://github.com/SideloadLabs/EeveeSpotifyReincarnated/pull/332); starting from `v8.0.0`, new features are primarily maintained in this fork while syncing upstream compatibility updates as needed.)*

<details>
<summary>📜 查看上游原始项目背景历史 / Original Upstream Project History</summary>

- **Jan 2024**: Following Spotilife's discontinuation, [whoeevee](https://github.com/whoeevee) reverse-engineered Spotify and created the original **EeveeSpotify** tweak.
- **Aug 2025**: The original EeveeSpotify repository was disabled following a [DMCA takedown](https://github.com/github/dmca/blob/master/2025/08/2025-08-14-spotify.md).
- **Dec 2025**: After whoeevee discontinued maintenance, [Skye (@Meeep1)](https://github.com/Meeep1) forked the project as **EeveeSpotifyRevivedPublic**.
- **Mar 2026**: [jaydenjcpy](https://github.com/jaydenjcpy), [faroukbmiled](https://github.com/faroukbmiled), and [Mod4](https://github.com/M0d-4) forked it to fix logout issues and established **EeveeSpotifyReincarnated** under [SideloadLabs](https://github.com/SideloadLabs/EeveeSpotifyReincarnated).

</details>

### ⚖️ 开源协议 / License

本项目与上游保持一致，采用 [**GNU General Public License v3.0 (GPLv3)**](LICENSE) 开源协议。你可以依照 GPLv3 条款自由使用、修改与再分发源代码，但须保留原始版权声明、修改说明并以相同 GPLv3 协议开源分发派生作品。

This project is licensed under the [**GNU General Public License v3.0 (GPLv3)**](LICENSE), preserving all original copyright notices, attribution, and copyleft freedoms of the upstream project.

### ⚠️ 免责声明 / Disclaimer

- 本项目是面向 Spotify 客户端的**独立第三方开源修改插件（Tweak）**，与 Spotify AB 及其任何关联公司**无任何隶属、授权、背书或官方关联**。
- 本仓库与配套热更新仓库仅用于**个人学习与技术研究**，不分发任何闭源 Spotify `.ipa` 文件。请自行承担使用风险，开发者不对使用或滥用本项目产生的任何后果负责。
- This project is an independent open-source modification created solely for **personal and educational purposes**. It is **not affiliated with, authorized, or endorsed by Spotify AB**. Use at your own risk; no closed-source `.ipa` binaries are hosted or distributed here.
