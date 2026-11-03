# 原生区域采集容量与V2归档验证

- tests-final2.log：48项定向检查，0失败／跳过；新归档8、区域12、启动7、原生8、恢复7、实体6。首轮静态引用错误及旧恶意路径测试构造失败已修正，原日志保留。
- ios-final.log／mac-final.log：签名构建成功，两端严格codesign验证通过。329个源码／配置／工程文件冻结，源码包和changes.patch仅留work。
- 独立实物资料检查：将HOMESCENE_NATIVE_AREA_FIXTURE设为本机私有旧V1手机USDZ、HOMESCENE_NATIVE_AREA_OUTPUT设为新的输出文件，通过xcrun xctest -XCTest HomeSceneTests.NativeAreaRuntimeFixtureTests/testActualPhoneArchiveRepackAndPackageRoundtrip <HomeSceneTests.xctest>运行。1项通过；未提供私有资料时此单独用例会明确跳过，不混入48项。
- 真正的16张HEIC由系统读取器核对，索引9173字节，所有原图及Render摘要不变；79,707,422→61,920,560字节。RealityKit载入、ModelIO统计和两种包往返通过；另以Python zipfile核对22条目CRC。此流程只重新归档，不重新系统重建、不提高画质。住宅原图、机位和模型不进入Verification。
- 新采集每张检查字节数，原始300MB／128张，约270MB留写入余量；资源停止理由持久化并在草稿提醒，不能解释为扫完整。旧V1重新生成保持原载荷。扩大容量的真实采集尚未验收。
- iPhone同Bundle备份／安装／普通启动／再备份，106文件及所有SHA一致；上次85文件仍在且完全相同。Mac正式42文件不变。没有自动扫描、替换房间、恢复旧备份、写入实灯或上传住宅数据。
- 后续：自动空间分区与连续纹理的真实副本验证，再验长扫、覆盖、取消／后台／重开／确认保存、性能／容量、二维码和灯位／布局。iOS系统reduced等级限制仍在，不能把加大采集容量当作整屋精细化完成。
