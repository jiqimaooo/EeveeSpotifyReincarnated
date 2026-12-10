![Banner](Images/banner.png?)

# EeveeSpotifyReincarnated (jiqimaooo's Fork)

<p align="center">
  <a href="https://github.com/jiqimaooo/EeveeSpotifyReincarnated/releases/latest"><img src="https://img.shields.io/github/v/release/jiqimaooo/EeveeSpotifyReincarnated?label=Latest%20Release&color=1ED760&style=flat-square" alt="Latest Release" /></a>
  <a href="https://github.com/jiqimaooo/eevee-spotify-hotreload"><img src="https://img.shields.io/badge/Hot--Reload-Dev%20Test%20Channel-orange?style=flat-square" alt="Hot-Reload Dev Builds" /></a>
  <a href="https://github.com/SideloadLabs/EeveeSpotifyReincarnated/pull/332"><img src="https://img.shields.io/badge/Upstream%20PR-%23332%20(7.6.0)-blue?style=flat-square" alt="Upstream PR #332" /></a>
  <a href="https://github.com/SideloadLabs/EeveeSpotifyReincarnated"><img src="https://img.shields.io/badge/Fork%20of-SideloadLabs%2FEeveeSpotifyReincarnated-black?style=flat-square" alt="Upstream Repo" /></a>
</p>

<p align="center">
  <a href="#中文说明">简体中文</a> · <a href="#real-device-previews--真机实拍效果">实拍效果 / Previews</a> · <a href="#english-overview">English</a> · <a href="#upstream-readme">Upstream README</a>
</p>

> [!IMPORTANT]
> **Fork 说明 / Fork Notice**
> 本仓库是 [SideloadLabs/EeveeSpotifyReincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) 的个人定制增强 Fork（由 [@jiqimaooo](https://github.com/jiqimaooo) 维护），重点围绕 **iOS 26+ 液态玻璃（Liquid Glass）视觉打磨**、**自适应系统深浅色主题** 与 **自动化构建发布** 进行了深度增强。
> 本 Fork 的全部核心功能与修复已同步提交回馈至上游仓库的 `7.6.0` 分支（详见 [PR #332](https://github.com/SideloadLabs/EeveeSpotifyReincarnated/pull/332)）。
>
> This repository is a personal enhanced fork of [SideloadLabs/EeveeSpotifyReincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) maintained by [@jiqimaooo](https://github.com/jiqimaooo), focusing on **adaptive System Light/Dark theming**, **iOS 26+ Liquid Glass UI refinements**, and **automated `.deb` release packaging**. All core features and fixes have also been contributed upstream targeting `7.6.0` ([PR #332](https://github.com/SideloadLabs/EeveeSpotifyReincarnated/pull/332)).

---

## 中文说明

### ✨ 本 Fork 专属增强特性

1. **自适应深浅色主题（跟随系统 / 浅色 / 深色）**
   - 在 `外观 → 外观模式` 中支持 **跟随系统 / 浅色 / 深色** 实时无重启热切换，同时完整兼容 **开启/关闭液态玻璃** 四种组合，切回深色时无损还原 Spotify 原生深色样式。
   - **沉浸页面深色保护**：全屏播放页、歌词、卡拉 OK、Canvas、封面大图查看器（`CoverArtTiltKit`）与全幅深色推荐卡保持深色视觉与白色状态栏文字。
   - **非液态玻璃浅色深度适配**：原生底栏选中/未选中图标与文字高对比度零闪渲染（拦截底层 `SPTEncoreIconView` `CALayer.setContents:`，解决冷启动闪白与连点闪烁）、搜索页浅色键盘适配、深色专辑迷你播放条智能保白字、浏览分类旋转卡片适配。
2. **统一浅色液态玻璃弹层**
   - 适配「添加到歌单 / 保存到」、「连接设备（DevicePicker）」、「音乐库 `+` 创建菜单」、「上下文菜单（含倍速变调菜单）」等系统底弹层，统一呈现 iOS 26 原生浅色液态玻璃质感与柔和背景遮罩。
3. **iOS 26+ 液态玻璃底栏与迷你播放条增强**
   - **上滑折叠融合底栏**：在手机端列表下滑时，底栏自动折叠为左右「主页 / 搜索」圆形液态玻璃按钮，并将迷你播放条无缝嵌入中间融为一行；支持 2–3 个 Tab 防重叠保护。
   - **迷你播放条宽度自动对齐**：展开状态下与原生液态玻璃底栏胶囊精确等宽对齐。
   - **通透玻璃底栏（Clear Glass Dock）**：实时切换标准磨砂玻璃（`.regular`）与高通透玻璃（`.clear`），并同步隐藏底部滚动虚化边缘。
   - **隐藏迷你播放条进度条**：可随时热开关隐藏胶囊底部的细进度条。
   - **状态横幅底栏高度保护**：开启离线模式/私密会话出现底部横幅时，保持液态玻璃底栏完整胶囊高度不变形，并同步抬升迷你播放条避免重叠。
   - **冷启动零闪预热**：启动第 0 帧即隐藏原生非液态玻璃底栏并基于本地图标缓存即时预热液态玻璃，消除启动瞬间先闪现原生底栏的问题。
4. **自动化构建与版本发布**
   - 云端构建自动递增四段版本号（如 `v7.5.1.1` → `v7.5.1.2`），并同步写入 Release Tag、`.deb` 文件名/包内版本与 App 设置页。
   - 每次构建自动发布公开正式版 GitHub Release（附带相对上一版本的增量中文更新日志、SHA-256 校验值及免鉴权 `.deb` 直链）。

### 📦 下载与使用

- **稳定正式版**：前往本仓库的 [**Latest Release**](https://github.com/jiqimaooo/EeveeSpotifyReincarnated/releases/latest) 页面免鉴权下载最新 rootless `.deb` 插件包，配合 LiveContainer / SideStore / 越狱环境注入使用。
- **⚡ 抢先测试与热更新通道（更新最快）**：如果你想第一时间体验最新 UI 适配与 Bug 修复，或愿意一起帮忙真机测试，欢迎前往配套测试仓库 [**jiqimaooo/eevee-spotify-hotreload**](https://github.com/jiqimaooo/eevee-spotify-hotreload)！
  - 所有新修复会**第一时间推送至测试通道**（比正式 Release 更新快得多），经真机充分验证稳定后才会合入本仓库发正式版；
  - 搭配 **LiveContainer 模块文件夹 + iOS 快捷指令**，无需反复重打包/重签名 IPA，手机点一下即可 2 秒热更新 `EeveeSpotify.dylib`（详细配置教程与快捷指令步骤见测试仓库 README）。
- **合规声明**：本仓库及测试仓库 **仅公开开源插件产物**（`.deb` / `.dylib`），绝不分发包含闭源 Spotify 二进制的 `.ipa` 文件。

### 🙏 致谢

衷心感谢上游项目 [**SideloadLabs/EeveeSpotifyReincarnated**](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) 及其全体维护者与贡献者（[jaydenjcpy](https://github.com/jaydenjcpy)、[faroukbmiled](https://github.com/faroukbmiled)、[Mod4](https://github.com/M0d-4)、[Skye](https://github.com/Meeep1)、[whoeevee](https://github.com/whoeevee) 等）的持续开源维护，没有他们的基础工作就没有本 Fork 的二次增强。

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

### ✨ Fork Enhancements

1. **Adaptive Light / Dark Theme (`System` / `Light` / `Dark`)**
   - Live hot-switching under `Appearance → Appearance Mode` without restarting Spotify, supporting all 4 combinations (**Liquid Glass ON/OFF × Light/Dark**) with lossless Dark mode restoration.
   - Keeps immersive dark surfaces protected (full-screen Now Playing, Lyrics, Karaoke, Canvas, `CoverArtTiltKit` cover viewer, and full-bleed editorial cards).
   - Full non-Liquid Glass Light mode compatibility: flicker-free stock tab bar tinting (via `SPTEncoreIconView` `CALayer.setContents:` interception), adaptive Light keyboard appearance, luminance-aware stock mini player text contrast, and rotated Browse category card protection.
2. **Unified Light Liquid Glass Sheets**
   - Adapts modal sheets (Add to Playlist, Connect Device Picker, Library `+`, Context Menus, and embedded Speed/Pitch controls) to consistent iOS 26 Light Liquid Glass styling.
3. **iOS 26+ Liquid Glass Dock & Mini Player Refinements**
   - **Scroll-to-Collapse Dock**: Folds the floating tab bar into left/right Home & Search glass circles with the mini player fused inline on compact screens, including overlap protection for 2–3 tab layouts.
   - **Width Alignment & Clear Glass Dock**: Matches the expanded mini player width to the floating tab bar platter and supports live toggling between `.regular` and `.clear` `UIGlassEffect` styles.
   - **Hide Mini Player Progress Bar & Banner Height Protection**: Live toggle for the thin bottom progress bar, and full capsule height preservation whenever offline/status banners appear.
   - **Zero-Flash Cold Launch**: Suppresses non-glass stock tab bar chrome from frame 0 and prewarms the glass tab bar from cached icons so launch never flashes the stock bar first.
4. **Automated Versioning & `.deb` Releases**
   - Automatically increments 4-part versions (`v7.5.1.1`, `v7.5.1.2`, …) across the Git tag, `.deb` package, and in-app settings, publishing public `.deb` releases automatically after CI passes (no closed-source `.ipa` files are ever hosted here).

### 📦 Downloads

- **Stable Releases**: Grab the latest public rootless `.deb` directly from [**Latest Release**](https://github.com/jiqimaooo/EeveeSpotifyReincarnated/releases/latest) (compatible with LiveContainer, SideStore, and jailbreak setups).
- **⚡ Dev Hot-Reload Channel (Fastest Updates)**: Want to try the latest fixes early or help test on-device before a formal release? Head over to [**jiqimaooo/eevee-spotify-hotreload**](https://github.com/jiqimaooo/eevee-spotify-hotreload) — new builds land there immediately and support **zero-reinstall 2-second `.dylib` hot-reloading** via LiveContainer + iOS Shortcuts (full setup guide included in its README).

### 🙏 Acknowledgements

Huge thanks to the upstream [**SideloadLabs/EeveeSpotifyReincarnated**](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) team and everyone who built and kept EeveeSpotify alive — [jaydenjcpy](https://github.com/jaydenjcpy), [faroukbmiled](https://github.com/faroukbmiled), [Mod4](https://github.com/M0d-4), [Skye (@Meeep1)](https://github.com/Meeep1), [whoeevee](https://github.com/whoeevee), and all community contributors.

---

<a id="upstream-readme"></a>

## Upstream README — EeveeSpotifyReincarnated

**Maintainers:** [jaydenjcpy](https://github.com/jaydenjcpy) & [faroukbmiled](https://github.com/faroukbmiled) & [Mod4](https://github.com/M0d-4) <br />
**Last Update:** `12/1/26` **Spotify Version:** `9.2.2`

This tweak makes Spotify think you have a Premium subscription, granting free listening, just like Spotilife, and provides some additional features like custom lyrics.

> [!NOTE]
> The original EeveeSpotify repository was disabled due to a [DMCA takedown](https://github.com/github/dmca/blob/master/2025/08/2025-08-14-spotify.md). This repository will not contain IPA packages in the repo itself.

## Custom Lyrics Support

**Spotify 9.1.56 and above** - Full custom lyrics functionality is available with the following providers:
- **SpicyLyrics**
- **LRCLIB**
- **Genius**
- **PetitLyrics**

## How to build an EeveeSpotify IPA using Github actions
> [!NOTE]
> If this your first time, complete following steps before starting:
>
> 1. Fork this repository using the fork button on the top right
> 2. On your forked repository, go to **Repository Settings** > **Actions**, enable **Read and Write** permissions.

<details>
  <summary>How to build the EeveeSpotify IPA</summary>
  <ol>
    <li>Click on <strong>Sync fork</strong>, and if your branch is out-of-date, click on <strong>Update branch</strong>.</li>
    <li>Navigate to the <strong>Actions tab</strong> in your forked repository and select <strong>Create IPA Packages</strong> if you're on desktop/widescreen. Tap on <strong>All Workflows</strong> and select <strong>Create IPA Packages</strong> if you're on mobile/portrait.</li>
    <li>Click the <strong>Run workflow</strong> button located on the right side.</li>
    <li>Prepare a decrypted .ipa file <em>(we cannot provide this due to legal reasons)</em>, then upload it to a file provider (e.g., filebin.net, filemail.com, or Dropbox is recommended). Paste the URL of the decrypted IPA file in the provided field.</li>
    <li><strong>NOTE:</strong> Make sure to provide a direct download link to the file, not a link to a webpage. Otherwise, the process will fail.</li>
    <li>Go to the releases page of the EeveeSpotify repository (<strong>NOT</strong> the fork). Hold and copy the link of the .deb file, which corresponds to your phone's architecture.</li>
    <li>Make sure all inputs are correct, then click <strong>Run workflow</strong> to start the process.</li>
    <li>Wait for the build to finish. You can download the EeveeSpotify IPA from the releases section of your forked repo. (If you can't find the releases section, go to your forked repo and add /releases to the URL, i.e., github.com/user/EeveeSpotifyReborn/releases.)</li>
  </ol>
</details>

## The History

In January 2024, Spotilife, the only tweak to get Spotify Premium, stopped working on new Spotify versions. [whoeevee](https://github.com/whoeevee) decompiled Spotilife, reverse-engineered Spotify, intercepted requests, etc., and created EeveeSpotify.

In August 2025, the original EeveeSpotify repository was disabled following a [DMCA takedown](https://github.com/github/dmca/blob/master/2025/08/2025-08-14-spotify.md) by Spotify.

In December 2025, whoeevee, the maintainer of the EeveeSpotify tweak at the time, announced he would be discontinuing the tweak because of the burden of keeping up with Spotify's constantly changing architectures. Soon after, [Skye (@Meeep1)](https://github.com/Meeep1) forked the original Eevee repo and continued developing the tweak to support newer Spotify versions, under the project name EeveeSpotifyRevivedPublic.

In March 2026, users of the latest EeveeSpotifyRevivedPublic release (v9.1.28) experienced constant logout issues and reported them to Skye, but EeveeSpotifyRevivedPublic hadn't released any newer updates. During March, I was constantly annoyed by the logout issue and decided to take matters into my own hands: I forked EeveeSpotifyRevivedPublic, fixed the logout issue, and that fork eventually became this repository — **EeveeSpotifyReincarnated** — continuing the legacy of EeveeSpotify for newer versions of Spotify.

Today, EeveeSpotifyReincarnated is maintained by [jaydenjcpy](https://github.com/jaydenjcpy), [faroukbmiled](https://github.com/faroukbmiled), and [Mod4](https://github.com/M0d-4), keeping the tweak alive as Spotify keeps changing.

## Restrictions

Please refrain from opening issues about the following features, as they are server-sided and will **NEVER** work:

- Very High/Lossless audio quality
- Jam (hosting a Spotify Jam and joining it remotely requires Premium; only joining in-person works)
- AI DJ/Playlist
- Spotify Connect (When using Spotify Connect, the device will act as a remote control and stream directly to the connected device. This is a server-sided limitation and is beyond the control of EeveeSpotify, so it will behave as if you have a Free subscription while using this feature.)

## [Common Issues](https://github.com/jaydenjcpy/EeveeSpotifyReincarnated/blob/Master/common_issues.md)
Please check out the hyperlink above before opening an issue

## Lyrics Support

EeveeSpotify replaces Spotify monthly limited lyrics with one of the following four lyrics providers:

- Genius: Offers the best quality lyrics, provides the most songs, and updates lyrics the fastest. Does not and will never be time-synced.

- LRCLIB: The most open service, offering time-synced lyrics. However, it lacks lyrics for many songs.

- PetitLyrics: Offers plenty of time-synced Japanese and some international lyrics.

- SpicyLyrics : Provides word-by-word karaoke lyrics. A built-in key is used by default. You can use your own key if you want to.

If the tweak is unable to find a song or process the lyrics, you'll see a "Couldn't load the lyrics for this song" message. The lyrics might be wrong for some songs when using Genius due to how the tweak searches songs. While I've made it work in most cases, kindly refrain from opening issues about it.

## How It Works

EeveeSpotify intercepts Spotify requests to load user data, deserializes it, and modifies the parameters in real-time. This method works incredibly stable across supported Spotify versions.

The tweak also sets `trackRowsEnabled` to `true`, allowing you to see track rows and liked tracks on artist pages just like with Premium.

## Installation

For sideloaded IPAs, we recommend using [**SideStore**](https://sidestore.io), or certificate-based signing tools like [**FlareStore**](https://flarestore.app), [**RyukSign**](https://github.com/faroukbmiled/RyukSign) for best compatibility.

To open Spotify links in sideloaded app, use [OpenSpotifySafariExtension](https://github.com/BillyCurtis/OpenSpotifySafariExtension). Remember to activate it and allow access in Settings > Safari > Extensions.

## Contributing

Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening issues or pull requests.

Contributions are welcome — bug fixes, new features, and translations alike. If you'd like to translate the tweak into your language or improve an existing localization, see [TRANSLATING.md](TRANSLATING.md) for the workflow, the rules, and the `Tools/l10n_lint.py` checker that validates your translation before you open a PR.

## Credits
Thanks for all of the community's support, also, thanks to all the devs who worked to revive this project. Go check the devs out:

[jaydenjcpy](https://github.com/jaydenjcpy)

[Ryuk](https://github.com/faroukbmiled) 

[Mod4](https://github.com/M0d-4)

[estrogencat](https://github.com/estrogencat)

[Skye](https://github.com/Meeep1) 

[whoeevee](https://github.com/whoeevee) 

[Spikerko](https://github.com/Spikerko)

[Glonq](https://github.com/Glongq)

- This project is a fork of [Meeep1/EeveeSpotifyRevivedPublic](https://github.com/Meeep1/EeveeSpotifyRevivedPublic).

## Vibecoded Pull Requests & AI generated Commit Comments

Please note that there are some vibecoded pull requests and ai generated commit comments in this repository.

## Disclaimer

This project is an **independent modification (tweak)** for the Spotify app. We are **not affiliated, associated, authorized, endorsed by, or in any way officially connected with Spotify**, or any of its subsidiaries or affiliates. 

This tweak is created solely for **personal and educational purposes**. Use it at your own risk.

**We do not take any responsibility for any issues, damages, or consequences** resulting from the use or misuse of this tweak. If something breaks, it's not our problem.

## Star History

<a href="https://www.star-history.com/?repos=SideloadLabs%2FEeveeSpotifyReincarnated&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=SideloadLabs/EeveeSpotifyReincarnated&type=date&theme=dark&legend=top-left&sealed_token=C1hKWTv3UNdLAgsZjjCL7Rthp6YSGB4Mm9kIalnH1lgZXZnYVL09WbBt57E-FFzQXg8gZyFOW356S5XMTWmvQdIuEihF66WxqGuJTejmAdJx5XJHxC2l3A" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=SideloadLabs/EeveeSpotifyReincarnated&type=date&legend=top-left&sealed_token=C1hKWTv3UNdLAgsZjjCL7Rthp6YSGB4Mm9kIalnH1lgZXZnYVL09WbBt57E-FFzQXg8gZyFOW356S5XMTWmvQdIuEihF66WxqGuJTejmAdJx5XJHxC2l3A" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=SideloadLabs/EeveeSpotifyReincarnated&type=date&legend=top-left&sealed_token=C1hKWTv3UNdLAgsZjjCL7Rthp6YSGB4Mm9kIalnH1lgZXZnYVL09WbBt57E-FFzQXg8gZyFOW356S5XMTWmvQdIuEihF66WxqGuJTejmAdJx5XJHxC2l3A" />
 </picture>
</a>
