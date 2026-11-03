# 原生重建接入验证

工作目录为项目根目录，复现输入仅位于私有work；不要将住宅照片或模型放入本目录。

- Tests: work/v13-native-room/tests3.log，21项通过。
- Builds: mac3.log、ios-initial.log；signatures.json记录当前可执行文件摘要。
- App真实回放：DEBUG参数 --furniture-placement-probe --native-room-rebuild-probe --furniture-probe-project <私有空项目> --native-room-source <私有保留扫描目录> --probe-directory <新私有输出目录>。两个路径必须含 /lu/work/，输出不可放入来源目录。只在独立draft生成、显示和程序旋转，不写当前房间或HomeKit。
- actual/result.json的seconds为归档前时间；integrity-summary.json另记从任务日志到最终报告的约212秒完整时间估算。
- ios-deployment/deployment.json记录同Bundle安装／普通启动及前后文件摘要比较；无卸载、还原、扫描或灯控。
- 源码source-final.tgz、changes.patch及所有住宅数据仅留work。

不能把Mac的已有照片重建回放当作iPhone系统区域采集或整屋质量验收。下一步见原生区域接入计划。
