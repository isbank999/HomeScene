# 今晚新方案的技术核对与统一基线

日期：2026-10-26。对应 [HS-PLAN-20261026](../../Specifications/HomeScene-新方案统一开发基线-2026-10-26.zh-CN.md)。本轮是需求／技术／代码状态核对，未运行 App、自动回归、生成请求或设备安装，不报告新的功能通过数量。

## 核对范围与证据

| 范围 | 实际核对 | 可以得出的结论 |
| --- | --- | --- |
| 房间合并 | Apple 官方多房间文档／WWDC23，本机 RoomPlan Swift 接口 | 相同或重定位的世界坐标与结构合并 API 存在；新采集路径仍需实现 |
| 户型修正 | ManualPlanEditor、ManualRoomPlan 与原结构代码 | 有单房拖角点和几何校验；新全屋共享墙／整墙拖拽未完成 |
| 照片关联 | ScanReferenceFrame、RoomScanner 生命周期 | 有部分同帧机位字段；新拍照阶段与跨房恢复不能当作已完成 |
| 二维参考生成 | OpenAI 官方图像生成／编辑接口，Meshy Image to Image | 多图参考／图像变换接口存在，不保证平面布局精确，需结构化约束 |
| 真实三维 | Meshy Multi-Image、Tripo Multiview 官方接口 | 有对象资产生成方向，不证明能把全屋平面图一键变成尺寸准确住宅 |
| 资源交付 | Meshy Quickstart、Asset Retention | 有异步查询／下载流程，资产和链接有有效期，需要自己保存 |
| 控制与数据 | HomeStore、ControlID、BindingPoint、SceneTransfer、旧全屋布局 | 控制身份与本机匹配可复用；新模型、多发光点和异常需回归 |
| UI 与引导 | 今晚的 Habitat 官方截图研究、Apple Onboarding、本地 UI 方案 | 能形成设计依据；没有 Habitat 实机研究或新 UI 功能通过 |
| 视觉 | 已确认图像的 SHA-256 | HS-LOOK-001 文件未变，仅二维风格确认通过 |
| 源码 | 对比 work/v13-native-supplement/source-frozen-final.json | 344源码／配置／工程文件同摘要，无缺失；没有把本轮文档称为 App 更新 |

原始代码比对记录在 work/plan-audit-2026-10-26/source-audit.json；最终文档摘要与一致性检查会保存在同目录和本目录。原生照片、用户模型、设备标识或凭据不加入本核对目录。

## 技术上的关键修正

1. 增加 AI 全屋二维平面预览；用户明确确认当前方案后，才能提交正式三维生成任务。三维完成后仍需旋转检查并采用，再做灯具定位。
2. 结构线图与 AI 外观平面预览是不同的确认。AI 不能自由改户型；预览图和结构化草案须一致，三维继续引用同一版本。
3. 不能只保存二维图片再猜坐标，不能把整套住宅平面图当作一个对象输入普通图片转三维接口；需自动准备对象参考并按全屋布局组装。
4. 批准快照绑定布局、照片、风格、整理和草案版本；修改后旧批准失效，重复点击／过期结果／网络恢复需要单独测试。
5. 开发 Mac 可只运行协调服务，正式使用云端协调服务加生成 API；仍未选择提供商、测量费用或验证三维质量。

## 未完成与不得混淆

- 未完成：新 UI、连续多房间、重定位、全屋编辑、定位拍照、真实 AI 二维预览、批准门禁、三维生成组装、手机新资产质量和成本／性能。
- 已确认的是单角落概念图风格；不是 AI 全屋平面预览或可旋转模型已通过。
- 历史 HomeKit／保存／迁移检查不替代新生成链路；原椅底烟雾仍未修复。
- 本轮没有生成 API 调用、素材上传、密钥配置、付费、代码更改、编译、安装、数据清除或实体灯控制。
- 后续代码批次仍先构建、备份、同 Bundle 安装、无参数启动、前后文件核对；本轮仅文档工作不重复安装旧产物。

## 官方来源

- [Apple 多房间](https://developer.apple.com/documentation/roomplan/scanning-the-rooms-of-a-single-structure)：共同坐标与中断重定位。
- [WWDC23 RoomPlan](https://developer.apple.com/videos/play/wwdc2023/10192/)：结构合并工作流。
- [Apple Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)：交互、上下文和可跳过引导。
- [OpenAI 图像编辑](https://developers.openai.com/api/reference/resources/images/methods/edit)与[图像指南](https://developers.openai.com/api/docs/guides/image-generation)：参考输入与布局／一致性局限。
- [Meshy Image to Image](https://docs.meshy.ai/en/api/image-to-image)、[Multi-Image to 3D](https://docs.meshy.ai/en/api/multi-image-to-3d)：图像与三维资产两个阶段。
- [Meshy 快速接入](https://docs.meshy.ai/en/api/quick-start)、[资产保留](https://docs.meshy.ai/en/api/asset-retention)：任务和交付。
- [Tripo Multiview](https://developers.tripo3d.com/en/docs/generation-multiview-to-model/standard)：按视角规范准备资产参考。
