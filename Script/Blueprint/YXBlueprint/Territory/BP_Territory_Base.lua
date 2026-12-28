---@class BP_Territory_Base_C:AActor
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field TerritoryID int32
---@field Level int32
---@field DisplayTables ULuaArrayHelper<BP_DisplayTable_Base_C>
---@field VisitorManager YX_VisitorManager_C
---@field RunningMachine BP_RunningMachine_Base_C
--Edit Below--
local BP_Territory_Base = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")

-- 领地 Actor（场景中预摆放）：代表一块可被某个玩家认领的领地。
-- 归属（OwnerKey：0 = 未认领，其余为玩家 Key）通过属性同步给客户端；
-- 客户端据此找到「自己的领地」，服务端据此判断能否鉴定。
-- 领地编号 TerritoryID（1~8）在编辑器里逐块配置，认领时按编号从小到大分配。
-- 范围：由蓝图上的碰撞盒子 Box 决定，可直接在地图中摆放调整（取盒子的水平 X/Y 足迹，忽略 Z 高度与盒子旋转）。

-- 归属玩家 Key（复制属性；0 = 未认领）
BP_Territory_Base.OwnerKey = 0

--- 初始化领地归属并关联游客管理器。
--- 执行端：双端可用
function BP_Territory_Base:ReceiveBeginPlay()
    BP_Territory_Base.SuperClass.ReceiveBeginPlay(self)
    if UGCObjectUtility.IsObjectValid(self.VisitorManager) then
        self.VisitorManager.Territory = self
    end
    if UGCGameSystem.IsServer() then
        self.OwnerKey = 0
    end
end

--- 清理展台索引和范围缓存。
--- 执行端：双端可用
function BP_Territory_Base:ReceiveEndPlay()
    self.DisplayTableList = nil
    self.DisplayTableSet = nil
    self.TerritoryBounds = nil
    BP_Territory_Base.SuperClass.ReceiveEndPlay(self)
end

--- 声明需要同步的领地属性。
--- 执行端：双端可用
---@return string 领地归属属性名 OwnerKey
function BP_Territory_Base:GetReplicatedProperties()
    return "OwnerKey"
end

--- 声明领地没有可由客户端调用的服务端接口。
--- 执行端：双端可用
function BP_Territory_Base:GetAvailableServerRPCs()
    return
end

-- ⭐ 归属 ⭐
-- 领地编号（1~8，由你在编辑器中逐块配置）；0 = 未配置
--- 读取场景配置的领地编号。
--- 执行端：双端可用
---@return number 领地编号，未配置时为 0
function BP_Territory_Base:GetTerritoryID()
    return tonumber(self.TerritoryID) or 0
end

-- 当前归属玩家 Key（0 = 未认领）
--- 读取当前领地主人的玩家标识。
--- 执行端：双端可用
---@return number 归属玩家 Key，0 表示未认领
function BP_Territory_Base:GetOwnerKey()
    return tonumber(self.OwnerKey) or 0
end

--- 判断领地是否尚未被认领。
--- 执行端：双端可用
---@return boolean 领地是否尚未被认领
function BP_Territory_Base:IsUnclaimed()
    return self:GetOwnerKey() == 0
end

--- 核对指定玩家是否拥有这块领地。
--- 执行端：双端可用
---@param PlayerKey number 玩家标识
---@return boolean 指定玩家是否拥有这块领地
function BP_Territory_Base:IsOwnedByKey(PlayerKey)
    local Owner = self:GetOwnerKey()
    return Owner ~= 0 and Owner == tonumber(PlayerKey)
end

-- 预摆展台按实例建立索引。引用未到齐时仅返回当前可用项，下次查询重试。
--- 按蓝图引用重建展台列表及归属索引。
--- 执行端：双端可用
---@return AActor[] 本次读取到的有效展台
---@return table<AActor,boolean> 以展台实例为键的归属集合
function BP_Territory_Base:RefreshDisplayTables()
    local List, Set = {}, {}
    local Tables = self.DisplayTables
    local Count = Tables and Tables:Num() or 0
    for I = 1, Count do
        local Stand = Tables:Get(I)
        if UE.IsValid(Stand) then
            List[#List + 1] = Stand
            Set[Stand] = true
        end
    end
    self.DisplayTableList = List
    self.DisplayTableSet = Count > 0 and #List == Count and Set or nil
    return List, Set
end

-- 返回只读共享列表，避免每轮交互重新读取蓝图数组和分配 Lua 表。
--- 获取当前领地配置的有效展台。
--- 执行端：双端可用
---@return AActor[] 只读列表，引用不完整时下次查询重试
function BP_Territory_Base:GetConfiguredDisplayTables()
    if not self.DisplayTableSet then
        self:RefreshDisplayTables()
    else
        for _, Stand in ipairs(self.DisplayTableList) do
            if not UE.IsValid(Stand) then
                self:RefreshDisplayTables()
                break
            end
        end
    end
    return self.DisplayTableList
end

--- 检查指定展台实例是否归属本领地。
--- 执行端：双端可用
---@param Stand AActor 领地展台实例
---@return boolean 指定展台实例是否归属本领地
function BP_Territory_Base:HasDisplayTable(Stand)
    if not UE.IsValid(Stand) then return false end
    if self.DisplayTableSet then return self.DisplayTableSet[Stand] == true end
    local _, Set = self:RefreshDisplayTables()
    return Set[Stand] == true
end

-- 归属同步回调（客户端）
--- 记录客户端收到的新领地归属。
--- 执行端：仅客户端
function BP_Territory_Base:OnRep_OwnerKey()
    if UGCGameSystem.IsServer() then return end
    ugcprint("[BP_Territory_Base] OnRep_OwnerKey " .. tostring(self.OwnerKey))
end

-- 认领（仅服务端）：未被认领时把归属设为该玩家 Key；已被认领则失败
--- 尝试将空闲领地及绑定机器分配给指定玩家。
--- 执行端：仅服务端
---@param PlayerKey number 玩家标识
---@return boolean 本次是否认领成功
function BP_Territory_Base:ClaimByKey(PlayerKey)
    if not UGCGameSystem.IsServer() then
        return false
    end

    PlayerKey = tonumber(PlayerKey)
    if not PlayerKey or PlayerKey <= 0 or PlayerKey % 1 ~= 0 then
        return false
    end

    if not self:IsUnclaimed() then
        return false
    end

    self.OwnerKey = PlayerKey
    if UE.IsValid(self.RunningMachine) then
        self.RunningMachine.MachineOwnerKey = self.OwnerKey
    end
    ugcprint("[BP_Territory_Base] 领地被认领 OwnerKey=" .. tostring(self.OwnerKey))

    return true
end

-- 释放归属（仅服务端）：回到未认领，可被重新分配
--- 清空归属并将跑步机恢复为初始状态。
--- 执行端：仅服务端
function BP_Territory_Base:Release()
    if not UGCGameSystem.IsServer() then
        return
    end

    self.OwnerKey = 0
    if UE.IsValid(self.RunningMachine) then
        self.RunningMachine:SetBeltRunning(false)
        self.RunningMachine:SetMachineLevel(StealXConfig.RunningMachine.InitialLevel)
        self.RunningMachine.MachineOwnerKey = 0
    end
end

-- ⭐ 范围判定 ⭐
-- 点是否在领地碰撞盒子Box的范围内。
-- 判定用盒子的「水平投影（X/Y 足迹）」：以盒子的世界位置为中心，半尺寸 = BoxExtent × 盒子缩放；
-- Z 高度不参与判定（领地视为地面区域，原始宝物落在脚下、玩家原点在胶囊中心都能稳定判定）；
-- 不处理盒子的旋转（领地按世界轴对齐）。不处理 Z 也能避免把盒子压扁（Z 缩放为 0）时判定失效。
-- 预摆领地首次查询时计算。运行时调整位置、缩放或尺寸后需主动刷新。
--- 重新计算领地在世界水平面上的边界。
--- 执行端：双端可用
---@return table|false 包含 MinX、MaxX、MinY、MaxY 的边界表，失败时返回 false
function BP_Territory_Base:RefreshTerritoryBounds()
    self.TerritoryBounds = nil
    local Box = self.Box
    if not UE.IsValid(Box) then
        return false
    end

    local BoxExtent = Box.BoxExtent
    if BoxExtent == nil or BoxExtent.X == nil or BoxExtent.Y == nil then
        return false
    end

    local BoxTransform = UGCActorComponentUtility.GetSceneComponentWorldTransform(Box)
    if BoxTransform == nil then
        return false
    end

    local BoxLoc, _, BoxScale = UGCMathUtility.BreakTransform(BoxTransform)
    if BoxLoc == nil or BoxLoc.X == nil or BoxLoc.Y == nil then
        return false
    end

    -- 盒子缩放（组件/actor 缩放都体现在这里）；取不到时按 1 处理
    local SX, SY = 1, 1
    if BoxScale ~= nil and BoxScale.X ~= nil and BoxScale.Y ~= nil then
        SX = math.abs(BoxScale.X)
        SY = math.abs(BoxScale.Y)
    end

    local HalfX = math.abs(BoxExtent.X) * SX
    local HalfY = math.abs(BoxExtent.Y) * SY
    self.TerritoryBounds = {
        MinX = BoxLoc.X - HalfX, MaxX = BoxLoc.X + HalfX,
        MinY = BoxLoc.Y - HalfY, MaxY = BoxLoc.Y + HalfY,
    }
    return self.TerritoryBounds
end

--- 判断坐标是否位于领地水平边界内，忽略高度。
--- 执行端：双端可用
---@param Location FVector 目标世界坐标（厘米）
---@return boolean 水平坐标是否在范围内，含边界
function BP_Territory_Base:IsPointInside(Location)
    if not Location or Location.X == nil or Location.Y == nil then return false end
    local Bounds = self.TerritoryBounds or self:RefreshTerritoryBounds()
    if not Bounds then return false end
    return Location.X >= Bounds.MinX and Location.X <= Bounds.MaxX
        and Location.Y >= Bounds.MinY and Location.Y <= Bounds.MaxY
end

-- [Editor Generated Lua] function define Begin:
--- 标记领地蓝图初始化已执行。
--- 执行端：双端可用
function BP_Territory_Base:LuaInit()
	if self.bInitDoOnce then
		return;
	end
	self.bInitDoOnce = true;
	-- [Editor Generated Lua] BindingProperty Begin:
	-- [Editor Generated Lua] BindingProperty End;
	
	-- [Editor Generated Lua] BindingEvent Begin:
	-- [Editor Generated Lua] BindingEvent End;
end

-- [Editor Generated Lua] function define End;

return BP_Territory_Base
