---@class YX_VisitorManager_C:Actor
---@field MainSpline USplineComponent
---@field LeftSpline USplineComponent
---@field RightSpline USplineComponent
---@field BaseCount number
---@field PerTreasure number
---@field MaxVisitors number
---@field MinInterval number
---@field MaxInterval number
---@field PassChance number
---@field MinSpeed number
---@field MaxSpeed number
---@field MaxOffset number
---@field MergeLength number
---@field VisitSeconds number
---@field BubbleInterval number
---@field DissolveMaterial ULuaArrayHelper<UObject>
---@field DissolveInSeconds number
---@field DissolveOutSeconds number
local YX_VisitorManager = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

local World = ESplineCoordinateSpace.World

-- 所有展台共用距离检测和动画队列，游客和对象池由各实例维护。
-- 距离单位为厘米。加载与卸载阈值之间维持上一状态。
local NearDistance = 1500
local MidDistance = 3000
local MidWalkHz, FarWalkHz = 30, 15
local WalkBatchCount = 4
local LoadDistance = 4500
local UnloadDistance = 5000
local ReducedInterval = 1 / 30
local CheckInterval = 0.2
local AnimationBatchCount = 4

local Registrations = {}
local DistanceTimer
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
            local Actor = Registrations[Entry]
            if Actor and UGCObjectUtility.IsObjectValid(Actor) and Actor.VisitorMembers == Members and Actor.VisitorInterval then
                Actor:ApplyVisitorAnimationInterval()
            end
        end
    end
    if not next(Batches) then
        UGCTimerUtility.RemoveLuaTimer(AnimationTimer)
        AnimationTimer = nil
    end
end

local function QueueAnimation(Actor)
    if UGCGameSystem.IsServer() then return end
    local Entry = Actor.VisitorRegistration
    if not Entry or not Actor.VisitorMembers then return end
    -- 同组异步到达的人物共用一次切换，卸载重建后只处理新阵容。
    if not Entry.Queued then
        NextBatch = NextBatch % AnimationBatchCount + 1
        Entry.Queued = NextBatch
    end
    local Index = Entry.Queued
    Batches[Index] = Batches[Index] or {}
    Batches[Index][Entry] = Actor.VisitorMembers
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

local function UpdateVisitorDistance(Actor, Origin)
    if UGCGameSystem.IsServer() then return end
    if not Origin then return end
    local Center = UGCActorComponentUtility.GetActorLocation(Actor)
    if not Center then return end
    local Distance = VectorHelper.GetDistance3D(Origin, Center)
    if Distance >= UnloadDistance then
        if Actor.VisitorMembers then Actor:UnloadVisitorMembers() end
    elseif Actor.VisitorMembers or Distance <= LoadDistance then
        Actor.WalkHz = Distance > MidDistance and FarWalkHz or (Distance > NearDistance and MidWalkHz or nil)
        local Interval = Distance > MidDistance and ReducedInterval or nil
        if not Actor.VisitorMembers or Actor.VisitorInterval ~= Interval then
            Actor:ShowVisitorMembers(Interval)
        end
    end
end

local function StopIfEmpty()
    if UGCGameSystem.IsServer() then return end
    if DistanceTimer and not next(Registrations) then
        UGCTimerUtility.RemoveLuaTimer(DistanceTimer)
        DistanceTimer = nil
    end
end

local function RefreshDistances()
    if UGCGameSystem.IsServer() then return end
    local Origin = PlayerLocation()
    for Entry, Actor in pairs(Registrations) do
        if UGCObjectUtility.IsObjectValid(Actor) then
            UpdateVisitorDistance(Actor, Origin)
        else
            Registrations[Entry] = nil
        end
    end
    StopIfEmpty()
end

local function RegisterVisitors(Actor)
    if UGCGameSystem.IsServer() then return end
    if Actor.VisitorRegistration then return end
    -- 跨回调的 Actor userdata 可能变化，用独立 Lua 表标识注册项。
    Actor.VisitorRegistration = {}
    Registrations[Actor.VisitorRegistration] = Actor
    if not DistanceTimer then
        DistanceTimer = UGCTimerUtility.CreateLuaTimer(CheckInterval, RefreshDistances, true)
    end
    UpdateVisitorDistance(Actor, PlayerLocation())
end

local function UnregisterVisitors(Actor)
    if UGCGameSystem.IsServer() then return end
    if not Actor.VisitorRegistration then return end
    Registrations[Actor.VisitorRegistration] = nil
    Actor.VisitorRegistration = nil
    StopIfEmpty()
end

local VisibleDissolve, HiddenDissolve = -0.10, 1.36

local function GetDissolveAmounts(Progress)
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

local function ApplyDissolve(Entry, Progress)
    if UGCGameSystem.IsServer() then return end
    if Entry.Progress == Progress or not Entry.Visitor.CrowdSlots then return end
    Entry.Progress = Progress
    local Body, Hair = GetDissolveAmounts(Progress)
    Entry.Visitor:ApplyCrowdDissolve(Body, Hair, Progress >= 1)
end

-- 游客模型正面为 +Y，坡度只影响脚下位置。
local function VisitorFacing(Rotation, Returning, Facing)
    Facing = Facing or { Pitch = 0, Roll = 0 }
    Facing.Yaw = Rotation.Yaw - 90 + (Returning and 180 or 0)
    return Facing
end

local function NextSpawnTime(self, Now)
    return Now + self.MinInterval + math.random() * (self.MaxInterval - self.MinInterval)
end

-- 偏移按原样条方向计算，折返时只反转朝向，避免瞬间换到通道另一侧。
local function WalkTransform(self, Route, Distance, Start, Finish, Entry, Returning)
    local Location = Route:GetLocationAtDistanceAlongSpline(Distance, World)
    local Rotation = Route:GetRotationAtDistanceAlongSpline(Distance, World)
    local Offset = Entry.Offset
    local Facing = VisitorFacing(Rotation, Returning, Entry.WalkFacing)
    local FromStart, ToEnd = Distance - Start, Finish - Distance
    local Ramp = math.min(self.MergeLength, (Finish - Start) * 0.5)
    if Ramp <= 0 or Offset == 0 then return Location, Facing end
    local T = math.min(1, math.max(0, math.min(FromStart, ToEnd) / Ramp))
    local Shift = Offset * T * T * (3 - 2 * T)
    local Yaw = math.rad(Rotation.Yaw)
    local Shifted = Entry.WalkLocation
    Shifted.X = Location.X - math.sin(Yaw) * Shift
    Shifted.Y = Location.Y + math.cos(Yaw) * Shift
    Shifted.Z = Location.Z
    if T < 1 then
        local Slope = Offset * 6 * T * (1 - T) / Ramp
        Facing.Yaw = Facing.Yaw + math.deg(math.atan(Slope)) * (FromStart < ToEnd and 1 or -1)
    end
    return Shifted, Facing
end

local function GetDisplays()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if UGCObjectUtility.IsObjectValid(PC) then return PC.YX_DisplayTableComponent end
end

function YX_VisitorManager:ReserveVisitPoint(Entry, Point, Treasure)
    if UGCGameSystem.IsServer() then return end
    if Point.Reservation or Entry.Visit then return end
    local Rotation
    if Point.Row == 1 then
        Rotation = Point.Arrow:K2_GetComponentRotation()
    else
        local Target = UGCActorComponentUtility.GetActorLocation(Treasure)
        if not Target then return end
        Rotation = UGCMathUtility.FindLookAtRotation(Point.Location, Target)
    end
    local Visit = {
        Visitor = Entry.Visitor, Point = Point, Treasure = Treasure, DisplayName = Treasure.DisplayTableName,
        Changed = Treasure.VisitTargetChanged,
        Location = Point.Location,
        Rotation = VisitorFacing(Rotation),
    }
    -- 同一展物的每个预约单独订阅，回收后旧通知不能影响新行程。
    Visit.OnChanged = function(Manager, Placed, DisplayName)
        if Entry.Visit == Visit and Point.Reservation == Visit
            and (not Placed or Visit.DisplayName ~= DisplayName) then
            Manager:LeaveVisit(Entry)
        end
    end
    Point.Reservation = Visit
    Visit.Changed:Add(Visit.OnChanged, self)
    return Visit
end

function YX_VisitorManager:ReleaseVisitPoint(Reservation)
    if UGCGameSystem.IsServer() then return end
    -- 旧的离场回调不能释放已分给下一名游客的点位。
    if not Reservation or Reservation.Point.Reservation ~= Reservation then return end
    Reservation.Changed:Remove(Reservation.OnChanged, self)
    Reservation.Point.Reservation = nil
    Reservation.OnChanged, Reservation.Changed, Reservation.Treasure = nil, nil, nil
end

local function Project(Spline, Location)
    local Key = Spline:FindInputKeyClosestToWorldLocation(Location)
    local Distance = Spline:GetDistanceAlongSplineAtSplineInputKey(Key)
    return Distance, Spline:GetLocationAtDistanceAlongSpline(Distance, World)
end

function YX_VisitorManager:PlanVisit(Entry, Options)
    if UGCGameSystem.IsServer() then return end
    if #Options == 0 or math.random() < self.PassChance then return end
    local Choice = VectorHelper.GetRandomValueByTable(Options)
    if not Choice then return end
    local Point = VectorHelper.GetRandomValueByTable(Choice.Points)
    local Visit = self:ReserveVisitPoint(Entry, Point, Choice.Treasure)
    if not Visit then return end

    -- 中列两侧对应不同通道，按实际箭头位置选择最近的支线。
    for _, Branch in ipairs({ self.LeftSpline, self.RightSpline }) do
        if UGCObjectUtility.IsObjectValid(Branch) and Branch:GetSplineLength() > 0 then
            local Along, Foot = Project(Branch, Visit.Location)
            local Gap = VectorHelper.GetDistance3D(Foot, Visit.Location)
            if not Visit.Gap or Gap < Visit.Gap then
                Visit.Branch, Visit.Along, Visit.Foot, Visit.Gap = Branch, Along, Foot, Gap
            end
        end
    end
    if not Visit.Branch then
        self:ReleaseVisitPoint(Visit)
        return
    end
    Visit.Junction = Project(self.MainSpline, Visit.Branch:GetLocationAtDistanceAlongSpline(0, World))
    Visit.EndDistance = Visit.Junction + Visit.Along + Visit.Gap
    Entry.Junction = Visit.Junction
    Entry.Visit = Visit
end

function YX_VisitorManager:LeaveVisit(Entry)
    if UGCGameSystem.IsServer() then return end
    local Visit = Entry.Visit
    if not Visit or Visit.Returning then return end
    self:ReleaseVisitPoint(Visit)
    if Entry.Distance <= Visit.Junction then
        Entry.Visit = nil
        return
    end
    if Visit.LeaveAt and UGCObjectUtility.IsObjectValid(Entry.Visitor) then
        Entry.Visitor:StartWalking()
    end
    Visit.LeaveAt = nil
    Visit.Returning = true
end

function YX_VisitorManager:RecycleVisitor(Index)
    if UGCGameSystem.IsServer() then return end
    local Entry = table.remove(self.VisitorMembers, Index)
    self:ReleaseVisitPoint(Entry.Visit)
    Entry.Visit = nil
    local Visitor = Entry.Visitor
    if UGCObjectUtility.IsObjectValid(Visitor) then
        Visitor:SetPooled(true)
        self.Pool[#self.Pool + 1] = Visitor
    end
end

local function VisitorConfig(Treasure)
    if UGCGameSystem.IsServer() then return end
    if not UGCObjectUtility.IsObjectValid(Treasure) then return end
    local Data = Treasure.TreasureAppearance
    return Data and GameData.GetVisitorConfig(Data.TypeID)
end

local function OnAttractionChanged(Treasure, Placed, DisplayName)
    if UGCGameSystem.IsServer() then return end
    local Attraction = Treasure.VisitorAttraction
    if not Attraction or (Placed and Attraction.DisplayName == DisplayName) then return end
    Treasure.VisitTargetChanged:Remove(OnAttractionChanged, Treasure)
    Treasure.VisitorAttraction = nil
end

-- 缓存在展物上，游客卸载或参观点满员都不改变本次展出的人数。
local function AttractionCount(Treasure, Fallback)
    if UGCGameSystem.IsServer() then return end
    local Attraction = Treasure.VisitorAttraction
    if Attraction then return Attraction.Count end
    local Config = VisitorConfig(Treasure)
    if not Config then return Fallback end
    Attraction = { DisplayName = Treasure.DisplayTableName, Count = math.random(Config.Min, Config.Max) }
    Treasure.VisitorAttraction = Attraction
    Treasure.VisitTargetChanged:Add(OnAttractionChanged, Treasure)
    return Attraction.Count
end

local LaneClearance, VisitorSpacing = 60, 60

local function HasVisitSpace(Manager, Point)
    if UGCGameSystem.IsServer() then return end
    if Point.Row == 1 then
        if not UGCObjectUtility.IsObjectValid(Point.Arrow) then return false end
    elseif Point.ClearOfLane == nil then
        -- 展台和支路位置固定，通道净距只在首次使用候选点时计算。
        for _, Branch in ipairs({ Manager.LeftSpline, Manager.RightSpline }) do
            if UGCObjectUtility.IsObjectValid(Branch) and Branch:GetSplineLength() > 0 then
                local _, Foot = Project(Branch, Point.Location)
                if VectorHelper.GetDistance2D(Foot, Point.Location) < LaneClearance then
                    Point.ClearOfLane = false
                    return false
                end
            end
        end
        Point.ClearOfLane = true
    elseif not Point.ClearOfLane then
        return false
    end
    for _, Other in ipairs(Manager.VisitorMembers) do
        local Visit = Other.Visit
        if Visit and not Visit.Returning and VectorHelper.GetDistance2D(Point.Location, Visit.Location) < VisitorSpacing then
            return false
        end
    end
    return true
end

function YX_VisitorManager:GetAvailableVisitPoints(Display, Displays)
    if UGCGameSystem.IsServer() then return end
    local Available = {}
    if not UGCObjectUtility.IsObjectValid(Display) or not Display.GetVisitPoints then return Available end
    local Points = Display:GetVisitPoints()
    if #Points == 0 then return Available end
    if not UGCObjectUtility.IsObjectValid(Displays) then return Available end
    local Treasure = Displays:GetDisplayedTreasure(Display)
    if not Treasure or not Treasure.VisitTargetChanged
        or Treasure.DisplayTableName ~= UGCObjectUtility.GetObjectName(Display) then return Available end
    local Limit = AttractionCount(Treasure, self.PerTreasure)
    local Reserved = 0
    for _, Point in ipairs(Points) do
        if Point.Reservation then
            if UGCObjectUtility.IsObjectValid(Point.Reservation.Visitor) then
                Reserved = Reserved + 1
            else
                self:ReleaseVisitPoint(Point.Reservation)
            end
        end
    end
    if Reserved >= Limit then return Available, Treasure, Limit end

    -- 两侧都先填前排。只给新游客分配空位，已预约的游客不换排。
    for Row = 1, 3 do
        for _, Point in ipairs(Points) do
            if Point.Row == Row and not Point.Reservation and HasVisitSpace(self, Point) then
                Available[#Available + 1] = Point
            end
        end
        if #Available > 0 then break end
    end
    return Available, Treasure, Limit
end

function YX_VisitorManager:TrySpawnVisitor()
    if UGCGameSystem.IsServer() then return end
    if #self.VisitorMembers >= self.MaxVisitors then return end
    local Displays = GetDisplays()
    local Count, Options = 0, {}
    if UGCObjectUtility.IsObjectValid(Displays) then
        for _, Display in ipairs(Displays:GetDisplayTableList() or {}) do
            local Points, Treasure, Limit = self:GetAvailableVisitPoints(Display, Displays)
            -- 满员展位仍计入人数预算。
            if Treasure then Count = Count + Limit end
            if #Points > 0 then
                Options[#Options + 1] = { Treasure = Treasure, Points = Points }
            end
        end
    end
    if #self.VisitorMembers >= self.BaseCount + Count then return end

    local Route = self.MainSpline
    local Location = Route:GetLocationAtDistanceAlongSpline(0, World)
    local Rotation = VisitorFacing(Route:GetRotationAtDistanceAlongSpline(0, World))
    local Visitor = table.remove(self.Pool)
    while Visitor and not UGCObjectUtility.IsObjectValid(Visitor) do
        Visitor = table.remove(self.Pool)
    end
    if Visitor then
        Visitor:K2_SetActorLocationAndRotation(Location, Rotation, false, nil, false)
        Visitor:SetPooled(false)
    else
        Visitor = UGCActorComponentUtility.SpawnActor(self, self.VisitorClass, Location, Rotation,
            { X = 1, Y = 1, Z = 1 }, nil)
        if not UGCObjectUtility.IsObjectValid(Visitor) then return end
        Visitor:SetActorEnableCollision(false)
        Visitor:InitCrowdDissolve(self.BodyTemplate, self.HairTemplate, true)
    end
    local Entry = {
        Visitor = Visitor, Distance = 0,
        WalkFacing = Rotation, WalkLocation = {},
        WalkPhase = self.NextWalkPhase / WalkBatchCount,
        Speed = math.random(self.MinSpeed, self.MaxSpeed),
        Offset = math.random(-self.MaxOffset, self.MaxOffset),
    }
    self.NextWalkPhase = (self.NextWalkPhase + 1) % WalkBatchCount
    ApplyDissolve(Entry, 1)
    self.VisitorMembers[#self.VisitorMembers + 1] = Entry
    self:PlanVisit(Entry, Options)
    Visitor:SetCrowdAnimationInterval(self.VisitorInterval)
    Visitor:StartWalking()
end

function YX_VisitorManager:ApplyVisitorAnimationInterval()
    if UGCGameSystem.IsServer() then return end
    for _, Entry in ipairs(self.VisitorMembers) do
        if UGCObjectUtility.IsObjectValid(Entry.Visitor) then
            Entry.Visitor:SetCrowdAnimationInterval(self.VisitorInterval)
        end
    end
end

function YX_VisitorManager:UnloadVisitorMembers()
    if UGCGameSystem.IsServer() then return end
    if self.WalkTimer then
        UGCTimerUtility.RemoveLuaTimer(self.WalkTimer)
        self.WalkTimer = nil
    end
    if self.VisitorMembers then
        for Index = #self.VisitorMembers, 1, -1 do self:RecycleVisitor(Index) end
    end
    self.VisitorMembers, self.VisitorInterval = nil, nil
end

function YX_VisitorManager:ShowVisitorMembers(Interval)
    if UGCGameSystem.IsServer() then return end
    self.VisitorInterval = Interval
    if self.VisitorMembers then
        if Interval then
            QueueAnimation(self)
        else
            self:ApplyVisitorAnimationInterval()
        end
        return
    end
    self.VisitorMembers = {}
    self.NextWalkPhase = 0
    local Previous = UGCGameSystem.GetTimeSeconds(self)
    local NextSpawn = NextSpawnTime(self, Previous)
    self:TrySpawnVisitor()
    self.WalkTimer = UGCTimerUtility.CreateLuaTimer(0, function()
        if not UGCObjectUtility.IsObjectValid(self) or not self.WalkTimer then return end
        local Now = UGCGameSystem.GetTimeSeconds(self)
        local WalkClock = self.WalkHz and Now * self.WalkHz
        local Delta = Now - Previous
        Previous = Now
        local Length = self.MainSpline:GetSplineLength()
        for Index = #self.VisitorMembers, 1, -1 do
            local Entry = self.VisitorMembers[Index]
            if not UGCObjectUtility.IsObjectValid(Entry.Visitor) or self:MoveVisitor(Entry, Now, Delta * Entry.Speed, Length, WalkClock) then
                self:RecycleVisitor(Index)
            end
        end
        if Now >= NextSpawn then
            NextSpawn = NextSpawnTime(self, Now)
            self:TrySpawnVisitor()
        end
    end, true)
end

local function OnVisitorLoaded(Manager, Class)
    if UGCGameSystem.IsServer() then return end
    if not UGCObjectUtility.IsObjectValid(Manager) or not Manager.Pool then return end
    if not UGCObjectUtility.IsObjectValid(Class) then return end
    Manager.VisitorClass = Class
    RegisterVisitors(Manager)
end

function YX_VisitorManager:ReceiveBeginPlay()
    YX_VisitorManager.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then return end
    if not UGCObjectUtility.IsObjectValid(self.MainSpline) or self.MainSpline:GetSplineLength() <= 0 then return end
    self.Pool = {}
    local Materials = self.DissolveMaterial
    if Materials and Materials:Num() >= 2 then
        self.BodyTemplate = Materials:Get(1)
        self.HairTemplate = Materials:Get(2)
        self.EntranceSeconds = math.max(0.05, self.DissolveInSeconds)
        self.ExitSeconds = math.max(0.05, self.DissolveOutSeconds)
    else
        ugcprint("[YX_VisitorManager] 未取得游客溶解配置，保留游客原材质")
    end
    YX_Res.GetAsync("Actor", "YX_Visitor", OnVisitorLoaded, self)
end

-- 气泡台词只避开同一展物下正在显示的台词，其他展物的游客互不影响。
local function SameTreasureMembers(Entry, VisitorMembers)
    local Visit = Entry.Visit
    if not Visit then return nil end
    local Members = {}
    for _, Other in ipairs(VisitorMembers or {}) do
        local OtherVisit = Other and Other.Visit
        if OtherVisit and OtherVisit.DisplayName == Visit.DisplayName then
            Members[#Members + 1] = Other
        end
    end
    return Members
end

local function TryTreasureBubble(Entry, Members, Now)
    if UGCGameSystem.IsServer() then return end
    local Config = VisitorConfig(Entry.Visit.Treasure)
    if Config then
        Entry.Visitor:TryVisitBubble(Now, SameTreasureMembers(Entry, Members), Config.LineGroup)
    end
end

local function BranchTransform(self, Visit, Distance, Entry)
    local Along = Distance - Visit.Junction
    if Along > Visit.Along and Visit.Gap > 0 then
        local Alpha = math.min(1, (Along - Visit.Along) / Visit.Gap)
        local Location = UGCMathUtility.VLerp(Visit.Foot, Visit.Location, Alpha)
        local Rotation = UGCMathUtility.FindLookAtRotation(Visit.Foot, Visit.Location)
        return Location, VisitorFacing(Rotation, Visit.Returning, Entry.WalkFacing)
    end
    return WalkTransform(self, Visit.Branch, Along, 0, Visit.Along, Entry, Visit.Returning)
end

function YX_VisitorManager:MoveVisitor(Entry, Now, Step, Length, WalkClock)
    if UGCGameSystem.IsServer() then return end
    local Route = self.MainSpline
    local Visit = Entry.Visit
    if Visit and Visit.LeaveAt then
        if Now >= Visit.LeaveAt then
            self:LeaveVisit(Entry)
            return
        end
        if Entry.Visitor.BubbleEndTime then Entry.Visitor:UpdateVisitBubble(Now) end
        if Visit.NextBubbleAt and Now >= Visit.NextBubbleAt then
            Visit.NextBubbleAt = nil
            TryTreasureBubble(Entry, self.VisitorMembers, Now)
        end
        return
    end

    -- 支线与最后一段共用去程里程，折返时倒走同一段，再接回主路。
    local Distance = Entry.Distance + Step
    if Visit and Visit.Returning then
        Distance = Entry.Distance - Step
        if Distance <= Visit.Junction then
            Distance = Visit.Junction + (Visit.Junction - Distance)
            Entry.Visit, Visit = nil, nil
        end
    end
    Entry.Distance = Distance
    -- 支线里程可能超过主路全长，只有回到主路后才计算离场溶解。
    if self.EntranceSeconds then
        local Exit = not Visit and 1 - (Length - Distance) / (Entry.Speed * self.ExitSeconds) or 0
        ApplyDissolve(Entry, math.min(1, math.max(0, 1 - Distance / (Entry.Speed * self.EntranceSeconds), Exit)))
    end
    if Visit and not Visit.Returning and Distance >= Visit.EndDistance then
        Entry.Distance = Visit.EndDistance
        Entry.Visitor:K2_SetActorLocationAndRotation(Visit.Location, Visit.Rotation, false, nil, false)
        Entry.Visitor:StartVisiting()
        TryTreasureBubble(Entry, self.VisitorMembers, Now)
        Visit.NextBubbleAt = Now + self.BubbleInterval
        Visit.LeaveAt = Now + self.VisitSeconds
        return
    end
    if not Visit and Distance >= Length then return true end
    -- 只错开样条查询和位置写入，里程、溶解、到站与回收仍逐帧处理。
    if WalkClock then
        local Slot = math.floor(WalkClock + Entry.WalkPhase)
        if Slot == Entry.WalkSlot then return end
        Entry.WalkSlot = Slot
    end
    if Visit and Distance > Visit.Junction then
        local Location, Rotation = BranchTransform(self, Visit, Distance, Entry)
        Entry.Visitor:K2_SetActorLocationAndRotation(Location, Rotation, false, nil, false)
        return
    end
    local Start, Finish = 0, Length
    if Entry.Junction then
        if Distance <= Entry.Junction then Finish = Entry.Junction else Start = Entry.Junction end
    end
    local Location, Rotation = WalkTransform(self, Route, Distance, Start, Finish, Entry, false)
    Entry.Visitor:K2_SetActorLocationAndRotation(Location, Rotation, false, nil, false)
end

function YX_VisitorManager:ReceiveEndPlay(Reason)
    if self.Pool then
        UnregisterVisitors(self)
        self:UnloadVisitorMembers()
        for _, Visitor in ipairs(self.Pool) do
            if UGCObjectUtility.IsObjectValid(Visitor) then Visitor:K2_DestroyActor() end
        end
        self.Pool, self.VisitorClass = nil, nil
        self.BodyTemplate, self.HairTemplate = nil, nil
    end
    YX_VisitorManager.SuperClass.ReceiveEndPlay(self, Reason)
end

return YX_VisitorManager
