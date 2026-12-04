-- 等距世界 toolkit 公开入口：投影、遮挡、摆放、点选、镜头。纯 Lua 数学，不碰引擎、UI 和具体游戏。
-- 物体只交方块 + 图（预制体）和位置，规则全在这里；项目启动时 Proj.Set 一次投影。用法见 README。
return {
    Proj = require("sumeru.toolkit.isokit.Proj"),
    Grid = require("sumeru.toolkit.isokit.Grid"),
    Orient = require("sumeru.toolkit.isokit.Orient"),
    Occlusion = require("sumeru.toolkit.isokit.Occlusion"),
    Space = require("sumeru.toolkit.isokit.Space"),
    Place = require("sumeru.toolkit.isokit.Place"),
    Arrange = require("sumeru.toolkit.isokit.Arrange"),
    Sprite = require("sumeru.toolkit.isokit.Sprite"),
    Camera = require("sumeru.toolkit.isokit.Camera"),
}
