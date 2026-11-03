# 原生分区裁切研究与失败结论

- 本批真实接缝验收未通过，普通iOS／Catalyst及Release不运行分区；只有DEBUG显式--native-tiles-experiment进入研究路径。原完整模型＋机位请求仍是正常流程，用户房间未变。
- tests-final5.log：61项定向检查，0失败／跳过；分区13、区域12、原生8、启动7、流式归档8、恢复7、实体6。源码／配置／工程332文件冻结；双端最终构建ios-final3.log、mac-final3.log和严格签名通过。
- 住宅资料仅在work/v13-native-tiles。16张真实原生HEIC并行试验600秒取消及错误6；20张旧便携JPEG串行中线288.01秒、45,948面，自适应切面198.25秒、44,164面，两者均被实际seam检查拒绝。不能将面数增加或合成回归通过当作真实画质通过。
- 可选真实验收复现：设置HOMESCENE_NATIVE_TILE_FIXTURE为私有sequential或adaptive目录，再以xcrun xctest选择NativeAreaRuntimeFixtureTests/testActualNativeCropsShareCoordinatesAndPreserveTextures。当前两个案例预期仍不合格；没有配置住宅资料时该可选用例明确跳过，未算入61项。保留失败日志用于后续方案比较。
- 独立seam-diagnostic.swift使用0.2毫米裁切线邻域，得到最近边界距离；包含缺失段，非实物尺寸精度。中线最大385.49毫米，自适应242.67毫米。它比生产1毫米邻域更窄，但两者均未改变5毫米采用门槛。
- iPhone同Bundle先备份、安装、普通启动、再备份，106文件／320,180,319字节及SHA一致，与上批106文件也完全相同；Mac正式42文件不变。没有手机扫描命令、用户房间替换、实灯写入、旧备份恢复或住宅云上传。
- 后续保留单一连续几何，只分区增强纹理；先验原顶点／拓扑不变、原图／UV／材质与缺失回退，再评估实际清晰度及iPhone资源。该新方案尚未实现或通过，不提前宣称完成。
