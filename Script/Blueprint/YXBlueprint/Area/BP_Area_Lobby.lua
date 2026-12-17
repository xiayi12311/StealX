---@class BP_Area_Lobby_C:BP_Area_Base_C
--Edit Below--
-- 大厅区域（BP_Area_Base 的子类）：只做位置判断与进入提示，不要门卫与原始宝物点位。
-- 手上有原始宝物进入大厅 → 客户端本地弹一条提示（纯表现，不走 RPC）。
-- 框架不会自动继承父类 Lua 方法，必须显式 require + 元表
local Base = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
---@type BP_Area_Lobby_C
local BP_Area_Lobby = setmetatable({}, { __index = Base })
BP_Area_Lobby.__index = BP_Area_Lobby

-- 手上有原始宝物进入大厅时的提示文案
BP_Area_Lobby.HoldingOriginalEggTip = "偷取成功"

-- 提示去重窗口（秒）：同一个 Pawn 的多个碰撞组件会各发一次 BeginOverlap，窗口内只弹一次
BP_Area_Lobby.TipDedupInterval = 1

-- ⭐ 生命周期 ⭐
function BP_Area_Lobby:ReceiveBeginPlay()
    BP_Area_Lobby.SuperClass.ReceiveBeginPlay(self)
end

function BP_Area_Lobby:ReceiveEndPlay()
    BP_Area_Lobby.SuperClass.ReceiveEndPlay(self)
end

-- ⭐ 进入提示 ⭐
--- 玩家进入大厅：手上有原始宝物就给他弹一条提示
--- 执行端：仅客户端（服务端这一侧大厅 Actor 的 Box 未绑定，收不到重叠事件；且本机弹不需要 RPC）
--- 说明：基类已在客户端把事件过滤到「本机玩家」，这里只处理本地玩家自己
---@param PlayerKey number 进入大厅的玩家 Key
function BP_Area_Lobby:OnPlayerEnter(PlayerKey)
    if UGCGameSystem.IsServer() then
        return
    end

    local PC = UGCGameSystem.GetLocalPlayerController()
    if PC == nil then
        return
    end

    if not self:IsPlayerHoldingOriginalEgg(PC) then
        return
    end

    if not self:PassTipInterval(PlayerKey) then
        return
    end

    local WidgetMgr = PC.YXWidgetMangerComponent
    if WidgetMgr == nil or not UGCObjectUtility.IsObjectValid(WidgetMgr) then
        return
    end

    WidgetMgr:ShowTipsUI(BP_Area_Lobby.HoldingOriginalEggTip)
end

--- 指定玩家的 PC 上，当前是否手上拿着原始宝物（唯一真相是原始宝物同步过来的 HolderKey）
--- 执行端：仅客户端（只对传进来的本机 PC 判定）
---@param PC UGCPlayerController 玩家控制器
---@return boolean 拿着原始宝物为 true
function BP_Area_Lobby:IsPlayerHoldingOriginalEgg(PC)
    local OriginalEggComponent = PC.YXEggComponent
    if OriginalEggComponent == nil or not UGCObjectUtility.IsObjectValid(OriginalEggComponent) then
        return false
    end

    return OriginalEggComponent:FindMyHeldOriginalEgg() ~= nil
end

--- 同一玩家在去重窗口内只放行一次（一个 Pawn 的多个碰撞组件会各发一次进入事件）
--- 执行端：仅客户端
---@param PlayerKey number 玩家 Key
---@return boolean 可以弹提示为 true
function BP_Area_Lobby:PassTipInterval(PlayerKey)
    local Now = tonumber(UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState()))
    if Now == nil then
        return true
    end

    self.TipTimeByKey = self.TipTimeByKey or {}
    local Last = tonumber(self.TipTimeByKey[PlayerKey])
    local Interval = tonumber(BP_Area_Lobby.TipDedupInterval) or 1
    if Last ~= nil and Now - Last < Interval then
        return false
    end

    self.TipTimeByKey[PlayerKey] = Now
    return true
end

return BP_Area_Lobby
