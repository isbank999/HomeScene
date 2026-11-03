# Blender参考图建模样机：2026-10-28

本批接续Blender技能调研，用现有主卧桌椅照片制作了**独立、可转动的真实网格／材质样机**。不是照片贴在平板上，也不是正式全屋生成任务；没有上传新素材、调用付费推理、替换手机小屋或操作实体灯。

## 实际结果

| 检查 | 结果 |
| --- | --- |
| 运行环境 | 任务目录内Blender 4.5.15 LTS Intel版；官方DMG SHA-256一致，应用严格签名检查通过；未全局安装技能／MCP，未改用户Blender设置 |
| 几何与材质 | 49个网格，69,320个三角面；皮椅包含分体靠背、双扣软垫、扶手、支架、五星脚与双脚轮；桌子包含木质桌面、宽抽屉、桌腿，木纹与皮革为随包图片材质 |
| 多视角 | 实际生成并查看组合斜视、椅子正／侧／背面、组合俯视；最后一轮建模、导出及5张渲染约23.18秒，不含人工观察、写脚本、运行环境下载与编译时间 |
| Apple读取 | RealityKit `Entity(contentsOf:)`实际加载49个网格、69,320个三角面，约0.51秒；上方向、米单位与整体高度检查通过 |
| Apple显示 | 独立原生macOS RealityKit ARView实际显示并截图，2000×1700；支架、脚轮、滚边和材质可见。不是HomeScene内采用验收，也不是iPhone渲染验收 |
| 资产 | 保留可编辑`.blend`、`.usdz`、`.glb`、随包纹理、渲染和结构化记录 |
| iOS | 没有修改App目标或原生源码，本批未重复构建／安装；上一批已部署的85d318e0…仍为当前开发构建 |

[Blender组合渲染](../../../HomeScene-Concepts/2026-10-28/blender-reference-pair/pair-three-quarter.png) · [RealityKit实际画面](../../../HomeScene-Concepts/2026-10-28/blender-reference-pair/reality-kit.png) · [USDZ](../../../HomeScene-Concepts/2026-10-28/blender-reference-pair/reference-desk-chair.usdz) · [可编辑源文件](../../../HomeScene-Concepts/2026-10-28/blender-reference-pair/reference-desk-chair.blend)

证据：[`runtime-verification.json`](runtime-verification.json)、[`build-result.json`](build-result.json)、[`reality-kit-load.json`](reality-kit-load.json)、[`reality-kit-render.json`](reality-kit-render.json)、[`verification.json`](verification.json)。最后一份包含原参考照片摘要和交付文件摘要。

## 本次解决的问题

1. 原AI分析把桌下黑色空气净化器描述成桌子的肋板；从原照片复核后排除，避免把杂物／其他设备并成家具结构。原7件分析可作参考，不能把`evidenceSufficient`当成款式、颜色完全正确。
2. 首轮sRGB纹理写入发生重复变暗，木桌接近黑色；已修正编码空间，并降低木纹幅度、提高皮革粗糙度。
3. 初次USDZ在RealityKit只读到35个网格，支架／滚边等曲线构件丢失；已在导出前转成网格，Apple端复核49个全部读到，三角面与Blender一致。
4. 通过减少曲线离散密度，将190,360面降为69,320面；没有据此宣称全屋性能通过。

## 样机边界与下一步

这次是AI助手核对照片后编写几何脚本，由Blender执行。**尚未实现用户上传任意照片便自动得到模型的服务**，不能把人工开发样机称为通用影像到三维模型供应商。模型背面支撑／底部部分来自合理推断，样机颜色是参考照片的近似材质；原扫描提供近似比例，未逐项做实物测量或用户视觉验收。

两个源UUID有独立映射；桌子的原扫描长轴为局部Z，样机展示长轴为Blender X。本次仅独立摆放展示，未声称原房间方位／摆放已还原，未写入原场景。

接续顺序：将可重复的建模／材质／网格化导出操作整理为受约束的后台配方与工作进程，限定对象、面数、贴图、执行时间与资源；再接入已确认二维方案的原坐标组装、下载与检查。正式全屋三维仍要当前二维批准，不能跳过采用步骤。Blender服务运行在开发机／服务端，产品用户不需要学习Blender或看到新增复杂工具页。

真实全屋二维、自动建模服务／费用、整屋组装、墙画与飘窗、iPhone渲染／性能、新流程迁移及离线／撤权仍未全部完成。扫描自动留图与RoomPlan运行时深度覆盖核验仍在原清单，样机不替代这些工作。不要求用户为本次样机重新拍照。
