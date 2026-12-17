---@class YX_VisitorManager_C:Actor
---@field MainSpline USplineComponent
---@field LeftSpline USplineComponent
---@field RightSpline USplineComponent
local YX_VisitorManager = {}

local World = ESplineCoordinateSpace.World
local MinSpeed, MaxSpeed = 170, 230
local MaxOffset, MergeLength = 60, 200
local VisitSeconds = 10
local BubbleInterval = 2.5
-- 临时测试配置，人数是上限，按生成间隔逐个补入。
local BaseCount, PerTreasure, MaxVisitors = 2, 2, 20
local MinInterval, MaxInterval, PassChance = 1, 3, 0.2
local Crowd = UGCGameSystem.UGCRequire("Script.Art.Room.Crowd")

local function ApplyDissolve(Entry, Progress)
    if UGCGameSystem.IsServer() then return end
    if Entry.Progress == Progress or not Entry.Visitor.CrowdSlots then return end
    Entry.Progress = Progress
    local Body, Hair = Crowd.GetDissolveAmounts(Progress)
    Entry.Visitor:ApplyCrowdDissolve(Body, Hair, Progress >= 1)
end

-- 游客模型正面为 +Y，坡度只影响脚下位置。
local function VisitorFacing(Rotation, Returning)
    return { Pitch = 0, Yaw = Rotation.Yaw - 90 + (Returning and 180 or 0), Roll = 0 }
end

local function NextSpawnTime(Now)
    return Now + MinInterval + math.random() * (MaxInterval - MinInterval)
end

-- 偏移按原样条方向计算，折返时只反转朝向，避免瞬间换到通道另一侧。
local function WalkTransform(Route, Distance, Start, Finish, Offset, Returning)
    local Location = Route:GetLocationAtDistanceAlongSpline(Distance, World)
    local Rotation = Route:GetRotationAtDistanceAlongSpline(Distance, World)
    local Facing = VisitorFacing(Rotation, Returning)
    local FromStart, ToEnd = Distance - Start, Finish - Distance
    local Ramp = math.min(MergeLength, (Finish - Start) * 0.5)
    if Ramp <= 0 or Offset == 0 then return Location, Facing end
    local T = math.min(1, math.max(0, math.min(FromStart, ToEnd) / Ramp))
    local Shift = Offset * T * T * (3 - 2 * T)
    local Yaw = math.rad(Rotation.Yaw)
    Location = VectorHelper.Add(Location, { X = -math.sin(Yaw) * Shift, Y = math.cos(Yaw) * Shift, Z = 0 })
    if T < 1 then
        local Slope = Offset * 6 * T * (1 - T) / Ramp
        Facing.Yaw = Facing.Yaw + math.deg(math.atan(Slope)) * (FromStart < ToEnd and 1 or -1)
    end
    return Location, Facing
end

local function GetDisplays()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if UGCObjectUtility.IsObjectValid(PC) then return PC.YX_DisplayTableComponent end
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
    for _, Point in ipairs(Points) do
        if Point.Reservation and not UGCObjectUtility.IsObjectValid(Point.Reservation.Visitor) then
            Point.Reservation = nil
        end
        if not Point.Reservation and UGCObjectUtility.IsObjectValid(Point.Arrow) then
            Available[#Available + 1] = Point
        end
    end
    return Available, Treasure
end

function YX_VisitorManager:ReserveVisitPoint(Entry, Point, Treasure)
    if UGCGameSystem.IsServer() then return end
    if Point.Reservation or Entry.Visit then return end
    local Visit = {
        Visitor = Entry.Visitor, Point = Point, DisplayName = Treasure.DisplayTableName,
        Changed = Treasure.VisitTargetChanged,
        Location = Point.Arrow:K2_GetComponentLocation(),
        Rotation = VisitorFacing(Point.Arrow:K2_GetComponentRotation()),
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
    Reservation.OnChanged, Reservation.Changed = nil, nil
end

local function Project(Spline, Location)
    local Key = Spline:FindInputKeyClosestToWorldLocation(Location)
    local Distance = Spline:GetDistanceAlongSplineAtSplineInputKey(Key)
    return Distance, Spline:GetLocationAtDistanceAlongSpline(Distance, World)
end

function YX_VisitorManager:PlanVisit(Entry, Options)
    if UGCGameSystem.IsServer() then return end
    if #Options == 0 or math.random() < PassChance then return end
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
    local Entry = table.remove(self.CrowdMembers, Index)
    self:ReleaseVisitPoint(Entry.Visit)
    Entry.Visit = nil
    local Visitor = Entry.Visitor
    if UGCObjectUtility.IsObjectValid(Visitor) then
        Visitor:SetPooled(true)
        self.Pool[#self.Pool + 1] = Visitor
    end
end

function YX_VisitorManager:TrySpawnVisitor()
    if UGCGameSystem.IsServer() then return end
    if #self.CrowdMembers >= MaxVisitors then return end
    local Displays = GetDisplays()
    local Count, Options = 0, {}
    if UGCObjectUtility.IsObjectValid(Displays) then
        for _, Display in ipairs(Displays:GetDisplayTableList() or {}) do
            local Points, Treasure = self:GetAvailableVisitPoints(Display, Displays)
            -- 满员展位仍计入人数预算。
            if Treasure then Count = Count + 1 end
            if #Points > 0 then
                Options[#Options + 1] = { Treasure = Treasure, Points = Points }
            end
        end
    end
    if #self.CrowdMembers >= BaseCount + PerTreasure * Count then return end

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
        Speed = math.random(MinSpeed, MaxSpeed),
        Offset = math.random(-MaxOffset, MaxOffset),
    }
    ApplyDissolve(Entry, 1)
    self.CrowdMembers[#self.CrowdMembers + 1] = Entry
    self:PlanVisit(Entry, Options)
    Visitor:SetCrowdAnimationInterval(self.CrowdInterval)
    Visitor:StartWalking()
end

function YX_VisitorManager:ApplyCrowdAnimationInterval()
    if UGCGameSystem.IsServer() then return end
    for _, Entry in ipairs(self.CrowdMembers) do
        if UGCObjectUtility.IsObjectValid(Entry.Visitor) then
            Entry.Visitor:SetCrowdAnimationInterval(self.CrowdInterval)
        end
    end
end

function YX_VisitorManager:UnloadCrowdMembers()
    if UGCGameSystem.IsServer() then return end
    if self.WalkTimer then
        UGCTimerUtility.RemoveLuaTimer(self.WalkTimer)
        self.WalkTimer = nil
    end
    if self.CrowdMembers then
        for Index = #self.CrowdMembers, 1, -1 do self:RecycleVisitor(Index) end
    end
    self.CrowdMembers, self.CrowdInterval = nil, nil
end

function YX_VisitorManager:ShowCrowdMembers(Interval)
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
    self.CrowdMembers = {}
    local Previous = UGCGameSystem.GetTimeSeconds(self)
    local NextSpawn = NextSpawnTime(Previous)
    self:TrySpawnVisitor()
    self.WalkTimer = UGCTimerUtility.CreateLuaTimer(0, function()
        if not UGCObjectUtility.IsObjectValid(self) or not self.WalkTimer then return end
        local Now = UGCGameSystem.GetTimeSeconds(self)
        local Delta = Now - Previous
        Previous = Now
        local Length = self.MainSpline:GetSplineLength()
        for Index = #self.CrowdMembers, 1, -1 do
            local Entry = self.CrowdMembers[Index]
            if not UGCObjectUtility.IsObjectValid(Entry.Visitor) or self:MoveVisitor(Entry, Now, Delta * Entry.Speed, Length) then
                self:RecycleVisitor(Index)
            end
        end
        if Now >= NextSpawn then
            NextSpawn = NextSpawnTime(Now)
            self:TrySpawnVisitor()
        end
    end, true)
end

local function OnVisitorLoaded(Manager, Class)
    if UGCGameSystem.IsServer() then return end
    if not UGCObjectUtility.IsObjectValid(Manager) or not Manager.Pool then return end
    if not UGCObjectUtility.IsObjectValid(Class) then return end
    Manager.VisitorClass = Class
    YX_CrowdManager.Register(Manager)
end

local function OnCrowdLoaded(Manager, Class)
    if UGCGameSystem.IsServer() then return end
    if not UGCObjectUtility.IsObjectValid(Manager) or not Manager.Pool then return end
    local Defaults = UGCObjectUtility.IsObjectValid(Class) and UGCObjectUtility.GetClassDefaultObject(Class)
    local Materials = Defaults and Defaults.DissolveMaterial
    if Materials and Materials:Num() >= 2 then
        Manager.BodyTemplate = Materials:Get(1)
        Manager.HairTemplate = Materials:Get(2)
        Manager.EntranceSeconds = math.max(0.05, Defaults.DissolveInSeconds)
        Manager.ExitSeconds = math.max(0.05, Defaults.DissolveOutSeconds)
    else
        ugcprint("[YX_VisitorManager] 未取得 Crowd 溶解配置，保留游客原材质")
    end
    YX_Res.GetAsync("Actor", "YX_Visitor", OnVisitorLoaded, Manager)
end

function YX_VisitorManager:ReceiveBeginPlay()
    YX_VisitorManager.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then return end
    if not UGCObjectUtility.IsObjectValid(self.MainSpline) or self.MainSpline:GetSplineLength() <= 0 then return end
    self.Pool = {}
    YX_Res.GetAsync("Actor", "Crowd", OnCrowdLoaded, self)
end

-- 气泡台词只避开同一展物下正在显示的台词，其他展物的游客互不影响。
local function SameTreasureMembers(Entry, CrowdMembers)
    local Visit = Entry.Visit
    if not Visit then return nil end
    local Members = {}
    for _, Other in ipairs(CrowdMembers or {}) do
        local OtherVisit = Other and Other.Visit
        if OtherVisit and OtherVisit.DisplayName == Visit.DisplayName then
            Members[#Members + 1] = Other
        end
    end
    return Members
end

local function BranchTransform(Visit, Distance, Offset)
    local Along = Distance - Visit.Junction
    if Along > Visit.Along and Visit.Gap > 0 then
        local Alpha = math.min(1, (Along - Visit.Along) / Visit.Gap)
        local Location = UGCMathUtility.VLerp(Visit.Foot, Visit.Location, Alpha)
        local Rotation = UGCMathUtility.FindLookAtRotation(Visit.Foot, Visit.Location)
        return Location, VisitorFacing(Rotation, Visit.Returning)
    end
    return WalkTransform(Visit.Branch, Along, 0, Visit.Along, Offset, Visit.Returning)
end

function YX_VisitorManager:MoveVisitor(Entry, Now, Step, Length)
    if UGCGameSystem.IsServer() then return end
    local Route = self.MainSpline
    local Visit = Entry.Visit
    if Visit and Visit.LeaveAt then
        if Now >= Visit.LeaveAt then
            self:LeaveVisit(Entry)
            return
        end
        if Entry.Visitor.BubbleEndTime then Entry.Visitor:UpdateVisitBubble(Now) end
        if Now >= Visit.NextBubbleAt and not Entry.Visitor.BubbleEndTime then
            Visit.NextBubbleAt = Now + BubbleInterval
            Entry.Visitor:TryVisitBubble(Now, SameTreasureMembers(Entry, self.CrowdMembers))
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
        Entry.Visitor:TryVisitBubble(Now, SameTreasureMembers(Entry, self.CrowdMembers))
        Visit.NextBubbleAt = Now + BubbleInterval
        Visit.LeaveAt = Now + VisitSeconds
        return
    end
    if Visit and Distance > Visit.Junction then
        local Location, Rotation = BranchTransform(Visit, Distance, Entry.Offset)
        Entry.Visitor:K2_SetActorLocationAndRotation(Location, Rotation, false, nil, false)
        return
    end
    if Distance >= Length then return true end
    local Start, Finish = 0, Length
    if Entry.Junction then
        if Distance <= Entry.Junction then Finish = Entry.Junction else Start = Entry.Junction end
    end
    local Location, Rotation = WalkTransform(Route, Distance, Start, Finish, Entry.Offset, false)
    Entry.Visitor:K2_SetActorLocationAndRotation(Location, Rotation, false, nil, false)
end

function YX_VisitorManager:ReceiveEndPlay(Reason)
    if self.Pool then
        YX_CrowdManager.Unregister(self)
        self:UnloadCrowdMembers()
        for _, Visitor in ipairs(self.Pool) do
            if UGCObjectUtility.IsObjectValid(Visitor) then Visitor:K2_DestroyActor() end
        end
        self.Pool, self.VisitorClass = nil, nil
        self.BodyTemplate, self.HairTemplate = nil, nil
    end
    YX_VisitorManager.SuperClass.ReceiveEndPlay(self, Reason)
end

return YX_VisitorManager
