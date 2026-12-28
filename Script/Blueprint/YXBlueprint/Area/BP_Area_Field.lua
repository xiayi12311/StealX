---@class BP_Area_Field_C:BP_Area_Base_C
--Edit Below--
-- 野外区域（BP_Area_Base 的子类）：在共用能力之外，负责门卫追击目标与原始宝物点位刷新。
-- 框架不会自动继承父类 Lua 方法，必须显式 require + 元表
local Base = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local Rope = UGCGameSystem.UGCRequire("Script.Common.Rope.SdfRope")
---@type BP_Area_Field_C
local BP_Area_Field = setmetatable({}, { __index = Base })
BP_Area_Field.__index = BP_Area_Field
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")

-- 队列有效性检查间隔，偷取顺序由拾取事件决定。
BP_Area_Field.OriginalTreasureHoldCheckInterval = StealXConfig.OriginalTreasure.OriginalTreasureHoldCheckInterval

-- 失去目标的滞后（秒）：玩家连续这么久不在任何野外区域内才清目标
-- （区域之间有缝隙，立刻清会误判成回大厅）
BP_Area_Field.LoseTargetGraceTime = StealXConfig.OriginalTreasure.LoseTargetGraceTime

-- ⭐ 生命周期 ⭐
function BP_Area_Field:ReceiveBeginPlay()
    BP_Area_Field.SuperClass.ReceiveBeginPlay(self)

    if not UGCGameSystem.IsServer() then
        return
    end

    local GameState = UGCGameSystem.GetGameState()
    if UE.IsValid(GameState) then
        self.VoxelPawnEnteredDelegate = GameState:GetVoxelPawnEnteredTrigger()
        self.VoxelPawnEnteredDelegate:Add(self.OnTerrainTriggerEntered, self)
    end
    local Guardian = self:GetGuardian()
    if Guardian then
        Guardian.GuardianArea = self
        Guardian.GuardianConfig = GameData.GetGuardianConfig(self:GetAreaID())
        Guardian:SetGuardianSpeedScale(Guardian.GuardianConfig.GuardianSpeedScale)
    end
    self:AssignSpawnAreaIDs()      -- 先写 AreaID，点位靠它找区域盒
    self:SpawnOriginalTreasuresFromSpawnAreas() -- 开局生成原始宝物
    self:StartOriginalTreasureHoldCheck()
end

function BP_Area_Field:ReceiveEndPlay()
    self:StopOriginalTreasureHoldCheck()

    if UGCGameSystem.IsServer() then
        if self.VoxelPawnEnteredDelegate then
            self.VoxelPawnEnteredDelegate:Remove(self.OnTerrainTriggerEntered, self)
            self.VoxelPawnEnteredDelegate = nil
        end
        for PlayerKey, Pawn in pairs(self.GuardianArrowPlayers or {}) do
            local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
            if UE.IsValid(PC) then PC:LeaveGuardianArrowArea(self, Pawn) end
        end
        self.GuardianArrowPlayers = nil
    end

    BP_Area_Field.SuperClass.ReceiveEndPlay(self)
end

-- ⭐ 门卫 ⭐
-- 本区域的门卫（未配置时返回 nil）
function BP_Area_Field:GetGuardian()
    local Guardian = self.Guardian
    if Guardian == nil then
        return nil
    end
    if not UGCObjectUtility.IsObjectValid(Guardian) then
        return nil
    end
    return Guardian
end

-- 仅供体素触发盒的入场委托使用，区域负责选择守卫。
function BP_Area_Field:OnTerrainTriggerEntered(PlayerKey, Pawn)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(Pawn) then return end
    local Guardian = self:GetGuardian()
    if not UE.IsValid(Guardian) or not self:IsPointInside(Pawn:K2_GetActorLocation()) then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
    if not UE.IsValid(PC) or not PC:EnterGuardianArrowArea(self, Pawn, Guardian) then return end
    self.GuardianArrowPlayers = self.GuardianArrowPlayers or {}
    self.GuardianArrowPlayers[PlayerKey] = Pawn
end

-- 仅供区域重叠事件使用，离开的 Pawn 必须是记录中的入场 Pawn。
function BP_Area_Field:OnPlayerLeave(PlayerKey, Pawn, OtherComp)
    if not UGCGameSystem.IsServer() then return end
    local Players = self.GuardianArrowPlayers
    if not Players or Players[PlayerKey] ~= Pawn
        or not UE.IsValid(Pawn) or OtherComp ~= Pawn.CapsuleComponent then return end
    Players[PlayerKey] = nil
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
    if UE.IsValid(PC) then PC:LeaveGuardianArrowArea(self, Pawn) end
end

-- 任务随宝物保留，重新被捡起时只更新持有者。
function BP_Area_Field:QueueGuardianTreasure(Item)
    if not UGCGameSystem.IsServer() then return end
    if not self.GuardianQueue or Item.BagSlot then return end
    local Task = Item.GuardianTask
    if not Task then
        Task = { Item = Item }
        Item.GuardianTask = Task
        table.insert(self.GuardianQueue, Task)
    end
    Task.Recover = Item:IsFree()
    Task.OutsideTime = 0
    self:OnOriginalTreasureHoldCheck()
end

function BP_Area_Field:RemoveGuardianTask(Task)
    if not UGCGameSystem.IsServer() then return end
    if not Task then return end
    if UE.IsValid(Task.Item) then Task.Item.GuardianTask = nil end
    VectorHelper.ArrayRemoveValue(self.GuardianQueue, Task)
end

function BP_Area_Field:StartOriginalTreasureHoldCheck()
    if not UGCGameSystem.IsServer() then
        return
    end
    if self.OriginalTreasureHoldTimer ~= nil then
        return
    end
    if self:GetGuardian() == nil then
        self:LogArea("未配置门卫，跳过原始宝物归属轮询 AreaID=" .. tostring(self:GetAreaID()))
        return
    end

    local Spawns = self.OriginalTreasureSpawns
    local SpawnCount = 0
    if Spawns ~= nil then
        SpawnCount = Spawns:Num()
    end

    self.GuardianQueue = {}
    self.OriginalTreasureHoldTimer = UGCTimerUtility.CreateLuaTimer(BP_Area_Field.OriginalTreasureHoldCheckInterval, function()
        self:OnOriginalTreasureHoldCheck(BP_Area_Field.OriginalTreasureHoldCheckInterval)
    end, true)

    self:LogArea(string.format("原始宝物归属轮询启动 AreaID=%s 点位数=%d 间隔=%.2fs",
        tostring(self:GetAreaID()), SpawnCount, BP_Area_Field.OriginalTreasureHoldCheckInterval))
end

function BP_Area_Field:StopOriginalTreasureHoldCheck()
    if self.OriginalTreasureHoldTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.OriginalTreasureHoldTimer)
        self.OriginalTreasureHoldTimer = nil
    end
end

function BP_Area_Field:OnOriginalTreasureHoldCheck(Elapsed)
    if not UGCGameSystem.IsServer() then return end
    local Guardian = self:GetGuardian()
    if not Guardian or not self.GuardianQueue then return end
    if #self.GuardianQueue == 0 and not Guardian.ActiveTask then return end
    local State = UGCGameSystem.GetGameState()
    local Clock = UE.IsValid(State) and State.YX_DayNightComponent
    if UE.IsValid(Clock) and Clock.Phase == "Night" then
        Guardian:CancelGuardianWork()
        for i = #self.GuardianQueue, 1, -1 do self:RemoveGuardianTask(self.GuardianQueue[i]) end
        return
    end
    local First
    for i = #self.GuardianQueue, 1, -1 do
        local Task = self.GuardianQueue[i]
        local Item = Task.Item
        local Valid = UE.IsValid(Item) and not Item.BagSlot and UE.IsValid(Item.OriginalTreasureSpawnArea)
        if Valid and not Task.Recover then
            local Key = tonumber(Item.HolderKey) or 0
            local Pawn = Key > 0 and UGCGameSystem.GetPlayerPawnByPlayerKey(Key) or nil
            Valid = UE.IsValid(Pawn)
            if Valid then
                local Location = Pawn:K2_GetActorLocation()
                if self:IsInLobby(Location) then
                    Valid = false
                elseif self:HasAnyArea(Location) then
                    Task.OutsideTime = 0
                else
                    Task.OutsideTime = Task.OutsideTime + (Elapsed or 0)
                end
            end
        end
        if not Valid then
            self:RemoveGuardianTask(Task)
        elseif Task.OutsideTime < BP_Area_Field.LoseTargetGraceTime then
            -- 区域间隙内暂失目标，重返野外时仍按原顺序处理。
            First = Task
        end
    end
    Guardian:SetGuardianTask(First)
end

-- ⭐ 点位归属（服务端）⭐
-- 把本区域 AreaID 覆盖写进 OriginalTreasureSpawns 里每个点位：点位按 AreaID 找区域盒结算落点，必须与区域一致。
-- 只在服务端做（点位逻辑全在服务端，AreaID 不复制）。
function BP_Area_Field:AssignSpawnAreaIDs()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Spawns = self.OriginalTreasureSpawns
    if Spawns == nil then
        return
    end

    local MyAreaID = self:GetAreaID()
    local Count = Spawns:Num()
    local Assigned = 0
    for i = 1, Count do
        local SpawnArea = Spawns:Get(i)
        if SpawnArea ~= nil and UGCObjectUtility.IsObjectValid(SpawnArea) then
            SpawnArea.AreaID = MyAreaID
            SpawnArea.AreaActor = self
            Assigned = Assigned + 1
        end
    end

    self:LogArea(string.format("点位 AreaID 已同步 AreaID=%s 点位数=%d", tostring(MyAreaID), Assigned))
end

-- 让每个点位各生成一次原始宝物（仅服务端）；初始化与 OnDayReset 共用。返回生成数。
-- 点位自身是刷新语义，重复调用不会叠加。
function BP_Area_Field:SpawnOriginalTreasuresFromSpawnAreas()
    if not UGCGameSystem.IsServer() then
        return 0
    end

    local Spawns = self.OriginalTreasureSpawns
    if Spawns == nil then
        return 0
    end

    local Count = Spawns:Num()
    local Spawned = 0
    for i = 1, Count do
        local SpawnArea = Spawns:Get(i)
        if SpawnArea ~= nil and UGCObjectUtility.IsObjectValid(SpawnArea) then
            -- 点位内部失败会自己打日志
            if SpawnArea:SpawnOriginalTreasureByAreaID() ~= nil then
                Spawned = Spawned + 1
            end
        end
    end

    self:LogArea(string.format("点位生成完成 AreaID=%s 点位数=%d 生成原始宝物数=%d",
        tostring(self:GetAreaID()), Count, Spawned))

    return Spawned
end

-- ⭐ 刷新接口（服务端） ⭐
-- 昼夜 Reset 时调用：让各点位刷新一次原始宝物，并清掉本区域内的返程绳
function BP_Area_Field:OnDayReset()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Spawned = self:SpawnOriginalTreasuresFromSpawnAreas()
    local Ropes = Rope.DestroyInArea(self)
    self:LogArea(string.format("OnDayReset AreaID=%s 生成原始宝物数=%d 销毁绳数=%d",
        tostring(self:GetAreaID()), Spawned, Ropes))
end

return BP_Area_Field
