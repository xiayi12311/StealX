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
---@field MinVisitCount number
---@field MaxVisitCount number
---@field MinVisitSeconds number
---@field MaxVisitSeconds number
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

local LaneClearance, VisitorSpacing = 60, 60

-- 格边长等于最小站距，仅需检查本格和相邻八格。
local function Cell(Point)
    if not Point.CellX then
        Point.CellX = math.floor(Point.Location.X / VisitorSpacing)
        Point.CellY = math.floor(Point.Location.Y / VisitorSpacing)
    end
    return Point.CellX, Point.CellY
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
    local X, Y = Cell(Point)
    local Column = self.VisitCells[X] or {}
    self.VisitCells[X] = Column
    local Bucket = Column[Y] or {}
    Column[Y] = Bucket
    Bucket[Visit] = Visit.Location
    Visit.Bucket = Bucket
    Point.Reservation = Visit
    Visit.Changed:Add(Visit.OnChanged, self)
    return Visit
end

function YX_VisitorManager:ReleaseVisitPoint(Reservation)
    if UGCGameSystem.IsServer() then return end
    -- 旧的离场回调不能释放已分给下一名游客的点位。
    if not Reservation or not Reservation.Point or Reservation.Point.Reservation ~= Reservation then return end
    Reservation.Bucket[Reservation] = nil
    Reservation.Bucket = nil
    Reservation.Changed:Remove(Reservation.OnChanged, self)
    Reservation.Point.Reservation = nil
    Reservation.OnChanged, Reservation.Changed, Reservation.Treasure = nil, nil, nil
end

local function Project(Spline, Location)
    local Key = Spline:FindInputKeyClosestToWorldLocation(Location)
    local Distance = Spline:GetDistanceAlongSplineAtSplineInputKey(Key)
    return Distance, Spline:GetLocationAtDistanceAlongSpline(Distance, World)
end

-- 固定站位按最近支路归属，中列两侧分别计算。缓存只在当前管理器内复用。
local function PointRoute(self, Point)
    if UGCGameSystem.IsServer() then return end
    local Route = self.PointRoutes[Point]
    if Route then return Route end
    for _, Branch in ipairs({ self.LeftSpline, self.RightSpline }) do
        if UGCObjectUtility.IsObjectValid(Branch) and Branch:GetSplineLength() > 0 then
            local Along, Foot = Project(Branch, Point.Location)
            local Gap = VectorHelper.GetDistance3D(Foot, Point.Location)
            if not Route or Gap < Route.Gap then
                Route = { Branch = Branch, Along = Along, Foot = Foot, Gap = Gap }
            end
        end
    end
    self.PointRoutes[Point] = Route
    return Route
end

local function BeginLeg(self, Entry, Point, Treasure, From)
    if UGCGameSystem.IsServer() then return end
    local Route = PointRoute(self, Point)
    if not Route then return end
    local Visit = self:ReserveVisitPoint(Entry, Point, Treasure)
    if not Visit then return end
    Visit.Branch, Visit.Along, Visit.Foot, Visit.Gap = Route.Branch, Route.Along, Route.Foot, Route.Gap
    Entry.Junction = Entry.Junction or Project(self.MainSpline, Route.Branch:GetLocationAtDistanceAlongSpline(0, World))
    Visit.Junction, Visit.From = Entry.Junction, From
    Visit.FootDistance = Visit.Junction + math.abs(Route.Along - From)
    Visit.EndDistance = Visit.FootDistance + Route.Gap
    Entry.Visit = Visit
    return true
end

function YX_VisitorManager:PlanVisit(Entry, Options)
    if UGCGameSystem.IsServer() then return end
    if #Options == 0 or math.random() < self.PassChance then return end
    local Choice = VectorHelper.GetRandomValueByTable(Options)
    if not Choice then return end
    local Point = VectorHelper.GetRandomValueByTable(Choice.Points)
    if BeginLeg(self, Entry, Point, Choice.Treasure, 0) then
        Entry.Seen = {}
        Entry.Remaining = math.random(self.MinVisitCount, self.MaxVisitCount)
    end
end

function YX_VisitorManager:LeaveVisit(Entry)
    if UGCGameSystem.IsServer() then return end
    local Visit = Entry.Visit
    if not Visit or Visit.Returning or Visit.Cancelled then return end
    self:ReleaseVisitPoint(Visit)
    if Visit.LeaveAt then
        if self.Waiting[#self.Waiting] == Entry then
            table.remove(self.Waiting)
        else
            VectorHelper.ArrayRemoveValue(self.Waiting, Entry)
        end
        self.Walking[#self.Walking + 1] = Entry
        if UGCObjectUtility.IsObjectValid(Entry.Visitor) then Entry.Visitor:StartWalking() end
    end
    Visit.LeaveAt = nil
    -- 途中下架时继续走到支路投影点，不再进入站位。已离开支路则先退回投影点。
    if Entry.Distance < Visit.FootDistance then
        Visit.Cancelled = true
    else
        Visit.Returning = true
    end
end

function YX_VisitorManager:RecycleVisitor(Entry)
    if UGCGameSystem.IsServer() then return end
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
    local X, Y = Cell(Point)
    for I = X - 1, X + 1 do
        local Column = Manager.VisitCells[I]
        if Column then
            for J = Y - 1, Y + 1 do
                local Bucket = Column[J]
                if Bucket then
                    for _, Location in pairs(Bucket) do
                        if VectorHelper.GetDistance2D(Point.Location, Location) < VisitorSpacing then return false end
                    end
                end
            end
        end
    end
    return true
end

function YX_VisitorManager:GetAvailableVisitPoints(Display, Displays, Branch, Available)
    if UGCGameSystem.IsServer() then return end
    VectorHelper.ArrayClear(Available)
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
            if Point.Row == Row and not Point.Reservation then
                local Route = Branch and PointRoute(self, Point)
                if (not Branch or (Route and Route.Branch == Branch)) and HasVisitSpace(self, Point) then
                    Available[#Available + 1] = Point
                end
            end
        end
        if #Available > 0 then break end
    end
    return Available, Treasure, Limit
end

-- 仅在回到支路时选下一站，按沿支路行走距离加最后一段连接距离比较。
local function ContinueTour(self, Entry, Previous)
    if UGCGameSystem.IsServer() then return end
    local Displays = Entry.Remaining > 0 and GetDisplays()
    local Best, Treasure, Shortest
    if Displays and UGCObjectUtility.IsObjectValid(Displays) then
        for _, Display in ipairs(Displays:GetDisplayTableList() or {}) do
            if UGCObjectUtility.IsObjectValid(Display) and not Entry.Seen[UGCObjectUtility.GetObjectName(Display)] then
                local Points, Target = self:GetAvailableVisitPoints(Display, Displays, Previous.Branch, self.NextPoints)
                for _, Point in ipairs(Points) do
                    local Route = PointRoute(self, Point)
                    local Distance = math.abs(Route.Along - Previous.Along) + Route.Gap
                    if not Shortest or Distance < Shortest then
                        Best, Treasure, Shortest = Point, Target, Distance
                    end
                end
            end
        end
    end
    VectorHelper.ArrayClear(self.NextPoints)
    Entry.Visit = nil
    if Best and BeginLeg(self, Entry, Best, Treasure, Previous.Along) then
        Entry.Distance = Entry.Junction
    else
        -- 最后一站按支路绝对里程原路退回主路。
        Entry.Visit = { Branch = Previous.Branch, Junction = Entry.Junction, From = 0,
            Along = Previous.Along, Returning = true, Exiting = true, Gap = 0 }
        Entry.Distance = Entry.Junction + Previous.Along
    end
end

local function ClearOptions(Options)
    for Index = #Options, 1, -1 do
        local Choice = Options[Index]
        Choice.Treasure = nil
        VectorHelper.ArrayClear(Choice.Points)
        Options[Index] = nil
    end
end

function YX_VisitorManager:TrySpawnVisitor()
    if UGCGameSystem.IsServer() then return end
    if #self.VisitorMembers >= self.MaxVisitors then return end
    local Displays = GetDisplays()
    local Count, Options = 0, self.SpawnOptions
    local HasTreasure = false
    if UGCObjectUtility.IsObjectValid(Displays) then
        for _, Display in ipairs(Displays:GetDisplayTableList() or {}) do
            local Index = #Options + 1
            local Choice = self.SpawnChoices[Index]
            if not Choice then
                Choice = { Points = {} }
                self.SpawnChoices[Index] = Choice
            end
            local Points, Treasure, Limit = self:GetAvailableVisitPoints(Display, Displays, nil, Choice.Points)
            -- 满员展位仍计入人数预算。
            if Treasure then
                HasTreasure = true
                Count = Count + Limit
            end
            if #Points > 0 then
                Choice.Treasure = Treasure
                Options[Index] = Choice
            end
        end
    end
    if not HasTreasure or #self.VisitorMembers >= self.BaseCount + Count then
        ClearOptions(Options)
        return
    end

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
        if not UGCObjectUtility.IsObjectValid(Visitor) then
            ClearOptions(Options)
            return
        end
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
    self.Walking[#self.Walking + 1] = Entry
    self:PlanVisit(Entry, Options)
    ClearOptions(Options)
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
        for Index = #self.VisitorMembers, 1, -1 do self:RecycleVisitor(self.VisitorMembers[Index]) end
    end
    self.Walking, self.Waiting, self.VisitCells = nil, nil, nil
    self.SpawnOptions, self.SpawnChoices, self.NextPoints = nil, nil, nil
    self.VisitorMembers, self.VisitorInterval = nil, nil
end

local function TryTreasureBubble(Entry, Now)
    if UGCGameSystem.IsServer() then return end
    local Treasure = Entry.Visit.Treasure
    local Config = VisitorConfig(Treasure)
    if Config then Entry.Visitor:TryVisitBubble(Now, Treasure, Config.LineGroup) end
end

-- 下一件事最早的游客放在队尾，到期直接弹出，不逐帧扫描驻足人群。
local function ScheduleVisit(Waiting, Entry)
    local Visit = Entry.Visit
    Entry.WakeAt = math.min(Visit.NextBubbleAt or Visit.LeaveAt, Visit.LeaveAt)
    local Index = #Waiting + 1
    while Index > 1 and Waiting[Index - 1].WakeAt < Entry.WakeAt do
        Index = Index - 1
    end
    table.insert(Waiting, Index, Entry)
end

local function UpdateWaiting(self, Now)
    if UGCGameSystem.IsServer() then return end
    local Waiting = self.Waiting
    while #Waiting > 0 do
        local Entry = Waiting[#Waiting]
        if not UGCObjectUtility.IsObjectValid(Entry.Visitor) then
            table.remove(Waiting)
            VectorHelper.ArrayRemoveValue(self.VisitorMembers, Entry)
            self:RecycleVisitor(Entry)
        elseif Now < Entry.WakeAt then
            -- 气泡位置由游客基类一次更新全部正在发言的人。
            Entry.Visitor:UpdateVisitBubble(Now)
            break
        elseif Now >= Entry.Visit.LeaveAt then
            self:LeaveVisit(Entry)
        else
            table.remove(Waiting)
            Entry.Visit.NextBubbleAt = nil
            TryTreasureBubble(Entry, Now)
            ScheduleVisit(Waiting, Entry)
        end
    end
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
    self.Walking, self.Waiting, self.VisitCells = {}, {}, {}
    self.SpawnOptions, self.SpawnChoices, self.NextPoints = {}, {}, {}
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
        local Walking = self.Walking
        for Index = #Walking, 1, -1 do
            local Entry = Walking[Index]
            if not UGCObjectUtility.IsObjectValid(Entry.Visitor) or self:MoveVisitor(Entry, Now, Delta * Entry.Speed, Length, WalkClock) then
                table.remove(Walking, Index)
                VectorHelper.ArrayRemoveValue(self.VisitorMembers, Entry)
                self:RecycleVisitor(Entry)
            elseif Entry.Visit and Entry.Visit.LeaveAt then
                table.remove(Walking, Index)
                ScheduleVisit(self.Waiting, Entry)
            end
        end
        UpdateWaiting(self, Now)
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
    self.PointRoutes = setmetatable({}, { __mode = 'k' })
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

local function BranchTransform(self, Visit, Distance, Entry)
    local Progress = Distance - Visit.Junction
    if Visit.Gap > 0 and Distance > Visit.FootDistance then
        local Alpha = math.min(1, (Distance - Visit.FootDistance) / Visit.Gap)
        local Location = UGCMathUtility.VLerp(Visit.Foot, Visit.Location, Alpha)
        local Rotation = UGCMathUtility.FindLookAtRotation(Visit.Foot, Visit.Location)
        return Location, VisitorFacing(Rotation, Visit.Returning, Entry.WalkFacing)
    end
    if Visit.From > Visit.Along then
        return WalkTransform(self, Visit.Branch, Visit.From - Progress, Visit.Along, Visit.From, Entry, true)
    end
    return WalkTransform(self, Visit.Branch, Visit.From + Progress, Visit.From, Visit.Along, Entry, Visit.Returning)
end

function YX_VisitorManager:MoveVisitor(Entry, Now, Step, Length, WalkClock)
    if UGCGameSystem.IsServer() then return end
    local Route = self.MainSpline
    local Visit = Entry.Visit

    -- 每段以主路岔口为里程起点，换站时只重置里程，不改变所在支路位置。
    local Distance = Entry.Distance + Step
    if Visit and not Visit.Exiting and (Visit.Returning or Visit.Cancelled) then
        if Visit.Returning then Distance = Entry.Distance - Step end
        if (Visit.Returning and Distance <= Visit.FootDistance) or (Visit.Cancelled and Distance >= Visit.FootDistance) then
            ContinueTour(self, Entry, Visit)
            Visit, Distance = Entry.Visit, Entry.Distance
        end
    elseif Visit and Visit.Exiting then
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
    if Visit and not Visit.Returning and not Visit.Cancelled and Distance >= Visit.EndDistance then
        Entry.Distance = Visit.EndDistance
        Entry.Visitor:K2_SetActorLocationAndRotation(Visit.Location, Visit.Rotation, false, nil, false)
        Entry.Visitor:StartVisiting()
        TryTreasureBubble(Entry, Now)
        Visit.NextBubbleAt = Now + self.BubbleInterval
        Entry.Seen[Visit.DisplayName] = true
        Entry.Remaining = Entry.Remaining - 1
        local Duration = self.MinVisitSeconds + math.random() * (self.MaxVisitSeconds - self.MinVisitSeconds)
        Visit.LeaveAt = Now + Duration
        return
    end
    if not Visit and Distance >= Length then return true end
    -- 只错开样条查询和位置写入，里程、溶解、到站与回收仍逐帧处理。
    if WalkClock then
        local Slot = math.floor(WalkClock + Entry.WalkPhase)
        if Slot == Entry.WalkSlot then return end
        Entry.WalkSlot = Slot
    end
    if Visit and (Distance > Visit.Junction or Visit.From > 0) then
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
