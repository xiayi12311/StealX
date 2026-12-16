---@class Crowd_C:AActor
---@field Position_05 USceneComponent
---@field Position_04 USceneComponent
---@field Position_03 USceneComponent
---@field Position_02 USceneComponent
---@field Position_01 USceneComponent
---@field ChildActor UChildActorComponent
---@field SkeletalMesh4 USkeletalMeshComponent
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field SkeletalMesh USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field bLoopDissolvePreview bool
---@field DissolveOutSeconds float
---@field DissolveInSeconds float
---@field DissolveMaterial ULuaArrayHelper<UObject>
--Edit Below--
local Crowd = {}

Crowd.CrowdData = ""

local CrowdKey = "Crowd"
local PositionPattern = "^Position_(%d+)$"
local IncomeTextHeight = 220
local IncomeTextScale = 1.0
local IncomeTextColor = { R = 1, G = 0.65, B = 0.02, A = 1 }
local Preview = -1
local VisibleSeconds, HiddenSeconds = 1.5, 0.8
local VisibleDissolve, HiddenDissolve = -0.10, 1.36

local function ServerTime(Context)
    local Game = UGCGameSystem.GetGameState()
    if UGCObjectUtility.IsObjectValid(Game) then return Game:GetServerWorldTimeSeconds() end
    return UGCGameSystem.GetTimeSeconds(Context)
end

local function GetPositions(Actor)
    local Positions = {}
    for _, Component in ipairs(UGCActorComponentUtility.GetComponentsByOwner(Actor) or {}) do
        local Index = UGCObjectUtility.GetObjectName(Component):match(PositionPattern)
        if Index then Positions[tonumber(Index)] = Component end
    end
    return Positions
end

-- 进度 0 为可见，1 为隐藏。中途反向时保持原速度。
local function GetProgress(Actor, Now)
    local Fade = Actor.CrowdFade
    local Elapsed = math.max(0, Now - Fade.Start)
    local OutTime = math.max(0.05, Actor.DissolveOutSeconds)
    local InTime = math.max(0.05, Actor.DissolveInSeconds)
    if Fade.Target == Preview then
        local OutEnd = VisibleSeconds + OutTime
        local HiddenEnd = OutEnd + HiddenSeconds
        local Clock = Elapsed % (HiddenEnd + InTime)
        if Clock >= HiddenEnd then return 1 - (Clock - HiddenEnd) / InTime end
        return math.min(1, math.max(0, (Clock - VisibleSeconds) / OutTime))
    end
    if Fade.Target == 1 then return math.min(1, Fade.From + Elapsed / OutTime) end
    return math.max(0, Fade.From - Elapsed / InTime)
end

-- 阵容和时间一起复制，晚加入的客户端不会先显示一帧旧状态。
local function Publish(Actor, Now, From, Target)
    if not UGCGameSystem.IsServer() then return end
    Actor.CrowdFade = { Start = Now, From = From, Target = Target }
    Actor.CrowdData = string.format("%.6f,%.6f,%d\n%s", Now, From, Target, Actor.CrowdRoster)
    Actor:ForceNetUpdate()
end

--- 服务端入口。Lineup 为站位编号到 Actor 资源 Key 的映射，可跳过空位。
function Crowd.SpawnCrowd(Location, Rotation, Lineup, bDissolveIn, IncomeOwnerKey, CoinsPerSecond)
    if not UGCGameSystem.IsServer() then return end
    if type(Lineup) ~= "table" or not next(Lineup) then return nil end
    local Rows = {}
    for Index, Key in pairs(Lineup) do
        if type(Index) ~= "number" or Index < 1 or Index % 1 ~= 0
            or type(Key) ~= "string" or Key == "" or Key == CrowdKey or Key:find("[\r\n]") then
            ugcprint("[Crowd] 无效站位或人物资源 " .. tostring(Index) .. "=" .. tostring(Key))
            return nil
        end
        local Info = YX_Res.GetInfo("Actor", Key)
        if not Info or not Info.IsClass then
            ugcprint("[Crowd] 人物未配置 Actor 软类 " .. Key)
            return nil
        end
        Rows[#Rows + 1] = string.format("%d=%s", Index, Key)
    end

    local Class = YX_Res.Get("Actor", CrowdKey)
    local Game = UGCGameSystem.GetGameState()
    if not UGCObjectUtility.IsObjectValid(Class) or not UGCObjectUtility.IsObjectValid(Game) then return nil end
    local Actor = UGCActorComponentUtility.SpawnActor(Game, Class, Location, Rotation, {X=1,Y=1,Z=1}, nil)
    if not UGCObjectUtility.IsObjectValid(Actor) then return nil end
    local Positions = GetPositions(Actor)
    for Index in pairs(Lineup) do
        if not Positions[Index] then
            ugcprint("[Crowd] 找不到站位 " .. tostring(Index))
            UGCActorComponentUtility.DestroyActor(Actor)
            return nil
        end
    end
    Actor.CrowdRoster = table.concat(Rows, "\n")
    if IncomeOwnerKey and IncomeOwnerKey > 0 and CoinsPerSecond and CoinsPerSecond > 0 then
        Actor.CrowdRoster = string.format("income:%d:%d\n%s", IncomeOwnerKey, CoinsPerSecond, Actor.CrowdRoster)
    end
    if bDissolveIn then
        Publish(Actor, ServerTime(Actor), 1, 0)
    else
        Publish(Actor, ServerTime(Actor), 0, Actor.bLoopDissolvePreview and Preview or 0)
    end
    return Actor
end

local function StopTimer(Actor)
    if Actor.CrowdTimer then
        UGCTimerUtility.RemoveLuaTimer(Actor.CrowdTimer)
        Actor.CrowdTimer = nil
    end
end

function Crowd:DestroyCrowd()
    if not UGCGameSystem.IsServer() then return end
    StopTimer(self)
    UGCActorComponentUtility.DestroyActor(self)
end

function Crowd:DissolveIn()
    if not UGCGameSystem.IsServer() then return end
    if not self.CrowdFade then return end
    StopTimer(self)
    local Now = ServerTime(self)
    Publish(self, Now, GetProgress(self, Now), 0)
end

--- bDestroyAfter 为 true 时在完全消失后销毁，否则保留待再次显现。
function Crowd:DissolveOut(bDestroyAfter)
    if not UGCGameSystem.IsServer() then return end
    if not self.CrowdFade then return end
    StopTimer(self)
    local Now = ServerTime(self)
    local From = GetProgress(self, Now)
    Publish(self, Now, From, 1)
    if not bDestroyAfter then return end
    if From >= 1 then
        self:DestroyCrowd()
        return
    end
    local Remaining = (1 - From) * math.max(0.05, self.DissolveOutSeconds)
    local Fade = self.CrowdFade
    self.CrowdTimer = UGCTimerUtility.CreateLuaTimer(Remaining, function()
        if not UGCObjectUtility.IsObjectValid(self) or self.CrowdFade ~= Fade then return end
        self.CrowdTimer = nil
        self:DestroyCrowd()
    end, false)
end

function Crowd:GetReplicatedProperties()
    return "CrowdData"
end

function Crowd:OnRep_CrowdData()
    if UGCGameSystem.IsServer() then return end
    if self.CrowdChanged then self.CrowdChanged:Broadcast(self.CrowdData) end
end

local function GetAmounts(Progress)
    if Progress >= 1 then return HiddenDissolve, HiddenDissolve end
    local Body, Hair
    if Progress <= 0.10 then
        Body = VisibleDissolve + 0.14 * (Progress / 0.10)
    else
        Body = 0.04 + 0.58 * ((Progress - 0.10) / 0.90)
    end
    if Progress <= 0.25 then
        Hair = VisibleDissolve + 0.273 * (Progress / 0.25)
    else
        Hair = 0.173 + 0.27 * (Progress - 0.25)
    end
    return Body, Hair
end

function Crowd:RefreshDissolve(NewMember)
    if UGCGameSystem.IsServer() then return end
    local Fade = self.CrowdFade
    local Now = Fade.LocalEntrance and UGCGameSystem.GetTimeSeconds(self) or ServerTime(self)
    local Progress = GetProgress(self, Now)
    if self.CrowdProgress ~= Progress then
        self.CrowdProgress = Progress
        local Body, Hair = GetAmounts(Progress)
        for _, Character in pairs(self.CrowdMembers) do
            if UGCObjectUtility.IsObjectValid(Character) then
                Character:ApplyCrowdDissolve(Body, Hair, Progress >= 1)
            end
        end
    elseif NewMember then
        local Body, Hair = GetAmounts(Progress)
        NewMember:ApplyCrowdDissolve(Body, Hair, Progress >= 1)
    end

    if Progress == self.CrowdFade.Target then
        StopTimer(self)
    elseif not self.CrowdTimer and next(self.CrowdMembers) then
        self.CrowdTimer = UGCTimerUtility.CreateLuaTimer(0, function()
            if UGCObjectUtility.IsObjectValid(self) and self.CrowdMembers then self:RefreshDissolve() end
        end, true)
    end
end

local function FinishMember(Actor, Character)
    if UGCGameSystem.IsServer() then return end
    if Actor.PendingEntrance then
        if Character then
            Character:ApplyCrowdDissolve(HiddenDissolve, HiddenDissolve, true)
        end
        Actor.PendingEntrance = Actor.PendingEntrance - 1
        if Actor.PendingEntrance > 0 then return end
        Actor.PendingEntrance = nil
        Actor.CrowdFade.LocalEntrance = true
        Actor.CrowdFade.Start = UGCGameSystem.GetTimeSeconds(Actor)
    end
    Actor:RefreshDissolve(Character)
end

local function LoadCharacter(Actor, Index, Key, Position)
    if UGCGameSystem.IsServer() then return end
    local Members = Actor.CrowdMembers
    YX_Res.GetAsync("Actor", Key, function(Class)
        -- 缓存命中时回调可能同步执行，加载未完成时 Crowd 也可能已销毁。
        if not UGCObjectUtility.IsObjectValid(Actor) or Actor.CrowdMembers ~= Members or Members[Index] then return end
        if not UGCObjectUtility.IsObjectValid(Class) or not UGCObjectUtility.IsObjectValid(Position) then
            ugcprint("[Crowd] 站位或人物加载失败 " .. Index .. "=" .. Key)
            FinishMember(Actor)
            return
        end
        local Character = UGCActorComponentUtility.SpawnActor(Actor, Class, Position:K2_GetComponentLocation(),
            Position:K2_GetComponentRotation(), Position:K2_GetComponentScale(), Actor)
        if not UGCObjectUtility.IsObjectValid(Character) then
            ugcprint("[Crowd] 生成人物失败 " .. Key)
            FinishMember(Actor)
            return
        end
        if not Character.InitCrowdDissolve or not Character.ApplyCrowdDissolve then
            ugcprint("[Crowd] 人物缺少基类溶解接口 " .. Key)
            UGCActorComponentUtility.DestroyActor(Character)
            FinishMember(Actor)
            return
        end

        if Actor.PendingEntrance then Character:SetActorHiddenInGame(true) end
        Character:SetActorEnableCollision(false)
        local Snap = EAttachmentRule.SnapToTarget
        Character.RootComponent:K2_AttachToComponent(Position, "", Snap, Snap, Snap, false)
        local Materials = Actor.DissolveMaterial
        local Body = Materials:Num() >= 1 and Materials:Get(1) or nil
        local Hair = Materials:Num() >= 2 and Materials:Get(2) or nil
        Character:InitCrowdDissolve(Body, Hair)
        Members[Index] = Character
        if Actor.CrowdInterval then YX_CrowdManager.QueueAnimation(Actor) end
        FinishMember(Actor, Character)
    end)
end

local function StopIncomeText(Actor)
    if UGCGameSystem.IsServer() then return end
    if Actor.IncomeTextTimer then
        UGCTimerUtility.RemoveLuaTimer(Actor.IncomeTextTimer)
        Actor.IncomeTextTimer = nil
    end
    if Actor.IncomeLabel then
        Actor.IncomeLabel:Close()
        Actor.IncomeLabel = nil
    end
end

local function StartIncomeText(Actor, OwnerKey, Amount)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UGCObjectUtility.IsObjectValid(PC) or UGCGameSystem.GetPlayerKeyByPlayerController(PC) ~= OwnerKey then return end
    local Text = "+" .. Amount .. "金币"
    Actor.IncomeTextTimer = UGCTimerUtility.CreateLuaTimer(1, function()
        if not UGCObjectUtility.IsObjectValid(Actor) or not Actor.IncomeTextTimer then return end
        if not UGCObjectUtility.IsObjectValid(PC) or UGCGameSystem.GetPlayerKeyByPlayerController(PC) ~= OwnerKey then
            StopIncomeText(Actor)
            return
        end
        local Floats = PC.YXFloatTextComponent
        if UGCObjectUtility.IsObjectValid(Floats) then
            if Actor.IncomeLabel then Actor.IncomeLabel:Close() end
            Actor.IncomeLabel = Floats:ShowFloatTextAt(Actor, IncomeTextHeight, Text, IncomeTextColor, IncomeTextScale)
        end
    end, true)
end

function Crowd:ApplyCrowdData(Data)
    if UGCGameSystem.IsServer() then return end
    if not Data or Data == "" or Data == self.AppliedCrowdData then return end
    local Start, From, Target, Roster = Data:match("^([^,]+),([^,]+),([%-0-9]+)\n(.+)$")
    if not Roster then return end
    StopIncomeText(self)
    local OwnerKey, Amount = Roster:match("^income:(%d+):(%d+)\n")
    if OwnerKey and tonumber(Target) == 0 then
        StartIncomeText(self, tonumber(OwnerKey), Amount)
    end
    self.AppliedCrowdData = Data
    local Fade = { Start = tonumber(Start), From = tonumber(From), Target = tonumber(Target) }
    if self.CrowdMembers and Fade.Target == 1 and (self.PendingEntrance or (self.CrowdFade and self.CrowdFade.LocalEntrance and self.CrowdProgress > 0)) then
        -- 提前取走时不能让尚未显现的部分突然亮出来。
        Fade.From = math.max(Fade.From, self.CrowdProgress or 1)
        Fade.Start = ServerTime(self)
    end
    self.PendingEntrance = nil
    self.CrowdFade = Fade
    if not self.CrowdRegistration then
        self.CrowdRoster = Roster
        YX_CrowdManager.Register(self)
    elseif self.CrowdMembers then
        self:RefreshDissolve()
    end
end

function Crowd:UnloadCrowdMembers()
    if UGCGameSystem.IsServer() then return end
    StopTimer(self)
    local Members = self.CrowdMembers
    self.CrowdMembers = nil
    self.PendingEntrance = nil
    self.CrowdProgress = nil
    self.CrowdInterval = nil
    for _, Character in pairs(Members or {}) do
        if UGCObjectUtility.IsObjectValid(Character) then
            UGCActorComponentUtility.DestroyActor(Character)
        end
    end
end

function Crowd:ApplyCrowdAnimationInterval()
    if UGCGameSystem.IsServer() then return end
    for _, Character in pairs(self.CrowdMembers) do
        if UGCObjectUtility.IsObjectValid(Character) and Character.SetCrowdAnimationInterval then
            Character:SetCrowdAnimationInterval(self.CrowdInterval)
        end
    end
end

function Crowd:ShowCrowdMembers(Interval, Initial)
    if UGCGameSystem.IsServer() then return end
    self.CrowdInterval = Interval
    if self.CrowdMembers then
        if Interval then
            YX_CrowdManager.QueueAnimation(self)
        else
            self:ApplyCrowdAnimationInterval()
        end
        return
    end

    local Fade = self.CrowdFade
    if not Initial and Fade.Target ~= Preview then
        self.CrowdFade = { Start = ServerTime(self), From = Fade.Target, Target = Fade.Target }
    end
    local Roster = self.CrowdRoster
    self.CrowdMembers = {}
    if Initial and Fade.From == 1 and Fade.Target == 0 then
        local _, Count = Roster:gsub("(%d+)=([^\n]+)", "")
        if Count > 0 then self.PendingEntrance = Count end
    end
    local Positions = GetPositions(self)
    for Number, Key in Roster:gmatch("(%d+)=([^\n]+)") do
        local Index = tonumber(Number)
        LoadCharacter(self, Index, Key, Positions[Index])
    end
    if not self.PendingEntrance then self:RefreshDissolve() end
end

-- 蓝图暂留的旧人物只供编辑器摆放参考。
local function HideLegacyMeshes(Actor)
    local MeshClass = UGCObjectUtility.FindClass("SkeletalMeshComponent")
    if UGCObjectUtility.IsObjectValid(MeshClass) then
        for _, Mesh in ipairs(UGCActorComponentUtility.GetComponentsByTag(Actor, MeshClass, "DissolveTarget") or {}) do
            Mesh:SetHiddenInGame(true, true)
            Mesh:SetComponentTickEnabled(false)
        end
    end
    if UGCObjectUtility.IsObjectValid(Actor.ChildActor) then
        Actor.ChildActor:SetHiddenInGame(true, true)
        local GetChild = STExtraBlueprintFunctionLibrary and STExtraBlueprintFunctionLibrary.GetChildActorFromComponent
        local Child = GetChild and GetChild(Actor.ChildActor)
        if UGCObjectUtility.IsObjectValid(Child) then
            Child:SetActorHiddenInGame(true)
            Child:SetActorEnableCollision(false)
        end
    end
end

function Crowd:ReceiveBeginPlay()
    Crowd.SuperClass.ReceiveBeginPlay(self)
    HideLegacyMeshes(self)
    if UGCGameSystem.IsServer() then return end
    self.CrowdChanged = UGCDelegateUtility.CreateLuaDelegate()
    self.CrowdChanged:Add(self.ApplyCrowdData, self)
    self:ApplyCrowdData(self.CrowdData)
end

function Crowd:ReceiveEndPlay(Reason)
    StopIncomeText(self)
    StopTimer(self)
    if self.CrowdChanged then
        self.CrowdChanged:Remove(self.ApplyCrowdData, self)
        self.CrowdChanged = nil
    end
    if not UGCGameSystem.IsServer() then
        YX_CrowdManager.Unregister(self)
        self:UnloadCrowdMembers()
    end
    self.CrowdFade = nil
    self.CrowdRoster = nil
    self.AppliedCrowdData = nil
    Crowd.SuperClass.ReceiveEndPlay(self, Reason)
end

return Crowd
