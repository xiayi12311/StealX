YX_CrowdManager = {}

-- 距离单位为厘米。加载与卸载阈值之间维持上一状态。
local NearDistance = 1500
local LoadDistance = 4500
local UnloadDistance = 5000
local ReducedInterval = 1 / 15
local CheckInterval = 0.2
local AnimationBatchCount = 4

local Entries = {}
local Timer
local AnimationTimer
local Batches = {}
local CurrentBatch = 0
local NextBatch = 0

local function ApplyNextBatch()
    if UGCGameSystem.IsServer() then return end
    CurrentBatch = CurrentBatch % AnimationBatchCount + 1
    local Batch = Batches[CurrentBatch]
    Batches[CurrentBatch] = nil
    if Batch then
        for Entry, Members in pairs(Batch) do
            Entry.Queued = nil
            local Actor = Entries[Entry]
            if Actor and UGCObjectUtility.IsObjectValid(Actor) and Actor.CrowdMembers == Members and Actor.CrowdInterval then
                Actor:ApplyCrowdAnimationInterval()
            end
        end
    end
    if not next(Batches) then
        UGCTimerUtility.RemoveLuaTimer(AnimationTimer)
        AnimationTimer = nil
    end
end

function YX_CrowdManager.QueueAnimation(Actor)
    if UGCGameSystem.IsServer() then return end
    local Entry = Actor.CrowdRegistration
    if not Entry or not Actor.CrowdMembers then return end
    -- 同组异步到达的人物共用一次切换，卸载重建后只处理新阵容。
    if not Entry.Queued then
        NextBatch = NextBatch % AnimationBatchCount + 1
        Entry.Queued = NextBatch
    end
    local Index = Entry.Queued
    Batches[Index] = Batches[Index] or {}
    Batches[Index][Entry] = Actor.CrowdMembers
    if not AnimationTimer then
        AnimationTimer = UGCTimerUtility.CreateLuaTimer(0, ApplyNextBatch, true)
    end
end

local function PlayerLocation()
    if UGCGameSystem.IsServer() then return end
    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    if UGCObjectUtility.IsObjectValid(Pawn) then
        return UGCActorComponentUtility.GetActorLocation(Pawn)
    end
end

local function Update(Actor, Origin, Initial)
    if UGCGameSystem.IsServer() then return end
    if not Origin then return end
    local Center = UGCActorComponentUtility.GetActorLocation(Actor)
    if not Center then return end
    local Distance = VectorHelper.GetDistance3D(Origin, Center)
    if Distance >= UnloadDistance then
        if Actor.CrowdMembers then Actor:UnloadCrowdMembers() end
    elseif Actor.CrowdMembers or Distance <= LoadDistance then
        local Interval = Distance > NearDistance and ReducedInterval or nil
        if not Actor.CrowdMembers or Actor.CrowdInterval ~= Interval then
            Actor:ShowCrowdMembers(Interval, Initial)
        end
    end
end

local function StopIfEmpty()
    if UGCGameSystem.IsServer() then return end
    if Timer and not next(Entries) then
        UGCTimerUtility.RemoveLuaTimer(Timer)
        Timer = nil
    end
end

local function RefreshDistances()
    if UGCGameSystem.IsServer() then return end
    local Origin = PlayerLocation()
    for Entry, Actor in pairs(Entries) do
        if UGCObjectUtility.IsObjectValid(Actor) then
            Update(Actor, Origin, false)
        else
            Entries[Entry] = nil
        end
    end
    StopIfEmpty()
end

function YX_CrowdManager.Register(Actor)
    if UGCGameSystem.IsServer() then return end
    if Actor.CrowdRegistration then return end
    -- 跨回调的 Actor userdata 可能变化，用独立 Lua 表标识注册项。
    Actor.CrowdRegistration = {}
    Entries[Actor.CrowdRegistration] = Actor
    if not Timer then
        Timer = UGCTimerUtility.CreateLuaTimer(CheckInterval, RefreshDistances, true)
    end
    Update(Actor, PlayerLocation(), true)
end

function YX_CrowdManager.Unregister(Actor)
    if UGCGameSystem.IsServer() then return end
    if not Actor.CrowdRegistration then return end
    Entries[Actor.CrowdRegistration] = nil
    Actor.CrowdRegistration = nil
    StopIfEmpty()
end

return YX_CrowdManager
