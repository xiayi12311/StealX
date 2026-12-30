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
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local Delegate = require("common.Delegate")
local Actors = UGCActorComponentUtility
local DisplayClassPath = "Asset/Blueprint/YXBlueprint/DisplayTable/BP_DisplayTable_Base.BP_DisplayTable_Base_C"
BP_Territory_Base.LayoutLevel = 1
BP_Territory_Base.LayoutHostID = 0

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
    if self.bLayoutOnly then return end
    self.LayoutChangedDelegate = Delegate.New()
    if UGCGameSystem.IsServer() then
        self.OwnerKey = 0
        self:ApplyLayout(self.LayoutLevel)
    else
        self:OnRep_LayoutLevel()
        if UGCObjectUtility.IsObjectValid(self.VisitorManager) then
            self.VisitorManager:BindTerritory(self)
        end
    end
end

--- 清理展台索引和范围缓存。
--- 执行端：双端可用
function BP_Territory_Base:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then
        if UGCObjectUtility.IsObjectValid(self.VisitorManager) and self.VisitorManager.Territory == self then
            self.VisitorManager:BindTerritory(nil)
        end
        self:ClearUpgradeSign()
    end
    if self.LayoutRetry then
        UGCTimerUtility.RemoveLuaTimer(self.LayoutRetry)
        self.LayoutRetry = nil
    end
    if UGCGameSystem.IsServer() and UE.IsValid(self.LayoutActor) then Actors.DestroyActor(self.LayoutActor) end
    self.LayoutActor, self.SceneSlots, self.LayoutChangedDelegate = nil, nil, nil
    self.DisplayTableList = nil
    self.DisplayTableSet = nil
    self.TerritoryBounds = nil
    BP_Territory_Base.SuperClass.ReceiveEndPlay(self)
end

--- 领地主体同步玩家归属和当前布局等级。
function BP_Territory_Base:GetReplicatedProperties()
    return "OwnerKey", "LayoutLevel"
end

--- 独立布局只同步所属领地编号。
function BP_Territory_Base:GetLayoutReplicatedProperties()
    return "LayoutHostID"
end

--- 将同步入口直接注册到子类表上，避免引擎枚举时依赖元表查找。
function BP_Territory_Base.InitTerritoryClass(Class)
    Class.GetReplicatedProperties = Class.bLayoutOnly and BP_Territory_Base.GetLayoutReplicatedProperties
        or BP_Territory_Base.GetReplicatedProperties
    for _, Field in ipairs({Class:GetReplicatedProperties()}) do
        local Callback = "OnRep_" .. Field
        Class[Field] = BP_Territory_Base[Field]
        Class[Callback] = BP_Territory_Base[Callback]
    end
end

function BP_Territory_Base.InitLayoutClass(Class)
    Class.bLayoutOnly = true
    BP_Territory_Base.InitTerritoryClass(Class)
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
    return not self.bLayoutOnly and self:GetOwnerKey() == 0
end

--- 核对指定玩家是否拥有这块领地。
--- 执行端：双端可用
---@param PlayerKey number 玩家标识
---@return boolean 指定玩家是否拥有这块领地
function BP_Territory_Base:IsOwnedByKey(PlayerKey)
    local Owner = self:GetOwnerKey()
    return Owner ~= 0 and Owner == tonumber(PlayerKey)
end

-- 只接收本领地的展台子组件生成的实例。模板是编辑器数据，运行时从直接附着关系取实例。
-- 组件和 Actor 创建顺序不固定，全部到齐后再一次性写入蓝图数组。
function BP_Territory_Base:SyncChildDisplayTables()
    local ComponentClass = UGCObjectUtility.FindClass("ChildActorComponent")
    if not UE.IsValid(ComponentClass) then return false, "找不到子 Actor 组件类" end
    local Components = Actors.GetComponentsByClass(self, ComponentClass) or {}
    if #Components == 0 then return true end
    local DisplayClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(DisplayClassPath))
    if not UE.IsValid(DisplayClass) then return false, "展台类加载失败" end
    local Expected, Count = {}, 0
    for _, Component in ipairs(Components) do
        if UE.IsValid(Component) and UGCObjectUtility.ClassIsChildOf(Component.ChildActorClass, DisplayClass) then
            Expected[Component] = true
            Count = Count + 1
        end
    end
    if Count == 0 then return true end

    local Children, Found = {}, 0
    for _, Stand in ipairs(Actors.GetAttachedActors(self, false) or {}) do
        if UE.IsValid(Stand) and UGCObjectUtility.IsA(Stand, DisplayClass) then
            local Parent = Stand:GetParentComponent()
            if Expected[Parent] then
                local ID = tonumber(Stand.TableID)
                if not ID or ID < 1 or ID > Count or ID % 1 ~= 0 or Children[ID] then
                    return false, "子展台 TableID 必须从 1 连续且不重复，当前值 " .. tostring(ID)
                end
                Children[ID] = Stand
                Found = Found + 1
            end
        end
    end
    if Found ~= Count or not self.DisplayTables then
        return false, "等待展台子 Actor " .. Found .. "/" .. Count, true
    end
    self.DisplayTables:Empty()
    for _, Stand in ipairs(Children) do
        -- 动态生成的子展台没有独立的网络附着引用，改用可复制的布局根节点。
        if self.bLayoutOnly then Stand.DisplayAnchor = self end
        self.DisplayTables:Add(Stand)
    end
    self.ChildDisplayCount = Count
    return true
end

-- 子展台使用模板编号，只有未迁移的预摆展台才使用旧地图编号。
function BP_Territory_Base:CaptureSceneSlots()
    if self.SceneSlots then return self.SceneSlots end
    local bReady, Reason, bWaiting = self:SyncChildDisplayTables()
    if not bReady then return nil, Reason, bWaiting end
    local Tables = self.DisplayTables
    local Slots, Seen = {}, {}
    for I = 1, Tables and Tables:Num() or 0 do
        local Stand = Tables:Get(I)
        if not UE.IsValid(Stand) or Seen[Stand] then return end
        local ID = tonumber(Stand.TableID) or 0
        if ID == 0 and not self.ChildDisplayCount then ID = StealXConfig.TerritorySceneSlotIDs[I] or I end
        if Slots[ID] or ID < 1 or ID % 1 ~= 0 then return end
        local Pos, Rot = Actors.GetActorLocation(Stand), Actors.GetActorRotation(Stand)
        if not Pos or not Rot then return end
        Seen[Stand] = true
        Slots[ID] = { Stand = Stand, Pos = Pos, Rot = Rot }
    end
    -- 未配置原始展台的领地也要保留空快照，否则切回一级会误用升级布局的数组。
    self.SceneSlots = Slots
    return Slots
end

-- 布局是服务端生成的复制 Actor。等级与布局的复制顺序不固定，客户端只绑定同一领地的实例。
function BP_Territory_Base:OnRep_LayoutHostID()
    if UGCGameSystem.IsServer() then return end
    if self.LayoutHostID <= 0 then return end
    local Host = self:GetOwner()
    if UE.IsValid(Host) and Host.GetTerritoryID and Host:GetTerritoryID() == self.LayoutHostID then
        Host:OnRep_LayoutLevel()
    end
end

function BP_Territory_Base:ResolveLayoutActor(Path)
    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(Path))
    if not UE.IsValid(Class) then return nil, "领地布局类加载失败" end
    if UGCGameSystem.IsServer() then
        local Actor = Actors.SpawnActor(self, Class, Actors.GetActorLocation(self),
            Actors.GetActorRotation(self), Vector.New(1, 1, 1), self)
        if UE.IsValid(Actor) then return Actor end
        return nil, "领地布局生成失败"
    end
    for _, Actor in ipairs(Actors.GetAllActorsOfClass(self, Class) or {}) do
        if UE.IsValid(Actor) and Actor.LayoutHostID == self:GetTerritoryID() then return Actor end
    end
    return nil, "等待领地布局同步", true
end

function BP_Territory_Base:PrepareLayout(Level)
    local Row = GameData.GetTerritoryConfig(Level)
    if not Row or type(Row.Capacity) ~= "number" or Row.Capacity < 1 or Row.Capacity % 1 ~= 0 then
        return nil, "领地容量配置异常"
    end
    local Original, Reason, bWaiting = self:CaptureSceneSlots()
    if not Original then return nil, Reason or "原领地展台编号异常", bWaiting end
    local Plan = { Level = Level, List = {}, Set = {}, Transfers = {} }
    local Slots, Box, Capacity = Original, self.Box, Row.Capacity
    if Level > 1 then
        if not Row.LayoutClass or Row.LayoutClass == "" then return nil, "领地布局尚未开放" end
        local Actor, Error, bPending = self:ResolveLayoutActor(Row.LayoutClass)
        if not Actor then return nil, Error, bPending end
        Plan.Actor, Box = Actor, Actor.Box
        if not Actor.bLayoutOnly then
            self:DiscardLayout(Plan)
            return nil, "配置的蓝图不是独立领地布局"
        end
        Slots, Reason, bWaiting = Actor:CaptureSceneSlots()
        if not Slots or Actor.ChildDisplayCount ~= Capacity then
            self:DiscardLayout(Plan)
            return nil, Reason or "子展台数量与领地表不符", bWaiting
        end
    elseif not next(Original) then
        Capacity = 0
    elseif self.ChildDisplayCount then
        Capacity = math.min(Capacity, self.ChildDisplayCount)
    end
    Plan.Bounds = self:ReadLayoutBounds(Box)
    if not Plan.Bounds then
        self:DiscardLayout(Plan)
        return nil, "领地布局 Box 无效"
    end
    for ID = 1, Capacity do
        local Slot = Slots[ID]
        if not Slot or not UE.IsValid(Slot.Stand) then
            self:DiscardLayout(Plan)
            return nil, "领地缺少 " .. ID .. " 号展台"
        end
        if Plan.Actor and not self:IsPointInside(Slot.Pos, Plan.Bounds) then
            self:DiscardLayout(Plan)
            return nil, "展台超出领地范围 " .. ID
        end
        Plan.List[ID], Plan.Set[Slot.Stand] = Slot.Stand, true
    end
    return Plan
end

-- 重新对齐目标台面，不重启展品收益计时。
function BP_Territory_Base:TransferDisplays(Plan)
    if not UGCGameSystem.IsServer() then return false end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(self:GetOwnerKey())
    local Displays = UE.IsValid(PC) and PC.YX_DisplayTableComponent or nil
    for _, Old in ipairs(self:GetConfiguredDisplayTables()) do
        if not UE.IsValid(Old) then return false end
        local Treasure = Old.DisplayedTreasure
        if UE.IsValid(Treasure) then
            local New = Plan.List[GameData.GetDisplayTableID(Old)]
            if not UE.IsValid(New) or UE.IsValid(New.DisplayedTreasure) or not Treasure:IsPlaced()
                or Treasure.DisplayTable ~= Old or Treasure:GetAttachParentActor() ~= (Old.DisplayAnchor or Old)
                or not UE.IsValid(Displays) then return false end
            local Name = GameData.GetDisplayName(New)
            if not Name or Name == "" then return false end
            local Previous = Treasure:AlignToDisplay(New, Displays:GetDisplayLocation(New))
            if not Previous then return false end
            table.insert(Plan.Transfers, { Old = Old, New = New, Treasure = Treasure, Name = Name, Previous = Previous })
        end
    end
    return true
end

function BP_Territory_Base:DiscardLayout(Plan)
    if not UGCGameSystem.IsServer() then return end
    for _, Move in ipairs(Plan.Transfers) do
        Move.Treasure:RestoreDisplayTransform(Move.Previous)
    end
    if UE.IsValid(Plan.Actor) then Actors.DestroyActor(Plan.Actor) end
end

function BP_Territory_Base:CommitLayout(Plan)
    local Previous = self.LayoutActor
    self.LayoutActor, self.TerritoryBounds = Plan.Actor, Plan.Bounds
    self.DisplayTableList, self.DisplayTableSet = Plan.List, Plan.Set
    self.Level = Plan.Level
    if UGCGameSystem.IsServer() then
        for _, Move in ipairs(Plan.Transfers) do
            Move.Old.DisplayedTreasure, Move.New.DisplayedTreasure = nil, Move.Treasure
            Move.Treasure.DisplayTable, Move.Treasure.DisplayTableName = Move.New, Move.Name
        end
        if Plan.Actor then Plan.Actor.LayoutHostID = self:GetTerritoryID() end
        self.LayoutLevel = Plan.Level
    end
    -- 主体和原始鉴定坐标系始终保留，仅收起原地台与展台。
    local Floor = self.StaticMesh
    if UE.IsValid(Floor) then
        if not self.FloorCollision then self.FloorCollision = Floor:GetCollisionEnabled() end
        Floor:SetHiddenInGame(Plan.Actor ~= nil, false)
        Floor:SetCollisionEnabled(Plan.Actor and 0 or self.FloorCollision)
    end
    for ID, Slot in pairs(self.SceneSlots) do
        local Stand = Slot.Stand
        if UE.IsValid(Stand) then
            local bLocked = not Plan.Set[Stand]
            Stand.TerritorySlotID, Stand.bTerritoryLocked = ID, bLocked
            Stand.DisplayBounds, Stand.VisitPoints = nil, nil
            Stand:SetActorHiddenInGame(bLocked)
            Stand:SetActorEnableCollision(not bLocked)
        end
    end
    if self.DisplayTables then
        self.DisplayTables:Empty()
        for _, Stand in ipairs(Plan.List) do self.DisplayTables:Add(Stand) end
    end
    if UGCGameSystem.IsServer() and UE.IsValid(Previous) then Actors.DestroyActor(Previous) end
    if self.LayoutChangedDelegate then self.LayoutChangedDelegate:Broadcast(self.Level) end
end

function BP_Territory_Base:ApplyLayout(Level)
    if self.bLayoutOnly then return false end
    if self.Level == Level and self.DisplayTableSet and (Level == 1 or UE.IsValid(self.LayoutActor)) then return true end
    local Plan, Reason, bWaiting = self:PrepareLayout(Level)
    if not Plan then
        if bWaiting then self:RetryLayout() end
        ugcprint("[BP_Territory_Base] 布局未就绪 TerritoryID=" .. self:GetTerritoryID()
            .. " Level=" .. tostring(Level) .. " " .. Reason)
        return false
    end
    self.LayoutAttempts = 0
    self:CommitLayout(Plan)
    return true
end

function BP_Territory_Base:OnRep_LayoutLevel()
    if UGCGameSystem.IsServer() then return end
    if self.bLayoutOnly then return end
    if self:ApplyLayout(self.LayoutLevel) then
        self:RefreshUpgradeSign()
    else
        self:ClearUpgradeSign()
        if self.DisplayTables and self.DisplayTables:Num() > 0 then self:RetryLayout() end
    end
end

-- 重试时重新确认当前主人，避免把上一位玩家的存档恢复到新领地。
function BP_Territory_Base:RetryLayout()
    if self.LayoutRetry or (self.LayoutAttempts or 0) >= 10 then return end
    self.LayoutAttempts = (self.LayoutAttempts or 0) + 1
    self.LayoutRetry = UGCTimerUtility.CreateLuaTimer(0.3, function()
        if not UE.IsValid(self) then return end
        self.LayoutRetry = nil
        if not UGCGameSystem.IsServer() then
            self:OnRep_LayoutLevel()
            return
        end
        if not self:IsUnclaimed() then
            local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(self:GetOwnerKey())
            local Component = UE.IsValid(PC) and PC.YXTerritoryComponent or nil
            if UE.IsValid(Component) and Component:GetMyTerritory() == self then
                local State = UGCGameSystem.GetPlayerStateByPlayerController(PC)
                if UE.IsValid(State) and State.TerritoryLevel then
                    Component:RestoreTerritory(State)
                    return
                end
            end
        end
        self:ApplyLayout(self.LayoutLevel)
    end, false)
end

function BP_Territory_Base:GetConfiguredDisplayTables()
    return self.DisplayTableList or {}
end

function BP_Territory_Base:HasDisplayTable(Stand)
    return UE.IsValid(Stand) and self.DisplayTableSet ~= nil and self.DisplayTableSet[Stand] == true
end

-- 1 级使用领地主体，升级后读取当前布局的 UpgradeSign 组件。实例由蓝图管理。
function BP_Territory_Base:GetLayoutSign()
    if self.bLayoutOnly or self.Level ~= self.LayoutLevel then return nil end
    local Layout = self
    if self.LayoutLevel > 1 then Layout = self.LayoutActor end
    if not UE.IsValid(Layout) or not UE.IsValid(Layout.UpgradeSign) then return nil end
    local Component = Layout.UpgradeSign
    local Sign = Component.ChildActor
    if UE.IsValid(Sign) then return Sign end
    -- 子实例尚未通过组件读到时，按展台相同的附着关系查找。
    for _, Child in ipairs(Actors.GetAttachedActors(Layout, false) or {}) do
        if UE.IsValid(Child) and Child:GetParentComponent() == Component then return Child end
    end
end

-- 双端按当前布局的实际面板中心验距，单位厘米。
function BP_Territory_Base:IsUpgradeInRange(Pawn)
    if not UE.IsValid(Pawn) then return false end
    local Sign = self:GetLayoutSign()
    if not UE.IsValid(Sign) or not UE.IsValid(Sign.Widget) then return false end
    local Center = Sign.Widget:K2_GetComponentLocation()
    local Player = Actors.GetActorLocation(Pawn)
    local X, Y, Z = Player.X - Center.X, Player.Y - Center.Y, Player.Z - Center.Z
    return X * X + Y * Y + Z * Z <= 1000 * 1000
end

function BP_Territory_Base:ClearUpgradeSign()
    if UGCGameSystem.IsServer() then return end
    if self.SignRetry then
        UGCTimerUtility.RemoveLuaTimer(self.SignRetry)
        self.SignRetry = nil
    end
    if UE.IsValid(self.ActiveSign) then self.ActiveSign:HideUpgradeSign() end
    self.ActiveSign = nil
end

function BP_Territory_Base:RefreshUpgradeSign(Attempt)
    if UGCGameSystem.IsServer() or self.bLayoutOnly or not self.LayoutChangedDelegate then return end
    local Key = tonumber(UGCGameSystem.GetLocalPlayerKey()) or 0
    local bOwner = self:IsOwnedByKey(Key)
    local Sign = bOwner and self:GetLayoutSign() or nil
    if UE.IsValid(Sign) and UE.IsValid(Sign.Widget) then
        if self.ActiveSign ~= Sign then
            self:ClearUpgradeSign()
            self.ActiveSign = Sign
        end
        Sign:StartUpgradeInput(self)
        return
    end

    self:ClearUpgradeSign()
    -- 归属同步可能早于本地玩家或布局子 Actor 初始化。
    if self:IsUnclaimed() or (Key > 0 and not bOwner) or self.Level ~= self.LayoutLevel then return end
    Attempt = (Attempt or 0) + 1
    if bOwner and Attempt > 20 then
        ugcprint("[BP_Territory_Base] UpgradeSign 未就绪 TerritoryID=" .. tostring(self.TerritoryID)
            .. " Level=" .. tostring(self.LayoutLevel))
        return
    end
    self.SignRetry = UGCTimerUtility.CreateLuaTimer(0.25, function()
        if not UE.IsValid(self) then return end
        self.SignRetry = nil
        self:RefreshUpgradeSign(bOwner and Attempt or 0)
    end, false)
end

-- 归属同步回调（客户端）
--- 记录客户端收到的新领地归属。
--- 执行端：仅客户端
function BP_Territory_Base:OnRep_OwnerKey()
    if UGCGameSystem.IsServer() then return end
    self:RefreshUpgradeSign()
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
    self:ApplyLayout(1)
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
    self.TerritoryBounds = self:ReadLayoutBounds(self.LayoutActor and self.LayoutActor.Box or self.Box)
    return self.TerritoryBounds
end

function BP_Territory_Base:ReadLayoutBounds(Box)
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
    if HalfX <= 0 or HalfY <= 0 then return false end
    return {
        MinX = BoxLoc.X - HalfX, MaxX = BoxLoc.X + HalfX,
        MinY = BoxLoc.Y - HalfY, MaxY = BoxLoc.Y + HalfY,
    }
end

--- 判断坐标是否位于领地水平边界内，忽略高度。
--- 执行端：双端可用
---@param Location FVector 目标世界坐标（厘米）
---@param CandidateBounds table|nil 升级时可传入待应用布局的边界
---@return boolean 水平坐标是否在范围内，含边界
function BP_Territory_Base:IsPointInside(Location, CandidateBounds)
    if not Location or Location.X == nil or Location.Y == nil then return false end
    local Bounds = CandidateBounds or self.TerritoryBounds or self:RefreshTerritoryBounds()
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
