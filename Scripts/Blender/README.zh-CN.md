# Blender开发样机脚本

接续已新增内部工作进程：`compile-recipe.py`读取`blender-recipe-v1`局部形状／材质参数，由`Service/blender_worker.py`绑定当前二维批准、执行与校验。它不接受调用者Python或世界坐标。能力、限制及接入顺序见[协议](../../Specifications/Blender后台建模协议-v1.zh-CN.md)与[真实工作进程验证](../../Verification/blender-worker-2026-10-28/README.zh-CN.md)。公开App三维接口仍未启用。

`examples/desk-chair.recipe.json`来自已核对照片后的开发样机。全零`inputDigest`是未绑定占位，不授权启动任务；必须结合服务取得的当前批准来源验证。它不能充当任意用户桌椅的固定替代模型。`RealityKitRecipeAudit.swift`按真实顶点和源矩阵核对工作进程输出，避免包围盒近似掩盖偏差。

`build-reference-pair.py`按已经人工核对的主卧桌椅照片建模，是开发实验，**不是任意照片输入的自动建模服务**。脚本只在传入输出目录写入文件，不访问HomeScene资料、网络、模型API、钥匙串或HomeKit。

采用已审阅的[blender-headless](https://github.com/remiehneppo/blender-skills/tree/main/skills/blender-headless)后台执行方式，参考[arjun988/blender-skills](https://github.com/arjun988/blender-skills)的参考图／轮廓、材质、多角度核对与导出顺序；实际几何脚本为本项目编写，没有复制运行第三方技能代码。来源版本及许可证记录在`work/blender-skills-review/`。

在任务根目录运行（Blender放在任务目录，无需全局安装）：

```sh
work/blender-pilot/runtime/Blender.app/Contents/MacOS/Blender \
  --background --factory-startup \
  --python outputs/HomeScene/Scripts/Blender/build-reference-pair.py \
  -- /absolute/path/to/new-output-directory
```

输出独立`.blend`、USDZ、GLB、纹理、5张视角图和结果JSON。模型只做独立展示，不会读取或覆盖原房间；不要将脚本中展示坐标直接用于家中摆放。

`RealityKitAssetAudit.swift`使用真实Apple加载器核对网格、材质、面数、米单位与上方向；`RealityKitRender.swift`创建临时macOS窗口，截图后退出，不使用HomeScene存储。已验证环境为Intel macOS15.7.7、Blender4.5.15、Xcode26.3；其它版本未宣称兼容。

```sh
xcrun swiftc -parse-as-library RealityKitAssetAudit.swift -o audit
./audit /absolute/sample.usdz /absolute/audit.json
xcrun swiftc -parse-as-library RealityKitRender.swift -o render
./render /absolute/sample.usdz /absolute/existing-output-directory
```

两份Swift命令应在本目录运行。实际证据及限制见[样机验证](../../Verification/blender-reference-pair-2026-10-28/README.zh-CN.md)。正式服务需要受约束配方、资源隔离、超时／取消和输入／输出检查，不直接执行用户或模型上传的任意Python。

接续视觉纠偏新增 `build-chair-appearance-study.py` 与 `render-chair-room-study.py`，用于留存皮椅照片指导的真实曲面／软垫／木壳研究和扫描场景对照，不属于冻结的正式编译协议。它们只生成独立副本，**仍未达到HS-LOOK-001，也不是自动照片建模服务**。实际图、Apple读取、成本核验与手机保数据安装结论见[本批验证](../../Verification/chair-appearance-and-cost-2026-10-28/README.zh-CN.md)。

**生成粒度已按用户最新要求改为整房／整屋。** `asset-pilot.py prepare-scene`冻结整体微型场景参考；`import-miniature-scene-study.py`接收一个整体GLB并绑定房间集合，允许只有一个合并网格，灯位独立于家具节点。原椅子／逐件配方仍是历史控制实验，不是产品默认流水线；`optimize-generated-asset-study.py`只保留为本机减面研究。实际接入证据及未完成项见[整体场景验证](../../Verification/miniature-scene-2026-10-28/README.zh-CN.md)。
