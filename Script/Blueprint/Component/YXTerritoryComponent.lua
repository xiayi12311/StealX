---@class YXTerritoryComponent_C:ActorComponent
--Edit Below--
-- 领地系统组件（挂在 PlayerController 上）：为玩家认领场景中预摆放的一块领地。
-- 服务端：认领规则为「取编号(TerritoryID)最小的空闲领地」——玩家按进入顺序依次拿到 1、2、3…；
--         玩家中途退出会释放自己的领地（编号回到空闲池），之后进游戏的玩家会接管该编号的领地；
--         已在游戏中的玩家编号不受影响。玩家离开时释放领地。
-- 客户端：依据领地同步过来的 OwnerKey 找到「自己的领地」，在屏幕上打印自己的 TerritoryID 与是否处于领地中。
-- 领地范围判定由领地 Actor（BP_Territory_Base）按碰撞盒子提供。
local YXTerritoryComponent = {}

-- 领地蓝图类路径（运行时用于查找场景中的领地；改领地蓝图位置时同步改这里）
YXTerritoryComponent.TerritoryClassPath = 'Asset/Blueprint/YXBlueprint/Territory/BP_Territory_Base.BP_Territory_Base_C'

-- 认领重试间隔（秒）与最大次数：等场景领地 Actor 就绪，直到认领成功或达到上限
YXTerritoryComponent.ClaimRetryInterval = 1.0
local DefaultMaxClaimAttempts = 10
YXTerritoryComponent.MaxClaimAttempts = DefaultMaxClaimAttempts  -- 每位玩家自动认领的总尝试次数（次，正整数），含首次。成功或达到上限后停止。

-- 屏幕打印（仅客户端、仅本机玩家）的刷新间隔与显示持续时间（秒）
YXTerritoryComponent.ScreenPrintInterval = 0.2
YXTerritoryComponent.ScreenPrintDuration = 0.5  -- 每条领地调试信息的显示时长（秒）。建议不短于刷新间隔，避免闪烁。

-- 屏幕打印颜色（白色）
YXTerritoryComponent.ScreenPrintColor = { A = 1, B = 1, G = 1, R = 1 }

--- 启动服务端认领重试或本机领地调试显示。
--- 执行端：双端可用
function YXTerritoryComponent:ReceiveBeginPlay()
    YXTerritoryComponent.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        self.MyTerritory = nil
        self.ClaimAttempts = 0
        -- 循环定时器：尝试认领领地，成功或达到上限后自行停止（不使用 Tick）
        self.ClaimTimerHandle = UGCTimerUtility.CreateLuaTimer(self.ClaimRetryInterval, function()
            if UE.IsValid(self) then self:OnClaimTick() end
        end, true)
    else
        -- 循环定时器：定期在屏幕上打印「是否处于自己的领地中」（不使用 Tick）
        self.PrintTimerHandle = UGCTimerUtility.CreateLuaTimer(self.ScreenPrintInterval, function()
            if UE.IsValid(self) then self:UpdateTerritoryScreenPrint() end
        end, true)
    end
end

--- 停止领地定时器并释放本玩家的领地。
--- 执行端：双端可用
function YXTerritoryComponent:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        self:StopClaimTimer()
        self:ReleaseTerritory()
    else
        self:StopPrintTimer()
    end
    self.CachedTerritory = nil
    YXTerritoryComponent.SuperClass.ReceiveEndPlay(self)
end

-- ⭐ 归属（服务端） ⭐
-- 取本组件所属 PlayerController 对应的玩家 Key（无效返回 -1）
--- 读取组件所属玩家的标识。
--- 执行端：双端可用
---@return number 玩家 Key，无效时可能为负数
function YXTerritoryComponent:GetOwnerPlayerKey()
    return UGCGameSystem.GetPlayerKeyByPlayerController(self:GetOwner())
end

-- 取本玩家的领地（仅服务端有意义；可能为 nil）
--- 读取服务端已分配的领地。
--- 执行端：仅服务端
---@return BP_Territory_Base_C|nil 当前有效领地，未分配时为空
function YXTerritoryComponent:GetMyTerritory()
    if self.MyTerritory ~= nil and UGCObjectUtility.IsObjectValid(self.MyTerritory) then
        return self.MyTerritory
    end
    return nil
end

-- 归属以当前领地的直接引用为准，未绑定时不分配机器。
--- 核对归属后获取领地绑定的跑步机。
--- 执行端：仅服务端
---@return BP_RunningMachine_Base_C|nil 归属有效且已绑定的机器
function YXTerritoryComponent:GetOwnedRunningMachine()
    if not UGCGameSystem.IsServer() then return nil end
    local Territory = self:GetMyTerritory()
    if not Territory or not Territory:IsOwnedByKey(self:GetOwnerPlayerKey()) then return nil end
    if UE.IsValid(Territory.RunningMachine) then return Territory.RunningMachine end
    return nil
end

-- 指定位置是否在本玩家的领地范围内（仅服务端用于鉴定判定）
--- 检查世界坐标是否位于本玩家领地内。
--- 执行端：仅服务端
---@param Location FVector 目标世界坐标（厘米）
---@return boolean 世界坐标是否位于本玩家领地内
function YXTerritoryComponent:IsPositionInMyTerritory(Location)
    local Territory = self:GetMyTerritory()
    if Territory == nil then
        return false
    end

    return Territory:IsPointInside(Location)
end

-- ⭐ 领地查询（客户端&服务端） ⭐
-- 直接向场景查询所有领地 Actor（不依赖约定制的注册表）
--- 查询当前场景的领地实例。
--- 执行端：双端可用
---@return BP_Territory_Base_C[]|nil 领地列表，加载类失败时为空
function YXTerritoryComponent:GetTerritoryList()
    local TerritoryClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.TerritoryClassPath))
    if TerritoryClass == nil then
        ugcprint("[YXTerritoryComponent] 加载领地类失败: " .. self.TerritoryClassPath)
        return nil
    end

    return UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), TerritoryClass)
end

-- 找到归属为指定玩家的领地（客户端依据同步过来的 OwnerKey 查找）
--- 按归属查找领地并复用有效缓存。
--- 执行端：双端可用
---@param PlayerKey number 玩家标识
---@return BP_Territory_Base_C|nil 指定玩家的领地，未找到时为空
function YXTerritoryComponent:FindTerritoryByOwnerKey(PlayerKey)
    PlayerKey = tonumber(PlayerKey)
    if not PlayerKey or PlayerKey <= 0 then return nil end

    -- 归属可能因释放、重连而改变，每次命中时仍以同步值为准。
    local Cached = self.CachedTerritory
    if UE.IsValid(Cached) and Cached:IsOwnedByKey(PlayerKey) then return Cached end
    self.CachedTerritory = nil

    local TerritoryList = self:GetTerritoryList()
    if TerritoryList == nil then
        return nil
    end

    for _, Territory in ipairs(TerritoryList) do
        if UGCObjectUtility.IsObjectValid(Territory) and Territory:IsOwnedByKey(PlayerKey) then
            self.CachedTerritory = Territory
            return Territory
        end
    end

    return nil
end

-- 指定玩家当前是否处于自己的领地范围内（客户端&服务端都可用，按碰撞盒子判定）
--- 检查指定位置是否在该玩家自己的领地内。
--- 执行端：双端可用
---@param PlayerKey number 玩家标识
---@param Location FVector 目标世界坐标（厘米）
---@return boolean 指定位置是否在该玩家自己的领地内
function YXTerritoryComponent:IsPlayerInOwnTerritory(PlayerKey, Location)
    local Territory = self:FindTerritoryByOwnerKey(PlayerKey)
    if Territory == nil then
        return false
    end

    return Territory:IsPointInside(Location)
end

-- 本组件是否属于本机玩家（比较本地 PC 与本组件所属 PC）
--- 检查组件是否属于本机玩家。
--- 执行端：仅客户端
---@return boolean 组件是否属于本机玩家
function YXTerritoryComponent:IsLocalPlayerComponent()
    if UGCGameSystem.IsServer() then return false end
    local LocalController = UGCGameSystem.GetLocalPlayerController()
    if LocalController == nil then
        return false
    end

    return self:GetOwner() == LocalController
end

-- ⭐ 认领/释放（仅服务端） ⭐
-- 认领一块空闲领地（仅服务端）：取编号(TerritoryID)最小、且未被认领的领地（编号需 >= 1）
-- 这样玩家按进入顺序拿到 1、2、3…；有人退出空出的编号会被之后进来的玩家接管
--- 认领编号最小的空闲领地并恢复玩家设施与鉴定记录。
--- 执行端：仅服务端
function YXTerritoryComponent:ClaimTerritory()
    if not UGCGameSystem.IsServer() then
        return
    end

    if self:GetMyTerritory() ~= nil then
        return
    end

    self.MyTerritory = nil

    local PlayerKey = tonumber(self:GetOwnerPlayerKey())
    if not PlayerKey or PlayerKey <= 0 then
        ugcprint("[YXTerritoryComponent] 认领领地失败：取不到玩家 Key")
        return
    end

    local TerritoryList = self:GetTerritoryList()
    if TerritoryList == nil or #TerritoryList == 0 then
        ugcprint("[YXTerritoryComponent] 场景中没有领地 Actor")
        return
    end

    -- 找出编号最小、且未被认领的领地
    local Best, BestID = nil, nil
    for _, Territory in ipairs(TerritoryList) do
        if UGCObjectUtility.IsObjectValid(Territory) and Territory:IsUnclaimed() then
            local ID = Territory:GetTerritoryID()
            if ID >= 1 and (BestID == nil or ID < BestID) then
                Best, BestID = Territory, ID
            end
        end
    end

    if Best == nil then
        ugcprint("[YXTerritoryComponent] 没有空闲领地可分配（检查领地 TerritoryID 是否配置为 1~8）")
        return
    end

    if Best:ClaimByKey(PlayerKey) then
        self.MyTerritory = Best
        local PC = self:GetOwner()
        local State = UGCGameSystem.GetPlayerStateByPlayerController(PC)
        if UE.IsValid(State) then
            self:RestoreTerritory(State)
            State:RefreshRunningMachineLevel()
        end
        ugcprint("[YXTerritoryComponent] 玩家 " .. tostring(PlayerKey) .. " 认领领地成功 TerritoryID=" .. tostring(BestID))
    end
end

-- 认领、读档两条入口汇合。先应用领地布局，再恢复鉴定和展品。
function YXTerritoryComponent:RestoreTerritory(State)
    if not UGCGameSystem.IsServer() then return end
    local Territory = self:GetMyTerritory()
    local Key = self:GetOwnerPlayerKey()
    if not Territory or not Territory:IsOwnedByKey(Key) or not UE.IsValid(State) or not State.TerritoryLevel
        or UGCGameSystem.GetPlayerKeyByPlayerState(State) ~= Key then return end
    local bLayoutReady = Territory:ApplyLayout(State.TerritoryLevel)
    local PC = self:GetOwner()
    if UE.IsValid(PC.YXOriginalTreasureComponent) then
        PC.YXOriginalTreasureComponent:RestoreAppraisalArchive(State, bLayoutReady)
    end
end

-- 释放领地（仅服务端）：玩家离开时把领地放回空闲池
--- 解除玩家与领地的关联并重置领地设施。
--- 执行端：仅服务端
function YXTerritoryComponent:ReleaseTerritory()
    if not UGCGameSystem.IsServer() then return end
    local Territory = self.MyTerritory
    self.MyTerritory = nil
    if Territory ~= nil and UGCObjectUtility.IsObjectValid(Territory) then
        Territory:Release()
    end
end

-- ⭐ 认领重试 ⭐
--- 执行一次认领尝试并检查停止条件。
--- 执行端：仅服务端
function YXTerritoryComponent:OnClaimTick()
    if self:GetMyTerritory() ~= nil then
        self:StopClaimTimer()
        return
    end
    
    self.ClaimAttempts = (self.ClaimAttempts or 0) + 1
    self:ClaimTerritory()
    if self:GetMyTerritory() ~= nil then
        self:StopClaimTimer()
    elseif self.ClaimAttempts >= (tonumber(self.MaxClaimAttempts) or DefaultMaxClaimAttempts) then
        self:StopClaimTimer()
        ugcprint("[YXTerritoryComponent] 多次尝试后仍未分配到领地")
    end
end

--- 清除认领重试定时器。
--- 执行端：仅服务端
function YXTerritoryComponent:StopClaimTimer()
    if self.ClaimTimerHandle ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ClaimTimerHandle)
        self.ClaimTimerHandle = nil
    end
end

-- ⭐ 屏幕打印（仅客户端、仅本机玩家） ⭐
-- 打印本机玩家自己的领地编号(TerritoryID)，以及当前是否处于该领地范围内
--- 显示本机领地编号和当前位置判定结果。
--- 执行端：仅客户端
function YXTerritoryComponent:UpdateTerritoryScreenPrint()
    if UGCGameSystem.IsServer() then
        return
    end

    if not self:IsLocalPlayerComponent() then
        return
    end

    -- PrintToScreen 每调用一次就是「新增一行」并保持 Duration 秒；
    -- 按固定间隔重复调用会把这些行叠在一起（显示成多行）。
    -- 因此先清掉上一轮遗留的屏幕打印，再打印当轮，保证屏幕上始终只有一行。
    UGCDebugSystem.FlushOnScreenDebugMessages()

    local MyKey = UGCGameSystem.GetLocalPlayerKey()
    local MyTerritory = self:FindTerritoryByOwnerKey(MyKey)
    if MyTerritory == nil then
        UGCDebugSystem.PrintToScreen("领地ID：无（尚未分配到领地）", self.ScreenPrintColor, self.ScreenPrintDuration)
        return
    end

    local MyID = MyTerritory:GetTerritoryID()
    local Prefix = "领地ID：" .. tostring(MyID) .. "  等级：" .. tostring(MyTerritory.LayoutLevel)
        .. "  展台：" .. #MyTerritory:GetConfiguredDisplayTables() .. "   "
    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    local bInTerritory = false
    if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
        bInTerritory = MyTerritory:IsPointInside(UGCActorComponentUtility.GetActorLocation(Pawn))
    end

    if bInTerritory then
        UGCDebugSystem.PrintToScreen(Prefix .. "处于自己的领地中", self.ScreenPrintColor, self.ScreenPrintDuration)
    else
        UGCDebugSystem.PrintToScreen(Prefix .. "不在自己的领地中", self.ScreenPrintColor, self.ScreenPrintDuration)
    end
end

--- 停止刷新领地调试信息。
--- 执行端：仅客户端
function YXTerritoryComponent:StopPrintTimer()
    if self.PrintTimerHandle ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.PrintTimerHandle)
        self.PrintTimerHandle = nil
    end
end

return YXTerritoryComponent
