# Arc Pocket

使用 [AwAUI](https://github.com/AwAUI/AwAUI) 和 [AwA.Arc](https://github.com/AwAUI/AwA.Arc) 制作的 iOS 组件演示。

- 精选：数字、环形进度、柱状图和分段选择。
- 控件：按钮、输入、开关、滑杆、步进器、评分、折叠面板和底部抽屉。
- 动效：滚动数字、全息翻转卡片和声音可视化。
- 主题：明暗、强调色、减少动态效果和减少透明度。

底部使用紧凑 Floating Bottom Bar（Arc `GlassTabBar`）：图标导航、弹簧透镜和拖动切换。页面采用较小标题和紧凑卡片。

无需登录，离线可用。声音可视化使用模拟数据，不录音。演示设置仅在本次运行中有效。

玻璃表面由 AwAUI 自绘，不是 UIKit 系统材质。

## 构建

GitHub Actions workflow is at `../../.github/workflows/ios.yml`. Dependencies are checked out at pinned revisions:

- AwAUI：`80aad9806a4aec945eaeee89f03ab298f16c7bd2`
- AwA.Arc：`897543be6296a74373c6e4c71089bf878d220c90`

工作流执行交互与布局检查、模拟器启动检查，再构建 `ios-arm64` 未签名 IPA。

## 安装

下载 `ArcPocket-1.0.0-unsigned.ipa`，使用自己的 Apple 开发者证书（P12）和匹配设备的描述文件（mobileprovision），在签名工具中签名后安装。未签名 IPA 不能直接安装，不包含证书或个人签名资料。

## 源码

- `src/ArcPocket`：共享界面与样式。
- `src/ArcPocket.iOS`：iOS 宿主。
- `tests/ArcPocket.Checks`：交互、布局与渲染检查。

第三方许可证见 `THIRD-PARTY-NOTICES.md` 和 `licenses/`。
