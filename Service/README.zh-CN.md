# HomeScene 二维方案开发协调服务

此目录实现 HS-PLAN-20261026 的任务协调、来源验证及受控建模／渲染基础。App提交已确认户型和照片；完整自动外观效果、正式三维体验及生产云端仍未完成。

**2026-10-30当前接续：** 整房照片外观升级为 `room-photo-appearance-v2`，增加受限家具比例适配和源隔墙派生的地面配色区域，仍保持原平面范围／朝向／底部，不接受AI世界坐标。预览与完整导出共用适配／配色审计；98项服务及37项原生检查通过，实际Blender和RealityKit加载146网格通过，仍不是自动AI效果通过。8方向取景、展示剖切、原墙画冻结及未定位图片保留沿用。真实配置保持 `miniature_scene_pilot`，未开启新模式或正式三维，见[当前证据与限制](../Verification/room-finishes-2026-10-30/README.zh-CN.md)。

内部试验在 `geometry_recipe_pilot` 下另配 `HOMESCENE_ROOM_PHOTO_SURFACES=1`，新版客户端必须声明 `supportsRoomPhotoAppearance=room-photo-appearance-v2`，报价亦返回 `roomAppearanceVersion`；V1只保留历史读取，不能借旧报价授权新用途。每房最多一次结构化请求，图像接口调用数为0；AI为现有ID提供造型／材料、区域选择及画面选区，资源由协调器生成并验证。新版三维默认关闭；`HOMESCENE_ENABLE_APPROVED_3D=1` 仅供明确批准后的内部导出联调，不代表正式体验已验收，也没有在当前真实配置中开启。

以下多段是历史实现记录；当前顺序以[结构与外观分离补充](../Specifications/扫描结构约束与外观创作分离-2026-10-29.zh-CN.md)和上述最新验证为准。

**当前主线（2026-10-28）：** 新增`miniature_scene_pilot`，一次整体小屋图片创作，不调用逐件家具图／基元参数，也不把严格俯视作为默认外观。源码中的旧room_batch／atlas／geometry策略保留为历史实验，不能继续决定产品默认体验。新路径绑定完整布局与照片版本，但图片允许微型比例简化；人查看确认后才进入后续三维。新模式的原生报价、来源验证、保存与简洁外观查看已接入，真实图片质量、普通生产策略切换与整体三维尚未通过。见[整体预览协议](../Specifications/整体小屋二维创作协议-2026-10-28.zh-CN.md)。

2026-10-28接续：`analysis_reuse.py`实现`retained-analysis-v1`，报价可带只含照片记录指纹的`analysisSource`，最多64KB；源布局／风格／模型／线路相同且原照片全部保留时，沿用已完成并通过表示核对的理解，减少报价和实际调用。提交／执行重新校验，失效不增加分析；每次出站请求受已确认总上限约束。设计清单记录复用来源，原生独立验证。失败的非方形透明PNG仅等比预览，不修格子、不发布为图集。113项服务检查及真实报价／候选恢复见[本批记录](../Verification/analysis-reuse-2026-10-28/README.zh-CN.md)。

后续拟让AI输出受约束造型参数，由Blender稳定绘制二维并在批准后交付三维，详见[衔接方案](../Specifications/二维预览与Blender主线衔接-2026-10-28.zh-CN.md)；目前没有自动切换生产策略或追加模型调用。分析输入语义变化时须提升`ANALYSIS_VERSION`，不要把旧来源复用当成外观批准。

上段参数拼装方向已被最新整房／整屋要求覆盖，不再作为主外观路线。`miniature_scene_pilot`只在运营者显式配置、App展示新用途并取得相应素材／费用确认后可调用；不复用旧任务剩余额度，不重放原上传中任务。

2026-10-28新增内部`model_recipe.py`／`blender_worker.py`，已实现受约束局部建模参数、二维批准／来源校验、持久状态、Blender执行、取消／超时／恢复及便携资产交付；97项服务检查、真实Blender和RealityKit原坐标显示通过。**尚未接公开HTTP／App，也未实现任意照片自动输出建模参数**，`threeDConfigured`保持false。详见[内部协议](../Specifications/Blender后台建模协议-v1.zh-CN.md)与[结果和余项](../Verification/blender-worker-2026-10-28/README.zh-CN.md)，不通过启动参数启用测试提供商。

新增`room_atlas_pilot`试验：每房一次理解、每组最多9件家具一次外观图和一次核对，再由程序按原矩阵组合全屋；分格、语义、俯视和组合角点都需通过。首个手机任务已真实返回外观图，但分格／视角不合格，2次调用后停止，没有形成可批准全屋。不能把本试验当作已可用的正式生成方案，见[实际任务、连接及完整余项](../Verification/appearance-atlas-2026-10-27/README.zh-CN.md)。

**默认仍为HOMESCENE_GENERATION_POLICY=cost_review，不自动调用或切换供应商。** room_batch_pilot允许经明确授权的房间级试验，必须另外配置HOMESCENE_ESTIMATE_ROOM_BATCH_USD，不能继承旧逐件估算。per_object_pilot仅保留为退役原型；不作为正式产品路径。供应商未最终选择。US$1.05人工估算不是官方单价／成功账单。详见[成本与选型补充](../Specifications/成本纠偏与服务选型-2026-10-27.zh-CN.md)。

当前仅限个人开发联调。没有配置真实密钥、视觉模型、风格参考和费用估算时，服务如实返回未配置，不创建付费任务。单元测试的 FixtureProvider 仅在测试内注入，不能通过启动参数切成演示生成。

## 环境和启动

Python 3.11+，依赖见 requirements.txt。项目当前使用 Codex 提供的 Python；qrcode 安装于本目录忽略的 .deps，Pillow、cryptography 来自该运行时。独立部署可使用虚拟环境：

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python server.py --init
.venv/bin/python server.py
```

以上命令在本目录运行，默认仅监听 127.0.0.1:7443。初始化生成私有 .state、TLS 证书和 .homescene-generator 连接文件／二维码；不创建或修改提供商凭据，重复初始化不自动轮换现存凭证。

OpenAI 密钥通过安全设置流程写入**经用户确认的专用环境文件**；本机已保存到本目录 .env.local，权限为 0600，密钥名 HomeScene-Design-Development，Personal／Default project。不要把密钥放入 App、二维码、文档或终端输出。配置字段见 .env.example：

- OPENAI_API_KEY：只由服务读取，不自动复用其他项目环境。
- OPENAI_VISION_MODEL：账号实际可用、同时支持图片输入与严格结构化输出的模型；本机配置 gpt-6-sol。
- OPENAI_IMAGE_MODEL：本机使用 gpt-image-2.5-sunburst-2026-09-08。GET /v1/models 鉴权已返回200，两个模型均可见；没有据此宣称实际付费生成权限、余额或效果通过。
- HOMESCENE_STYLE_REFERENCE：本机已认可 HS-LOOK-001 的图片路径；读取时核对固定 SHA-256。该私人参考图不放进公开源码或 App，生产版需要另行准备有权使用的通用视觉基准。
- HOMESCENE_ESTIMATE_ROOM_USD／HOMESCENE_ESTIMATE_IMAGE_USD：运营者对每房理解／每件家具图的正数美元估算。本机暂为0.30／0.75，仅供首轮联调。配置缺失不发报价；估算不是实际计费上限，也不是提供商官方按件收费，不把测试数值当正式产品价格。
- HOMESCENE_ESTIMATE_ROOM_BATCH_USD：房间级试验的每房完整美元估算，包含理解、一次房间图、一次核对及相应图片输入。目前没有实际成本依据，未配置。估算随房间数计，不随家具数增加独立出图次数。报价同时记录生成模式、图像数量、最大调用数；模式改变必须重新确认。

手机联调需在独立状态目录初始化 Mac 的实际可解析主机名，例如 --hostname your-mac.local，并显式 --listen 0.0.0.0；证书主机名必须与连接地址一致。先在首页连接生成服务，再开始扫描，避免二维码相机与正在保留的 ARSession 抢占相机。App 也支持打开私有连接文件。该文件／二维码包含本协调服务的设备凭证，应只交给本人设备；不含 OpenAI 密钥。

当前实测为 Mac 的 localhost HTTPS；手机局域网连接尚未验证，未开放公网。正式产品应使用部署后的云端服务，不能要求用户的 Mac 常开。

后续补充：手机已实际连接Mac的个人开发局域网HTTPS服务17445，App确认后上传17张照片并建立任务；原localhost17444服务与额度阻塞保持。局域网服务使用独立状态及相同持久证书，连接页能直接显示Mac提供的设备连接，不需要在“文件”中找未共享的目录。本机代理通过显式`--local-gateway`及独立非秘密配置接入，凭据只在进程内读取。`HOMESCENE_PROXY_UNPRICED_CONSENT_REQUIRED=1`仅适用于本机代理图集试验，金额为null并额外确认账户额度，不能显示为免费；默认配置仍是cost_review。

## 任务流程和恢复规则

1. GET /v1/capabilities 读取配置状态。连接时以服务证书 SHA-256 固定指纹，同时验证 TLS 主机名、有效期和服务端用途；没有全局关闭证书验证。
2. POST /v1/estimates 只发送数量、总字节数与输入摘要，返回 30 分钟有效的单次估算。此时没有上传住宅照片或调用提供商。
3. App 显示房间、家具、照片和机位的提交范围、提供商、估算及风险说明，用户明确同意后才 POST /v1/jobs。客户端 UUID、布局／照片／风格摘要和估算绑定，不按房间名称合并任务。
4. PUT /v1/jobs/{id}/photos/{photoID} 单独上传原图并核对 SHA-256；POST .../commit 确认资料完整后入队。重复上传、提交和查询不会重复创建付费工作。
5. room_batch_pilot先为全部房间建立固定坐标画布：墙、门窗、家具占位来自确认布局。每房选择最多8个机位，一次理解所有主要家具，再以布局引导图、风格图与参考照片生成一张房间俯视候选。随后另一次图像理解报告实际可见物件及包围框；数量、外观、视角或位置明显偏离时，保留候选与报告，停止发布且不自动重画。每房最多3次调用，费用包含核对；这不是每房只有1次总API请求。退役per_object_pilot才逐件出图。
6. GET /v1/jobs/{id} 查询，成功后下载 preview.png 和 design.json。App 复核PNG、摘要、原布局、对象与照片身份、外观完整性和资产清单。房间级清单另外携带roomPreviews／roomInspections，客户端核对每房坐标画布和物件完整性、位置范围；不把一张房间图伪装成每件独立家具资产。核对失败或任务中断时，状态可携带独立review描述，GET .../review.png只读下载已保留的房间候选，仍需设备鉴权和摘要检查。这不是result，不提供批准；已成功的旧方案不会被重新标成失败候选。
7. POST .../approval 要求当前结果、输入摘要及明确确认，重复确认返回同一批准记录。当前始终返回 threeDConfigured:false，不偷跑三维。

SQLite WAL 保存任务、报价、每次调用及批准；文件原子写入，服务状态目录有进程锁。新方案使旧批准失效，迟到结果不能替换新方案。App 本地还保存 generation.json 和每次请求的独立历史；布局／照片变化后，旧结果不能批准为当前资料。

断线后查询旧任务；服务器重启时将结果不明的已开始调用标为待核对，**不自动重发可能已计费的请求**。GET 404 也不由 App 自动补建付费任务，需重新确认费用。停止任务只阻止后续步骤，不能撤回已经发给提供商的调用或保证退费。原稿与任务资料保留，不自动清空。

真实诊断确认额度不足后，协调服务保存generation_hold；能力接口会显示额度错误并阻止新报价／提交，其他未启动任务保留为needs_review。处理账单／限额后，操作者可用同一 --state 参数加 --clear-generation-hold 明确清除；这不会调用提供商或重放旧任务，需要重新明确准备任务。接口没有向普通设备凭证开放清除操作。

每次调用记录可获得的提供商 request ID、response ID、usage、开始／结束时间；不会记录 Authorization 或提供商原始错误正文。真实费用和耗时仍须首个获授权的实际任务验证。

## 检查与限制

```sh
python3 -m unittest discover -p 'test_*.py'
```

82项服务测试覆盖原有输入／授权、幂等、批准、超时不重发、HTTPS、脱敏和额度阻塞，以及按房调用数、多房组合、失败候选保留／只读鉴权下载／重开且不可批准、取消后不开始核对、模式变更失效和图像／布局检查。另覆盖完整主体提取、立面／落地／高处表示、扫描位置与上下关系、照片总览与优选、来源一致、分视角批次与实际调用上限。圆桌判别小修后31项相关检查再次通过。测试图像是受控色块，不能证明真实AI质量。正式OpenAI连接仍保留额度阻塞，不恢复旧失败任务；对应历史诊断见[诊断与状态保护](../Verification/provider-quota-2026-10-27/README.zh-CN.md)。本机代理已有另行批准的真实单张返回，但布局仍未通过；不覆盖或改写旧记录。

最新图集试验使用 `source-context-v1`、`surface-aware-v2`、`surface-guide-v5`和`camera-batches-v1`。保留扫描位置与上下关系，俯视家具和柜门立面分组，每张图只用一种相机。报价须提供按房 `roomViewCounts:[俯视件数,立面件数]` 和 `supportsCameraBatches:true`；程序重新核对来源，按每房理解＋每页绘制／核对计算上限。当前两房为3页、最多8次，旧6次同意不能沿用。合并iOS已安装，用户新确认的31张任务在1／8次理解后因桌柜不确定停止，尚未走到新绘图。既有成功理解的复用仍待实现，完整全屋效果未通过，详见[最新部署、实际调用与未完成项](../Verification/camera-batches-2026-10-28/README.zh-CN.md)。

批量图集试验的最新参考准备为 `album-views-v1`：每房超过8张来源时，本地生成包含全部来源的编号总览，配合最多7张优选大图；每次最多8幅住宅参考图，调用数量不增加，但图像token和实际费用仍需核实。优选使用画面差异和已有真实机位，不制造机位；总览／优选均不等于覆盖验收。报价与设计清单绑定规则版本，保留选图证明和总览。理解不足的终止任务可在GET状态中携带只读photoReview，客户端按原坐标显示集中补拍位置；它不是二维结果，不开放批准，也不自动重试。实现、真实旧任务检查和余项见[本批记录](../Verification/photo-coverage-2026-10-27/README.zh-CN.md)。

生成引导现使用实际分析的墙地／家具颜色及固定类别标签，坐标不变；提示不再把所有住宅固定成奶白墙，也不从木家具推定木地板。标签仅用于输入引导，输出仍需去除。语义引导的实际出图改善尚未验证，本批未发新AI请求。

房间级合成按原坐标裁切房间轮廓并重画结构线，设计清单始终保留原户型。图内家具仍由生成模型绘制，依赖模型辅助核对及用户检查；不能据此保证真实厘米精度或模型核对绝对可靠。**墙画／镜子等RoomPlan未识别装饰的结构化提取、墙面归属与图案保留尚未实现**，不能靠提示词声称已收录。真实全屋风格、款式一致、朝向、比例、延迟与成本仍需验收。

尚未实现：真正三维资产生成／组装／下载、方案自然语言修改、云端多用户隔离与鉴权、限额／正式账单、资料删除与保留期限 UI、生产部署与并发生成、完整新方案跨端包。首次实样通过前，不扩张成大量逐件操作页面。

接口依据（2026-10-27 核对）：[OpenAI 图片编辑接口](https://developers.openai.com/api/reference/resources/images/methods/edit)、[结构化输出](https://developers.openai.com/api/docs/guides/structured-outputs)。实际账号访问及生成效果尚未验证。

失败图集只读恢复补充：状态可携带appearanceReview，GET .../appearance-review.png仅返回该任务已保存的候选，保持任务失败状态且不能批准。兼容已完成2次调用的首个手机任务，不需要重放。客户端另存appearance-candidate.png；查看时不把图集当作房间平面图叠墙线。本批60项服务检查、真实Mac资料副本下载和图形查看通过；手机部署因设备不可用待续。完整边界见[候选恢复记录](../Verification/appearance-recovery-2026-10-27/README.zh-CN.md)。
