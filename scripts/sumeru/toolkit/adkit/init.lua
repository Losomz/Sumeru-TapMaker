-- 业务通过 ShowRewardVideo 结算激励视频，ErrorDialog 为异常提供单次反馈按钮。Show 是策略的原始播放接口。
-- 免广与次数规则、广告奖励统一入口按路径单独引用：sumeru.toolkit.adkit.AdFree、sumeru.toolkit.adkit.AdReward。
return require("sumeru.toolkit.adkit.AdKit")
