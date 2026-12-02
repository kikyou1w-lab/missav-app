# MissAV iOS 原生播放器

missav.ai 的 iOS 原生播放器（SwiftUI，无第三方依赖）。
内容只走 missav.ai，App 内直连抓站解析：URLSession + iPhone Safari UA
直连，返回 403 / 挑战页时 WKWebView 兜底取 HTML 再解析；不走 Worker
（Worker 出口 IP 被 Cloudflare 16/16 拦，全 403）。

界面借黑料结构：底部标签页（首页/分类/搜索/我的）、首页 Hero 轮播 +
海报网格（封面、标题、时长角标、无码角标）、详情页顶部自绘播放器
（倍速、画中画、横屏全屏、双击 ±10 秒、亮度/音量手势、续播）、本地
收藏/历史。去广告：解析层剔除广告块和推广内容，界面里没有任何广告位、
不接广告 SDK。黑料原站内容不要，不存视频内容，每次打开从站上实时拉。

注意：
- 播放地址（m3u8）按第三方文档的方法三级回退提取，未用真实 HTML
  验证过；服务器上验不了播放，包做好后必须在手机上实测。
- 搜索的 Recombee token 目前留空（拿不到原文，不编造），搜索先走
  编号直查；填入真实 token 后 Recombee 搜索即生效。

## 本地构建（需要 Mac + Xcode 26）

```bash
brew install xcodegen
xcodegen generate
open Missav.xcodeproj
```

## CI 出未签名 .ipa

每次推到 `main`（或手动触发）都会在 GitHub Actions 里编译并上传
未签名 `.ipa`：Actions → Artifacts → `MissAV-unsigned-ipa` 下载，
再用自己的签名工具签名安装。不提交 App Store，不收费。
