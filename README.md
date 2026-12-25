# VideoGrab（幻影浏览器）

自用 iOS 网页视频嗅探下载器。SwiftUI + WKWebView，云 CI 出未签名 IPA，TrollStore 侧载。

## 构成

| 模块 | 关键文件 | 说明 |
|---|---|---|
| 浏览器内核 | `BrowserModel` `BrowserView` `BrowserTab` `TabStore` | WKWebView 封装、多标签、地址栏双模式 |
| 视频嗅探 | `resources/sniffer.js` `PageVideo` `SourceProbe` | 网页内注入，拦 m3u8 / mp4 直链 |
| 平台解析 | `BiliParse` `ShortVideoParse` `LinkGrabber` | B 站、抖音、小红书、快手无水印直链 |
| 磁力 / BT | `MagnetEngine` `vendor/ltbridge` | libtorrent C++ 桥接，解析 + 下载 |
| 下载器 | `Downloader` `DownloadJob` `M3U8` `TSRemuxer` | 分片并发、断点、重试、TS → MP4 |
| 转封装 | `AVRemux` `Merger` `FFmpegConverter` | 免重编码优先，画质不二次损失 |
| 播放 | `PlayerSheet` `PiPProgress` `MediaProxy` | 内置播放器 + 画中画 + 本地 HTTP 代理 |
| 压缩 | `Compressor` `CompressPlan` | 视频压缩管线 |
| 数据 | `Bookmarks` `WatchHistory` `JobStore` `FileBin` | 书签、历史、任务、回收站 |
| 网页增强 | `AdClean` `UserScript` `SiteRules` `BlockList` | 广告清理、用户脚本、站点规则、黑名单 |

## 技术要点

- Swift 5 / SwiftUI + UIKit 混编，最低 iOS 15.0（真机 iOS 16.6）
- 工程由 **XcodeGen** 从 `project.yml` 生成，**不提交 `.xcodeproj`**
- 无签名构建：`CODE_SIGNING_ALLOWED=NO`，产物为未签名 IPA
- 版本号由 CI 按 `github.run_number` 生成：`1.0.<run号>`

## 目录

```
app/            Swift 源码 + Assets.xcassets（图标）
resources/      注入网页的 JS（sniffer / cleaner / autoplay）
vendor/ltbridge libtorrent C++ 桥接层
VideoGrabTests/ 单元测试（解析、规则、布局）
.github/workflows/ 云构建（build.yml / build-libtorrent.yml / vg-sync.yml）
project.yml     XcodeGen 工程描述
```

## 构建

推 `main` 自动触发 `build.yml`（macos-15，实测约 3–10 分钟），或在 Actions 页面手动 `workflow_dispatch`。
产物：未签名 IPA + `_ci/` 下的构建日志。`.github/**` 单独改动不会触发构建（paths-ignore）。

## 说明

个人自用项目，不对 App Store 发布，不提供签名证书。构建额度按私有仓库 macOS runner 计（10 倍扣免费分钟）。

## 近期

- v1.0.276：补回「左右滑动调进度」（照 iOS 16 系统播放器：任意位置横滑实时 seek + 松手惯性 + 时间 HUD）。
