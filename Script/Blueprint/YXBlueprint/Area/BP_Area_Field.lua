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

-- 原始宝物归属轮询间隔（秒）：服务端只读本区域原始宝物的 HolderKey
BP_Area_Field.OriginalTreasureHoldCheckInterval = 0.2

-- 失去目标的滞后（秒）：玩家连续这么久不在任何野外区域内才清目标
-- （区域之间有缝隙，立刻清会误判成回大厅）
BP_Area_Field.LoseTargetGraceTime = 0.8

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
        Guardian:SetGuardianSpeedScale(GameData.GetGuardianSpeedScale(self:GetAreaID()))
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

-- ⭐ 门卫目标判定（服务端） ⭐
-- 判据：当前持有本区域任意一件原始宝物、且人还在任意野外区域内；多人取离门卫最近的。
-- 位移与分支由行为树负责，这里只把"追谁"通过 SetChaseTarget 推给门卫。
-- 玩家位置到门卫的直线距离（多人各持一件原始宝物时取最近的）
function BP_Area_Field:GetDistanceToGuardian(Guardian, Location)
    local GuardianLoc = UGCActorComponentUtility.GetActorLocation(Guardian)
    if GuardianLoc == nil or Location == nil then
        return 0
    end

    local Delta = UGCMathUtility.SubtractVector(Location, GuardianLoc)
    if Delta == nil then
        return 0
    end

    return UGCMathUtility.VSize(Delta) or 0
end

-- 启动原始宝物归属轮询（仅服务端）：只要求配了门卫，原始宝物每轮现取（开局可能一件都没有）。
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

    self.LoseTargetElapsed = 0
    self.LastTargetKey = 0
    self.OriginalTreasureHoldTimer = UGCTimerUtility.CreateLuaTimer(BP_Area_Field.OriginalTreasureHoldCheckInterval, function()
        self:OnOriginalTreasureHoldCheck()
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

-- 0.2s 一次：现取原始宝物读 HolderKey，选出该被追的玩家推给门卫
function BP_Area_Field:OnOriginalTreasureHoldCheck()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Guardian = self:GetGuardian()
    if Guardian == nil then
        self:StopOriginalTreasureHoldCheck()
        return
    end

    -- 每轮现取：点位刷新原始宝物后自动跟上
    local OriginalTreasureList = self:CollectOriginalTreasures()

    -- 记录每件原始宝物上一次的持有者，识别"刚被偷"的原始宝物（无主 → 有主）
    local NewStolenPawn, NewStolenKey = nil, 0
    local HolderCache = self.OriginalTreasureHolderCache
    local NextCache = {}
    for i = 1, #OriginalTreasureList do
        local OriginalTreasure = OriginalTreasureList[i]
        local HolderKey = tonumber(OriginalTreasure.HolderKey) or 0
        local OriginalTreasurePath = UGCObjectUtility.GetObjectPathName(OriginalTreasure)
        NextCache[OriginalTreasurePath] = HolderKey
        -- 首轮只建缓存，忽略首轮已被持有的原始宝物
        if HolderCache ~= nil and HolderKey > 0
            and (tonumber(HolderCache[OriginalTreasurePath]) or 0) == 0 and NewStolenKey == 0 then
            local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(HolderKey)
            if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
                NewStolenPawn, NewStolenKey = Pawn, HolderKey
            end
        end
    end
    self.OriginalTreasureHolderCache = NextCache

    local BestPawn, BestKey, BestDist = nil, 0, nil

    for i = 1, #OriginalTreasureList do
        local OriginalTreasure = OriginalTreasureList[i]
        local HolderKey = tonumber(OriginalTreasure.HolderKey) or 0

        -- 候选：持有者还在场上，且人在任意野外区域内
        if HolderKey > 0 then
            local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(HolderKey)
            if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
                local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
                if PawnLoc ~= nil and self:HasAnyArea(PawnLoc) then
                    local Dist = self:GetDistanceToGuardian(Guardian, PawnLoc)
                    if BestDist == nil or Dist < BestDist then
                        BestPawn, BestKey, BestDist = Pawn, HolderKey, Dist
                    end
                end
            end
        end
    end

    -- 门卫回位期间不重推目标，只有玩家新偷取的原始宝物才打断回位。
    if Guardian:IsReturningHome() then
        if NewStolenPawn ~= nil then
            self.LastTargetKey = NewStolenKey
            self.LoseTargetElapsed = 0
            Guardian:OnOriginalTreasureStolen(NewStolenPawn)
            self:LogArea(string.format("回位中检测到新偷取的原始宝物 AreaID=%s Key=%s",
                tostring(self:GetAreaID()), tostring(NewStolenKey)))
        end
        return
    end

    if BestPawn ~= nil then
        self.LoseTargetElapsed = 0

        -- 只在目标变化、或黑板引用失效（死亡换 Pawn）时重写
        if BestKey ~= (tonumber(self.LastTargetKey) or 0) or not Guardian:IsChaseTargetValid() then
            self.LastTargetKey = BestKey
            Guardian:SetChaseTarget(BestPawn)
            self:LogArea(string.format("目标更新 AreaID=%s Key=%s 距离=%.0f",
                tostring(self:GetAreaID()), tostring(BestKey), BestDist or -1))
        end
    else
        self.LoseTargetElapsed = (tonumber(self.LoseTargetElapsed) or 0) + BP_Area_Field.OriginalTreasureHoldCheckInterval
        if self.LoseTargetElapsed >= BP_Area_Field.LoseTargetGraceTime and (tonumber(self.LastTargetKey) or 0) ~= 0 then
            self.LastTargetKey = 0
            Guardian:ClearChaseTarget()
            self:LogArea(string.format("目标清空 AreaID=%s（连续 %.1fs 区域内没有持有原始宝物的玩家）",
                tostring(self:GetAreaID()), self.LoseTargetElapsed))
        end
    end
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

-- 取各点位当前生成的原始宝物（每次现取，不缓存）。OriginalTreasureSpawns 用 Num()/Get(i)，点位 SpawnedOriginalTreasures 用 ipairs。
function BP_Area_Field:CollectOriginalTreasures()
    local Result = {}

    local Spawns = self.OriginalTreasureSpawns
    if Spawns == nil then
        return Result
    end

    local Count = Spawns:Num()
    for i = 1, Count do
        local SpawnArea = Spawns:Get(i)
        if SpawnArea ~= nil and UGCObjectUtility.IsObjectValid(SpawnArea) then
            local Spawned = SpawnArea.SpawnedOriginalTreasures
            if type(Spawned) == "table" then
                for _, OriginalTreasure in ipairs(Spawned) do
                    if OriginalTreasure ~= nil and UGCObjectUtility.IsObjectValid(OriginalTreasure) and not OriginalTreasure.BagSlot then
                        Result[#Result + 1] = OriginalTreasure
                    end
                end
            end
        end
    end

    return Result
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
