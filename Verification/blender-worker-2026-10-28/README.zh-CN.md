# Blender内部建模工作进程：2026-10-28

上一批是专门编写的桌椅样机；本批将同样的造型改为结构化JSON，经独立工作进程完成**建模、原坐标组装、导出、预览和资产校验**。没有增加App按钮，没有新AI调用、住宅上传、手机资料写入或原场景采用。

## 本批实现

- `Service/model_recipe.py`：当前二维批准／实际文件摘要核对，建模数据版本、原房间／物件／参考图绑定、形状和材质范围、数量／复杂度限制。JSON不提供世界坐标、代码或外部资源路径。
- `Service/blender_worker.py`：创建、幂等、持久化状态、执行、进度、取消、超时、未知结果恢复、输出校验与下载。运行中、发布及读取资产前再核对批准；旧来源不会作为当前新结果交付。
- `Scripts/Blender/compile-recipe.py`：固定脚本执行局部构件参数，保留源坐标／近似尺寸与ID；曲线／倒角转网格，打包贴图、USDZ、GLB、可编辑源文件和预览。可选局部正反向不修改扫描世界中心。
- `RealityKitRecipeAudit.swift`：从真实Apple加载器的网格顶点、根矩阵核对几何范围与原位置，不依赖渲染截图或包围盒近似。

服务端公开三维接口及App接入**尚未实现／启用**，原协调服务仍为`threeDConfigured:false`。本批任务为`selected-objects`，资产为`furniture-layer`；不是全屋交付。

## 实际验证

内部集成使用隔离数据库的受控二维测试结果／测试批准，复制现有主卧扫描框架及2张原照片，本地测试提供商不联网。**没有批准用户真实全屋，也没有让失败的生产任务绕过二维门槛。** 桌椅造型数据来自上一批AI助手核对照片后的建模，尚非任意照片自动生成。

| 项目 | 证据与结果 |
| --- | --- |
| 真实后台构建 | 4.5.15 LTS，最后一轮约5.82秒，包含JSON建模、导出及1张预览；不含此前人工写配方、下载和调试时间 |
| 完整几何 | 49个网格／69,320面／49材质槽在RealityKit全部读到，约0.56秒；没有丢失椅子支架或滚边 |
| 原位置与范围 | 两个原UUID对应根矩阵／米单位／局部尺寸／中心核对通过；误差只说明数字导出与扫描输入一致，不表示实物测量精度 |
| 材质参数 | 改为绿色皮革的独立任务实际构建并查看了预览，导出资产摘要不同；绿色仅为机制检查，不作为原实景配色采用 |
| 取消和超时 | 实际启动Blender、确认该任务PID存在后取消，所属进程退出；独立超时任务停止，无部分资产交付，不自动重启 |
| 可编辑源文件 | 发布后的`.blend`实际在Blender重开，2幅256×256木纹／皮革贴图均已内嵌，不依赖已不存在的staging路径 |
| Apple显示 | 原生macOS RealityKit实际显示及2000×1700截图已查看；不是iPhone或HomeScene内采用验收 |

最终完整服务回归97项全部通过（其中15项为新增工作进程控制检查），约57.89秒；日志与计数见[`service-tests.log`](service-tests.log)和[`test-summary.json`](test-summary.json)。真实Blender、RealityKit、取消／超时和便携性另有实际运行证据，不能由单元测试代替。集成、源坐标、截图、便携性与文件摘要分别见[`integration.json`](integration.json)、[`reality-kit-placement.json`](reality-kit-placement.json)、[`reality-kit-render.json`](reality-kit-render.json)、[`packed-source.json`](packed-source.json)、[`verification.json`](verification.json)。

[组合预览](../../../HomeScene-Concepts/2026-10-28/blender-worker-source-placement/preview.png) · [Apple实际画面](../../../HomeScene-Concepts/2026-10-28/blender-worker-source-placement/reality-kit.png) · [USDZ](../../../HomeScene-Concepts/2026-10-28/blender-worker-source-placement/model.usdz) · [可编辑源](../../../HomeScene-Concepts/2026-10-28/blender-worker-source-placement/source.blend)

## 修复与边界

最初组装时，非等比适配叠加旋转，经对象变换分解后出现约毫米级局部范围差；现已将完整变换写入网格顶点，未通过放宽范围检查掩盖问题。检查同时避开`Entity.visualBounds`组合子包围盒的过大近似，使用真实顶点；两者不能混为实物扫描精度。另修复源文件贴图仍指向发布前staging目录的问题，改为内嵌图片并实际重开检查。

目前限制了数据、面数、时间、输出容量和子进程环境，不宣称完整OS内存／网络沙箱；正式托管仍需进程监督与容量／隔离验证。模型局部正反向由开发样例依据照片／邻近关系指定，自动语义朝向尚未验证。

本批只变更内部服务／独立脚本和记录，原生App目标没有变化，未重复构建安装iOS，也未启动或操作手机。生产LAN只读核对仍累计10个调用记录、0活动任务；没有清额度限制、重启或改提供商。

下一步继续D1已有理解复用和完整二维、AI输出受约束建模参数，再扩展床柜、墙地、飘窗与墙画，并接入正式全屋三维下载／采用。扫描自动留图的深度覆盖、iPhone新资产显示／性能、跨端及离线／撤权仍保留，完整目标未完成。详见[协议与开发顺序](../../Specifications/Blender后台建模协议-v1.zh-CN.md)。
