# 真实API额度诊断与停止提交：2026-10-27

**当前诊断已确认 OpenAI 返回 HTTP429、error.type=insufficient_quota。** 当前账户无法继续生成；需要核对API预付余额、组织／项目支出上限或用量上限。现有记录的具体error.code为未分类，不能据此断定余额已经清零，或具体是哪一级限额。最早住宅请求的HTTP错误码没有保留，不追溯伪造其原因。

本批没有得到二维图片或三维模型，D1／D5仍未通过真实效果验收；不把鉴权成功、可见模型或服务测试当作生成成功。

## 实际调用与授权

- 用户明确允许一次不含照片的最小文字诊断，预估低于US$0.01。使用gpt-6-sol、16个最大输出token、无推理、store:false，只发送“Reply exactly OK.”，没有照片或图像生成请求。
- 本地独占开始标记保证诊断只发一次，约2.05秒收到上述额度错误。没有自动重试、没有更换密钥／模型或服务商、没有购买额度或修改账户限额。见 [开始记录](text-diagnostic-started.json) 与 [原生调用结果](text-diagnostic-result.json)。
- 至此真实提供商POST共2次：此前1次住宅外观理解失败、本批1次无照片诊断失败。图像生成0次、三维0次；两次均无返回的usage，实际计费仍需以提供商账单为准。
- 原住宅任务继续保留failed，不把本次诊断改写进旧调用错误。等待用户处理账户，并明确继续原测试后，再按相同素材范围／费用准备新任务。

## 已实现的额度保护

1. 按当前官方错误文档保留并区分credit_balance_exhausted、organization_spend_limit_exceeded、project_spend_limit_exceeded和organization_usage_limit_exceeded；宽泛insufficient_quota保留为“余额或额度不足”，不混成请求频率限制。不会把原始错误正文、住宅图片或凭据写进错误摘要。
2. 已确认额度问题写入协调服务的SQLite状态，独立于原任务。重启后仍显示额度错误，配置文件保持有效；能力接口区分本地configurationComplete:true和当前configured:false／generationHeld:true。
3. 额度问题阻止新报价、已报价但未创建的新任务、上传后的提交及后续提供商调用；已完成／失败任务仍可查询。其他尚未启动的上传／排队任务保留为needs_review，不丢资料。
4. 操作者确认账户问题解决后，可执行 --clear-generation-hold 清除阻塞。此操作不发送网络请求、不重排旧任务、不恢复旧付费工作；需要新的明确任务操作。没有增加手机主界面按钮，也不依靠轮询付费接口检测余额。
5. 不对所有400／429错误一概阻塞所有用户任务；普通输入失败不会写入全局额度状态。状态无法验证时停止准备生成并提示核对，避免损坏记录导致误发。

## 验证结果

- **21项服务测试通过，0失败**；覆盖不同额度码、重启保留、旧报价／提交拒绝、其他未启动任务保留、明确清除后不重放、错误状态拒绝、既有完整性／授权／幂等／HTTPS保护。见 [测试日志](service-tests-final.log)。
- 实际HTTPS读取能力接口显示配置有效但当前额度不足；报价返回503／provider_quota，未插入新任务或增加提供商调用。见 [实际接口核对](held-service-verification.json) 与 [能力响应](capability-held.json)。
- 用既有Mac Catalyst客户端读取真实服务，实际页面正确显示额度不足，并且没有“同意生成”入口；正确固定证书通过、错误指纹拒绝。本次UI核对调用AI为0，不代表之前从未发过AI请求。见 [页面](design-service.png)／[原生核对](design-service.json)；其中ready表示检查页面已加载，不是生成服务已恢复。
- 仅修改4个Service源码／测试文件；378个冻结文件全部保留，370个非Service文件含App输入与测试均未改变。见 [源码变化](source-comparison.json)／[冻结](source-frozen-final.json)。手机仍是上一批已安装的最新构建，未重复安装同一二进制；iOS实际额度提示／局域网连接尚未验证。
- Mac正式Scene／WholeHome前后42文件SHA-256一致，见 [资料核对](mac-data-verification.json)。独立联调窗口检查完成后关闭，未替换模型或操作实体灯。

## 接续与尚未完成

用户处理 [API账单](https://platform.openai.com/settings/organization/billing)／[用量限额](https://platform.openai.com/settings/organization/limits)后，明确继续原素材的最多两次调用、估算US$1.05的小样，才清除本地额度阻塞并建立新任务；费用变化需重新说明。简单实验亦可评估gpt-6-luna，但切换模型不会恢复不可用的API额度，本轮没有改模型。

随后仍按唯一基线：D1实际二维结果／风格、费用与批准 → 一件真实三维资产验证 → 全屋交付。全屋二维／三维、墙画等未识别装饰、真实连续扫描／重定位／照片质量及新绑定流程均未完成，旧待验不变。

技术依据：[官方错误码](https://developers.openai.com/api/docs/guides/error-codes)、[支出限额](https://developers.openai.com/api/docs/guides/spend-limits)。额度类错误需要先处理账户原因，不能靠自动重试修复；本轮不推断具体账户余额。

## 用户成本反馈后的纠偏

用户质疑单椅子US$1级成本及OpenAI选型后，已核对原方案：三维候选为Meshy／Tripo，未锁定供应商；US$1.05是人工实验估算而非实际单价。已将逐件二维实验默认停用，当前cost_review优先显示方案调整，停止沿旧预算请求新任务；即使账户额度恢复也不自动启用旧路径。

当前实际HTTPS能力为costPlanStatus:review_required、productionReady:false，新报价503／cost_review。新增缺省／未知模式均不发请求的检查，**22项服务测试通过**，见 [最新测试](cost-policy-tests-final.log) 与 [实际状态](cost-review-verification.json)。只更改Service文件与文档，370个非Service源码／工程／测试文件保持，未产生新提供商调用、修改密钥或购买额度。

默认方案与成本依据已改入[成本／选型补充](../../Specifications/成本纠偏与服务选型-2026-10-27.zh-CN.md)：本地结构、按房间批量二维、按独立三维外观生成并复用，先比较整屋预算和效果再定供应商。替代供应商及批量生成还未接入，不能把方案修改当成实际降本或生成成功。
