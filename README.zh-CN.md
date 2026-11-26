# HomeScene：扫描你家，生成可控制的微型小屋

> 私有开发仓库，资料整理于 **2026-11-03**。当前是正在开发的原型，整房视觉尚未验收，不是已完成的商用产品。

HomeScene 希望让用户用 iPhone 扫描住宅，自动留下多方位照片，得到一个保留本家布局、主要家具与配色的精致微型小屋，再通过独立标记控制 HomeKit 设备。风格为克制的轻漫画、微型化、柔和光影；不追求测绘级 1:1，也不把所有家庭统一成同一套颜色。

2026-11-03 晚本地接续：[展示照明纠偏](Verification/studio-lighting-2026-11-03/README.zh-CN.md)。四向中性补光、显式关闭补光阴影，背光墙面较亮，但乳白还原仍未解决。五项不同检查、双端构建/签名和 Mac 实际显示通过；手机未安装，原资料/模型几何材质不变，P1 未验收。这是首次 Git 上传后的本地开发，尚未推送。

## 先读这些资料

- [当前产品架构与验收基线 HS-PLAN-20261031](Specifications/产品架构与Demo验收基线-2026-10-31.zh-CN.md)：唯一有效的开发优先顺序。
- [开发交接与当前进度](Docs/开发交接-2026-11-03.zh-CN.md)：已实现、未完成和关键入口。
- [接下来按什么顺序做](DEVELOPMENT_PLAN.zh-CN.md)。
- [构建、检查与设备工作流](DEVELOPMENT_WORKFLOW.zh-CN.md)。
- [全部 Git 文件目录](Docs/文件目录.zh-CN.md) · [上传范围及本机保留资料](Docs/归档范围.zh-CN.md)。
- [最近验证摘要](Docs/验证摘要-2026-11-03.zh-CN.md)。

## 产品主线

扫描户型并自动留图 → 本地核对并锁定布局 → AI 批量生成室内样式 → 查看并确认外观 → 导出可旋转模型 → 采用、版本恢复与日常灯控。

扫描结构固定轮廓、隔墙、门窗和主要摆放。**AI 一键生成室内设施的款式、材质和配色**，确认外观后沿用同一套样式组装可旋转模型。本地草稿可直接查看，当前 AI 联调通过 Mac 开发服务运行。

小屋预览页提供 AI 主入口。现有主卧已完成照片范围、报价和锁定结构的预检，真实生成效果待验收。[本批验证](Verification/ai-interior-2026-11-03/README.zh-CN.md)

其中“采用/版本恢复”在新主线中尚未闭环；上面的流程是产品目标，不表示当前每一步均已完成。

## 目标效果与当前实际效果

以下是用户认可的 **HS-LOOK-001 风格参考**，不是扫描几何正确性或真实三维交付的验收结果：

![认可的轻漫画风格](Examples/HS-LOOK-001-approved-style.png)

下面是 **2026-11-03 Mac Catalyst 实际 RealityKit 小屋草稿**，由现有扫描、24 张自动照片和内置家具生成，未调用收费 AI：

![实际整房草稿](Verification/material-decor-2026-11-03/local-oblique.png)

![实际桌椅与木色柜体](Verification/material-decor-2026-11-03/desk-detail.png)

![照片中的两幅原墙画](Verification/material-decor-2026-11-03/art-detail.png)

**差距仍然存在：** 墙面的照明/乳白效果、地面材质边界、镜子和完整飘窗还没有达到目标。不能把示例图、通过编译或测试数量当作视觉验收。更多说明见[示例索引](Examples/README.zh-CN.md)。

## 当前进度

| 能力 | 当前事实 |
| --- | --- |
| RoomPlan 与自动参考照片 | 已有扫描、恢复、取消保留、本地户型核对基础；真机历史验收与本批验证需分开理解 |
| 本地小屋组装 | 原生端生成 USDZ 并可旋转预览，不依赖个人 Mac 生成服务 |
| 家具与照片材质 | 已接入内置桌椅、部分床/柜细节、主窗布帘、墙色映射、木色柜体、分区木纹与两幅原墙画 |
| HomeKit | 共享控制层和 Catalyst 基础已有历史真灯验收；本批是只读小屋预览，无新增真灯控制验收 |
| 新流程的采用与恢复 | 未完成，不会自动覆盖首页原模型或原灯位 |
| 全屋 | 仍待验证；当前一条卧室含套卫记录不能算整套住宅验证 |
| AI 与服务 | Mac 开发服务提供固定户型的整房 AI 样式预览与同源三维导出，正式服务待部署 |
| 发布 | 尚未做发布级完整验证，不宣称 TestFlight/App Store 就绪 |

最近批次 **24 项不同定向原生检查通过**，Mac/iOS Debug 构建与严格签名通过，Mac 实际显示通过；本批 **没有安装/运行 iOS**。历史全量测试结果不能替代当前整条产品链验收。[验证详情](Docs/验证摘要-2026-11-03.zh-CN.md)。

## 在 Mac 上打开源码

已提交 `HomeScene.xcodeproj`，可直接用 Xcode 打开。需要重新生成项目时，在仓库根目录运行 `xcodegen generate`。

最近验证环境是 Xcode 26.3（17C529）；项目部署目标 iOS 17、macOS 14。真机扫描需要支持 LiDAR/RoomPlan 的 iPhone/iPad。Xcode 选择自己的签名团队；源码中的开发团队/Bundle ID 是开发配置，不附带证书、描述文件或密钥。

- iPhone：选择 `HomeScene` scheme 和自己的连接设备。
- Mac：选择 `HomeScene` scheme 的 Mac Catalyst 运行目标，HomeKit 通过 Catalyst 接入。
- 原生菜单栏：`HomeSceneMenuBar` 是另行实现的入口，不作为原生 macOS 直接接入 HomeKit 的承诺。
- 本地检查：`HomeSceneTests` scheme，运行目标为 macOS；依赖私人留存扫描的集成用例在缺少资料时会跳过，不能将跳过记为通过。

[更多构建命令与限制](DEVELOPMENT_WORKFLOW.zh-CN.md)。

## 目录

| 路径 | 内容 |
| --- | --- |
| `Shared/` | 共享状态、HomeKit、布局、模型、材质、RealityKit 与 SwiftUI 页面 |
| `iOS/` | RoomPlan、相机、自动留图、扫描与二维码基础 |
| `MacMenuBar/` | 原生菜单栏入口 |
| `Assets/MiniatureLibrary/` | 随 App 打包的自制标准桌椅与通用纹理 |
| `Tests/` | 原生测试和合成 USDZ 测试夹具 |
| `Specifications/` | 当前架构及历史需求、技术调研、成本与协议 |
| `Service/`、`Scripts/Blender/` | 旧开发服务、实验与资源制作工具，不是用户必须部署的服务 |
| `Verification/` | 历史验证文字与少量明确挑选的渲染截图 |
| `Docs/`、`Examples/` | 交接、验证摘要、目录和认可风格参考 |

旧的长篇首页/计划/设备流程保存在 [Docs/History](Docs/History/README.zh-CN.md)，用于追溯，不重新决定开发路线。`BACKLOG.zh-CN.md`、`SOLID_SCAN.zh-CN.md`、`VALIDATION.zh-CN.md` 也保留为历史资料。

仓库排除了原始住宅照片/扫描、设备备份、真实连接文件、`.env.local`、凭据、编译产物、测试结果包和依赖缓存。**私有可见性不代替凭据隔离。** 本次仅创建归档与上传，没有调用外部 AI、改动原场景或操作实体灯。
