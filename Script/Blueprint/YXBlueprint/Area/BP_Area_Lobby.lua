---@class BP_Area_Lobby_C:BP_Area_Base_C
--Edit Below--
-- 大厅区域（BP_Area_Base 的子类）：只做位置判断，不要门卫与蛋点位。
-- 框架不会自动继承父类 Lua 方法，必须显式 require + 元表
local Base = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
---@type BP_Area_Lobby_C
local BP_Area_Lobby = setmetatable({}, { __index = Base })
BP_Area_Lobby.__index = BP_Area_Lobby

-- ⭐ 生命周期 ⭐
function BP_Area_Lobby:ReceiveBeginPlay()
    BP_Area_Lobby.SuperClass.ReceiveBeginPlay(self)
end

function BP_Area_Lobby:ReceiveEndPlay()
    BP_Area_Lobby.SuperClass.ReceiveEndPlay(self)
end

return BP_Area_Lobby
