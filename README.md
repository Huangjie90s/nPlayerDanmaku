# NPlayerDanmaku — nPlayer 弹幕插件

为 nPlayer 3.13.0（com.newin.nplayer，arm64）编写的弹幕插件。纯 Objective-C + Runtime Swizzle，**不依赖 CydiaSubstrate / Logos**，dylib 只有系统框架依赖。

## 功能

- 自动加载弹幕（打开视频时）：
  1. **本地同名片**：`Documents/Danmaku/<视频名>.xml|json`，或与视频同目录的 `<视频名>.xml|json`、`<视频名>.danmaku.xml|json`
  2. **缓存**：上次匹配成功的结果缓存到 `Documents/Danmaku/cache/`，再次打开秒加载
  3. **B站公开弹幕源（默认开启，无需注册/审核）**：按文件名识别番剧名与季/集数（支持中文数字季/集），调用 B站公开搜索 / 番剧详情接口自动匹配，并拉取 `comment.bilibili.com/<cid>.xml` 弹幕
  4. **腾讯视频公开弹幕源（默认开启，无需注册，B站没有时自动回退）**：调用腾讯视频搜索接口匹配专辑/剧集，搜索预览缺少的剧集通过专辑接口补全完整剧集列表，并拉取 `dm.video.qq.com` 弹幕分段
  5. **B站 / 腾讯视频独立开关**：设置页可分别关闭任一公开源；关闭后自动隐藏当前来自该源的弹幕，播放中重新打开开关会自动加载/恢复当前视频弹幕；关闭 B站后自动直接走腾讯视频，两个都关闭时不会发起公开源请求，也不会加载旧的公开源缓存
  6. **弹幕防遮挡**：开启后底部约 22% 留空避开字幕/控制条，弹幕经过画面中央人脸区域时自动隐藏（可在设置页开关）
  5. **弹弹play 自动匹配（可选，配置凭证后优先）**：本地文件取前 16MB 计算 MD5 + 文件名/大小调用 `/api/v2/match`，匹配成功后拉取 `/api/v2/comment/{episodeId}?withRelated=true&chConvert=1`
- 手动操作：在播放画面**双指长按屏幕**打开弹幕菜单
  - 开启 / 关闭弹幕
  - 搜索弹幕（输入番剧名 → 选择剧集 → 加载，并缓存到当前视频）
  - 重新匹配当前视频
  - 弹幕设置
- 渲染：滚动 / 顶部 / 底部弹幕；防重叠轨道分配；暂停、拖动进度、倍速自动同步；60fps CADisplayLink
- 设置项（实时生效）：启停、不透明度、字号、弹幕速度、显示区域（25%/50%/75%/100%）、时间偏移（±5s）、自动匹配开关、弹弹play AppId / AppSecret（可选）
- 支持解析格式：B站 XML（`<d p="...">`）、弹弹play JSON（`comments[].p/m`）、B站播放器 JSON（`data.elems`）

## 安装

任选其一：

1. **直接安装注入版 IPA**（TrollStore / 越狱）：`dist/nPlayer_3.13.0_Danmaku.ipa`
   - 已把 `NPlayerDanmaku.dylib` 放入 `Payload/nPlayer.app/`，给主程序添加 `LC_LOAD_DYLIB @executable_path/NPlayerDanmaku.dylib`，并用原 entitlements 重新 `ldid -S` 签名。
2. **TrollFools 注入**：把 `dist/TrollFools/NPlayerDanmaku.dylib` 和 `NPlayerDanmaku.plist` 一起注入 nPlayer。

## 在线弹幕源

- **默认：B站 + 腾讯视频公开弹幕源**，不需要注册、不需要 AppId / AppSecret、不需要审核。两者在设置页有独立开关，默认都开启；打开视频时会按文件名自动匹配（先 B站，B站匹配或加载失败会自动回退腾讯视频；腾讯没有剧集时再用 B站普通视频搜索兜底），双指长按菜单里的「搜索弹幕」也会遵循这两个开关。
- **流畅度**：字号 / 速度 / 显示区域滑块拖动时数字实时跟随（不重排、不回写滑块值），松手后再应用并重排；文字宽度只测量一次、字号变化按比例缩放；渲染层用「下标数组 + IndexSet」替代每帧 NSNumber 装箱与字典查找，暂停/时间不变时跳过整帧计算；每帧用 CATransaction 批量提交、仅在变化时改 frame/hidden；预创建 24 个隐藏 label 复用，避免弹幕密集出现时临时创建 UIView 掉帧；固定 60fps 不来回切帧率，并移除播放中周期性调整视图层级造成的卡顿。
- **缓存来源标记**：B站 / 腾讯视频 / 弹弹play 缓存旁会写入 `.source` 标记，关闭对应公开源开关后旧缓存不会继续显示；缓存查找兼容 `/private/var` 路径与文件名，避免同一个视频因路径写法不同而重复匹配失败。
- **可选：弹弹play**。弹弹play 开放平台要求每个应用携带 `X-AppId / X-Timestamp / X-Signature`（签名算法：`base64(sha256(AppId + Timestamp + Path + AppSecret))`，已实现）。到 <https://dev.dandanplay.com/> 申请后，在 nPlayer 播放页双指长按屏幕 →「弹幕设置…」填入 AppId / AppSecret，会优先使用弹弹play；未填写或请求失败时自动回退 B站源。

## 本地弹幕怎么放

nPlayer 已开启 `UIFileSharingEnabled`，可在「文件」App → 我的 iPhone → nPlayer → `Documents/Danmaku/` 放入与视频同名的 `.xml` 或 `.json` 弹幕文件（例如视频 `进击的巨人 01.mp4` → 弹幕 `进击的巨人 01.xml`），打开视频自动加载。

## 目录结构

```
nPlayerDanmaku/
├── src/
│   ├── NPDanmaku.h            公共接口 / 设置 / 模型
│   ├── NPDanmakuSettings.m    设置读写（NSUserDefaults）
│   ├── NPDanmakuOverlay.m     弹幕渲染层（轨道分配 + CADisplayLink）
│   ├── NPDanmakuLoader.m      本地/缓存/B站公开源/弹弹play API + XML/JSON 解析
│   ├── NPDanmakuUI.m          Toast / 双指长按菜单 / 设置页 / 搜索页
│   └── NPDanmakuHook.m        Runtime Swizzle 钩子
├── NPlayerDanmaku.plist       TrollFools / MobileSubstrate 过滤器
├── Makefile / build.sh        编译脚本（Theos）
├── inject_ipa.py              向 IPA 注入 dylib 并签名
└── dist/
    ├── TrollFools/NPlayerDanmaku.dylib + .plist
    └── nPlayer_3.13.0_Danmaku.ipa
```

## 钩子点（MediaPlayerView / MediaPlayerController）

- `-[MediaPlayerView setMediaPlayer:]`：挂载弹幕层并绑定播放引擎（nPlayerView）
- `-[MediaPlayerView layoutSubviews]`：兜底挂载、同步弹幕层 frame 并置顶
- `-[MediaPlayerController setPlayerItem:]`：切换视频时重新加载弹幕
- `-[MediaPlayerView initWithMediaPlayer:]`：兼容旧入口（保留）

## 重新编译

```bash
THEOS=$HOME/theos ./build.sh /path/to/nPlayer_3.13.0.ipa
```

## 说明与限制

- 弹幕只显示在设备本地画面上（AirPlay 投屏 / 画中画不包含弹幕层）。
- 弹幕层依赖播放器的 `currentPlaybackTime`，拖动进度条后会自动按新时间重算显示。
- B站 / 腾讯视频公开接口无需登录即可搜索并获取弹幕；B站番剧/影视没有时会回退腾讯视频，腾讯没有剧集时会用 B站普通视频搜索兜底；少数全网未收录或受版权限制的视频仍可能搜不到，此时可双指长按屏幕手动搜索，或把同名 XML/JSON 弹幕放进 `Documents/Danmaku/`。
- 弹弹play 接口为可选增强，需要自行申请 AppId / AppSecret（官方已关闭无鉴权调用）。