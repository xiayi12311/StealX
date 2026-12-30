---@class YX_VisitorManager_C:AActor
---@field Territory BP_Territory_Base_C
---@field Exit UArrowComponent
---@field Entrance UArrowComponent
---@field DefaultSceneRoot USceneComponent
---@field BaseCount int32
---@field PerTreasure int32
---@field MaxVisitors int32
---@field PassChance float
---@field MinSpeed int32
---@field MaxSpeed int32
---@field MaxOffset int32
---@field MergeLength float
---@field MinVisitCount int32
---@field MaxVisitCount int32
---@field MinVisitSeconds float
---@field MaxVisitSeconds float
---@field BubbleInterval float
---@field DissolveMaterial ULuaArrayHelper<UObject>
---@field DissolveInSeconds float
---@field DissolveOutSeconds float
---@field VisitorAppearances ULuaMapHelper<UClass, int32>
--Edit Below--
local YX_VisitorManager = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local Nav = UGCGameSystem.UGCRequire("Script.Common.YX_VisitorNavigation")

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

local NavStep = 30
local NavMaxRise = 35
local NavCapsuleRadius = 30
local NavCapsuleHalfHeight = 85
local NavGroundTopPad = 200
local NavGroundBottomPad = 500
local NavSampleBatch = 96
local NavConnectivityBatch = 48
local NavMaxCells = 25000
local StationMinGap = 40
local StationMaxGap = 180
local StationRowSpacing = 55
local StationMaxRow = 3
local VisitorSpacing = 60
local StationHeightTolerance = 10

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
        return
    end
    local Ready = Actor.VisitorMembers or (Distance <= LoadDistance and Actor.PlayReady
        and Actor.AppearanceChoices and UGCObjectUtility.IsObjectValid(Actor.Territory))
    if not Ready then return end
    Actor.WalkHz = Distance > MidDistance and FarWalkHz or (Distance > NearDistance and MidWalkHz or nil)
    local Interval = Distance > MidDistance and ReducedInterval or nil
    if not Actor.VisitorMembers or Actor.VisitorInterval ~= Interval then
        Actor:ShowVisitorMembers(Interval)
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

local function NextSpawnTime(Now, Missing)
    local Intervals = YX_StealXConfig.VisitorSpawnIntervals
    local Selected = Intervals[#Intervals]
    if Missing and Missing > 0 then
        for _, Tier in ipairs(Intervals) do
            if Missing <= Tier.MaxMissing then
                Selected = Tier
                break
            end
        end
    end
    return Now + Selected.Min + math.random() * (Selected.Max - Selected.Min)
end

local function IsFiniteNumber(Value)
    return type(Value) == "number" and Value == Value and Value ~= math.huge and Value ~= -math.huge
end

local function Atan2(Y, X)
    if math.atan2 then return math.atan2(Y, X) end
    if X > 0 then return math.atan(Y / X) end
    if X < 0 then return math.atan(Y / X) + (Y >= 0 and math.pi or -math.pi) end
    if Y > 0 then return math.pi / 2 end
    if Y < 0 then return -math.pi / 2 end
    return 0
end

local function DistanceSquared2D(A, B)
    local DX, DY = A.X - B.X, A.Y - B.Y
    return DX * DX + DY * DY
end

local function BuildRouteFromPoints(Points)
    local Segments, Total = {}, 0
    for Index = 1, #Points - 1 do
        local A, B = Points[Index], Points[Index + 1]
        local DX, DY, DZ = B.X - A.X, B.Y - A.Y, B.Z - A.Z
        local Length = math.sqrt(DX * DX + DY * DY + DZ * DZ)
        if Length > 1e-4 then
            local Yaw = math.deg(Atan2(DY, DX))
            local Rad = math.rad(Yaw)
            Segments[#Segments + 1] = {
                Start = Total, Finish = Total + Length,
                AX = A.X, AY = A.Y, AZ = A.Z, DX = DX, DY = DY, DZ = DZ,
                Yaw = Yaw, Sin = math.sin(Rad), Cos = math.cos(Rad),
            }
            Total = Total + Length
        end
    end
    return { Segments = Segments, Length = Total }
end

local function CenterlineSample(Route, Distance)
    local Segments = Route.Segments
    local Count = #Segments
    local Index, Seg = 1, Segments[1]
    for I = 1, Count do
        Seg, Index = Segments[I], I
        if Distance <= Seg.Finish + 1e-6 then break end
    end
    local Length = Seg.Finish - Seg.Start
    local T = Length > 0 and (Distance - Seg.Start) / Length or 0
    if T < 0 then T = 0 elseif T > 1 then T = 1 end
    local Pos = { X = Seg.AX + Seg.DX * T, Y = Seg.AY + Seg.DY * T, Z = Seg.AZ + Seg.DZ * T }
    local TX, TY = Seg.Cos, Seg.Sin
    if Distance <= Seg.Start + 1e-4 and Index > 1 then
        local Prev = Segments[Index - 1]
        TX, TY = Prev.Cos + TX, Prev.Sin + TY
    elseif Distance >= Seg.Finish - 1e-4 and Index < Count then
        local Next = Segments[Index + 1]
        TX, TY = TX + Next.Cos, TY + Next.Sin
    end
    local Len = math.sqrt(TX * TX + TY * TY)
    if Len > 1e-9 then TX, TY = TX / Len, TY / Len else TX, TY = Seg.Cos, Seg.Sin end
    return Pos, TX, TY
end

-- 偏移路径逐段复核胶囊净空，任何一段不合格都退回中心线。
local function BuildVisitorRoute(Path, Offset, MergeLength, Grid)
    local Base = BuildRouteFromPoints(Path)
    if not Offset or Offset == 0 or Base.Length <= 0 or not Grid then return Base end
    local Ramp = math.min(tonumber(MergeLength) or 0, Base.Length * 0.5)
    if Ramp <= 0 then return Base end
    local Distances = {}
    local function AddDistance(D)
        if D > 0 and D < Base.Length then Distances[#Distances + 1] = D end
    end
    AddDistance(Ramp * 0.5)
    AddDistance(Ramp)
    AddDistance(Base.Length - Ramp)
    AddDistance(Base.Length - Ramp * 0.5)
    for I = 1, #Base.Segments do
        local Seg = Base.Segments[I]
        AddDistance(Seg.Start)
        AddDistance(Seg.Finish)
    end
    table.sort(Distances)
    local Unique = {}
    for I = 1, #Distances do
        if not Unique[#Unique] or Distances[I] - Unique[#Unique] > 1e-4 then
            Unique[#Unique + 1] = Distances[I]
        end
    end
    local Shifted = {}
    local function AddShifted(D)
        local Pos, TX, TY = CenterlineSample(Base, D)
        local T = math.min(D, Base.Length - D) / Ramp
        if T < 0 then T = 0 elseif T > 1 then T = 1 end
        local Shift = Offset * T * T * (3 - 2 * T)
        Shifted[#Shifted + 1] = { X = Pos.X - TY * Shift, Y = Pos.Y + TX * Shift, Z = Pos.Z }
    end
    AddShifted(0)
    for I = 1, #Unique do AddShifted(Unique[I]) end
    AddShifted(Base.Length)
    for I = 2, #Shifted do
        if not Grid:SegmentValid(Shifted[I - 1], Shifted[I]) then return Base end
    end
    return BuildRouteFromPoints(Shifted)
end

local function RouteTransformAt(Route, Entry, Distance)
    local Segments = Route.Segments
    local Count = #Segments
    local Index = Entry.Segment or 1
    if Index < 1 then Index = 1 elseif Index > Count then Index = Count end
    while Index < Count and Distance >= Segments[Index].Finish do Index = Index + 1 end
    while Index > 1 and Distance < Segments[Index].Start do Index = Index - 1 end
    Entry.Segment = Index
    local Seg = Segments[Index]
    local T = (Distance - Seg.Start) / (Seg.Finish - Seg.Start)
    if T < 0 then T = 0 elseif T > 1 then T = 1 end
    local P = Entry.WalkLocation
    P.X, P.Y, P.Z = Seg.AX + Seg.DX * T, Seg.AY + Seg.DY * T, Seg.AZ + Seg.DZ * T
    local R = Entry.WalkFacing
    R.Pitch, R.Roll, R.Yaw = 0, 0, Seg.Yaw - 90
    return P, R
end

local function SetEntryPosition(Entry, Location)
    local P = Entry.Position
    P.X, P.Y, P.Z = Location.X, Location.Y, Location.Z
end

local function GetDisplayGeometry(Display)
    if not UGCObjectUtility.IsObjectValid(Display) then return end
    local Mesh = Display.GetDisplayMesh and Display:GetDisplayMesh()
    if Mesh and UGCObjectUtility.IsObjectValid(Mesh) then
        local Center, Extent = Mesh:GetBoundsOirgin(), Mesh:GetBoundsBoxExtent()
        if Center and Extent and Extent.X and Extent.Y and Extent.X > 0 and Extent.Y > 0 then
            local ExtentZ = Extent.Z or 0
            return {
                MinX = Center.X - Extent.X, MaxX = Center.X + Extent.X,
                MinY = Center.Y - Extent.Y, MaxY = Center.Y + Extent.Y,
                MinZ = Center.Z - ExtentZ, MaxZ = Center.Z + ExtentZ,
                TargetX = Center.X, TargetY = Center.Y,
            }
        end
    end
    local Box = Display.Box
    if Box and UGCObjectUtility.IsObjectValid(Box) then
        local Center = Box.K2_GetComponentLocation and Box:K2_GetComponentLocation()
            or UGCActorComponentUtility.GetActorLocation(Display)
        local Extent = Box.GetScaledBoxExtent and Box:GetScaledBoxExtent() or nil
        if Center and Extent then
            return {
                MinX = Center.X - Extent.X, MaxX = Center.X + Extent.X,
                MinY = Center.Y - Extent.Y, MaxY = Center.Y + Extent.Y,
                MinZ = Center.Z - Extent.Z, MaxZ = Center.Z + Extent.Z,
                TargetX = Center.X, TargetY = Center.Y,
            }
        end
    end
end

local function GetGroundRange(self, Entrance, Exit, Displays)
    local MinZ, MaxZ
    local function AddZ(Z)
        if not IsFiniteNumber(Z) then return end
        if not MinZ or Z < MinZ then MinZ = Z end
        if not MaxZ or Z > MaxZ then MaxZ = Z end
    end
    AddZ(Entrance.Z)
    AddZ(Exit.Z)
    for Index = 1, #Displays do
        local Geom = GetDisplayGeometry(Displays[Index])
        if Geom then
            AddZ(Geom.MinZ)
            AddZ(Geom.MaxZ)
        end
    end
    local Territory = self.Territory
    local Box = Territory and Territory.Box
    if Box and UGCObjectUtility.IsObjectValid(Box) then
        local Center = Box.K2_GetComponentLocation and Box:K2_GetComponentLocation()
        local Extent = Box.GetScaledBoxExtent and Box:GetScaledBoxExtent()
        if Center and Extent then
            AddZ(Center.Z - Extent.Z)
            AddZ(Center.Z + Extent.Z)
        end
    end
    if not MinZ then return nil end
    return MaxZ + NavGroundTopPad, MinZ - NavGroundBottomPad
end

local function GetIgnoredActors(self)
    local Ignored = {}
    local PawnClass = UGCObjectUtility.FindClass("Pawn")
    if UGCObjectUtility.IsObjectValid(PawnClass) then
        for _, Pawn in ipairs(UGCActorComponentUtility.GetAllActorsOfClass(self, PawnClass) or {}) do
            if UGCObjectUtility.IsObjectValid(Pawn) then Ignored[#Ignored + 1] = Pawn end
        end
    else
        local Pawn = UGCGameSystem.GetLocalPlayerPawn()
        if UGCObjectUtility.IsObjectValid(Pawn) then Ignored[#Ignored + 1] = Pawn end
    end
    return Ignored
end

local function CaptureLayout(self)
    local Territory = self.Territory
    if not UGCObjectUtility.IsObjectValid(Territory) then return nil end
    local Configured = Territory.GetConfiguredDisplayTables and Territory:GetConfiguredDisplayTables() or {}
    local List = {}
    for Index = 1, #Configured do List[Index] = Configured[Index] end
    local Bounds = Territory.TerritoryBounds
    if type(Bounds) ~= "table" and Territory.RefreshTerritoryBounds then
        Bounds = Territory:RefreshTerritoryBounds()
    end
    if type(Bounds) ~= "table" then Bounds = nil end
    return {
        Level = Territory.Level or Territory.LayoutLevel,
        List = List,
        Bounds = Bounds and {
            MinX = Bounds.MinX, MaxX = Bounds.MaxX, MinY = Bounds.MinY, MaxY = Bounds.MaxY,
        } or nil,
    }
end

local function SameLayout(A, B)
    if not A or not B or A.Level ~= B.Level then return false end
    if #A.List ~= #B.List then return false end
    for Index = 1, #A.List do
        if A.List[Index] ~= B.List[Index] then return false end
    end
    local AB, BB = A.Bounds, B.Bounds
    if not AB or not BB then return AB == BB end
    return AB.MinX == BB.MinX and AB.MaxX == BB.MaxX and AB.MinY == BB.MinY and AB.MaxY == BB.MaxY
end

-- 站位需不低于展台基座且安全半径内连续支撑，周边更高处视为展台几何。
local function HasStationSupport(Grid, Ix, Iy, Z, Geom)
    if IsFiniteNumber(Geom.MinZ) and Z < Geom.MinZ - NavMaxRise then return false end
    local Step = Grid.step
    local Reach = math.floor(VisitorSpacing / Step + 1e-6)
    local Radius2 = VisitorSpacing * VisitorSpacing + 1e-6
    for DY = -Reach, Reach do
        for DX = -Reach, Reach do
            local OX, OY = DX * Step, DY * Step
            if OX * OX + OY * OY <= Radius2 then
                local H = Grid:CellHeight(Ix + DX, Iy + DY)
                if not H or H < Z - StationHeightTolerance then return false end
            end
        end
    end
    return true
end

local function BuildStations(Grid, Displays)
    local Cache = {}
    local Range = StationMaxGap + NavStep
    local MinGap2 = StationMinGap * StationMinGap - 1e-6
    local MaxGap2 = StationMaxGap * StationMaxGap
    for Index = 1, #Displays do
        local Display = Displays[Index]
        local Key = GameData.GetDisplayName(Display)
        local Geom = GetDisplayGeometry(Display)
        if Key and Geom then
            local Candidates = {}
            local MinIx = math.max(0, math.floor((Geom.MinX - Range - Grid.minX) / Grid.step))
            local MaxIx = math.min(Grid.cols - 1, math.ceil((Geom.MaxX + Range - Grid.minX) / Grid.step))
            local MinIy = math.max(0, math.floor((Geom.MinY - Range - Grid.minY) / Grid.step))
            local MaxIy = math.min(Grid.rows - 1, math.ceil((Geom.MaxY + Range - Grid.minY) / Grid.step))
            for Iy = MinIy, MaxIy do
                for Ix = MinIx, MaxIx do
                    if Grid:IsReachable(Ix, Iy) then
                        local Point = Grid:NodePoint(Ix, Iy)
                        if Point then
                            local DX = 0
                            if Point.X < Geom.MinX then DX = Geom.MinX - Point.X
                            elseif Point.X > Geom.MaxX then DX = Point.X - Geom.MaxX end
                            local DY = 0
                            if Point.Y < Geom.MinY then DY = Geom.MinY - Point.Y
                            elseif Point.Y > Geom.MaxY then DY = Point.Y - Geom.MaxY end
                            local Gap2 = DX * DX + DY * DY
                            if Gap2 >= MinGap2 and Gap2 <= MaxGap2 and HasStationSupport(Grid, Ix, Iy, Point.Z, Geom) then
                                local Gap = math.sqrt(Gap2)
                                local Row = math.floor((Gap - StationMinGap) / StationRowSpacing) + 1
                                if Row < 1 then Row = 1 elseif Row > StationMaxRow then Row = StationMaxRow end
                                Candidates[#Candidates + 1] = {
                                    Location = Point, Row = Row, Gap = Gap, Order = Iy * Grid.cols + Ix,
                                    TargetX = Geom.TargetX, TargetY = Geom.TargetY,
                                }
                            end
                        end
                    end
                end
            end
            table.sort(Candidates, function(A, B)
                if A.Row ~= B.Row then return A.Row < B.Row end
                if A.Gap ~= B.Gap then return A.Gap < B.Gap end
                return A.Order < B.Order
            end)
            local Kept = {}
            local Spacing2 = VisitorSpacing * VisitorSpacing
            for I = 1, #Candidates do
                local P = Candidates[I]
                local Clear = true
                for J = 1, #Kept do
                    local DX = P.Location.X - Kept[J].Location.X
                    local DY = P.Location.Y - Kept[J].Location.Y
                    if DX * DX + DY * DY < Spacing2 then Clear = false; break end
                end
                if Clear then Kept[#Kept + 1] = P end
            end
            if #Kept > 0 then Cache[Key] = Kept end
        end
    end
    return Cache
end

local function GetDisplays(self)
    if UGCGameSystem.IsServer() then return end
    if not UGCObjectUtility.IsObjectValid(self.Territory) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if UGCObjectUtility.IsObjectValid(PC) then return PC.YX_DisplayTableComponent end
end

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
    local TX, TY = Point.TargetX, Point.TargetY
    if UGCObjectUtility.IsObjectValid(Treasure) then
        local Target = UGCActorComponentUtility.GetActorLocation(Treasure)
        if Target then TX, TY = Target.X, Target.Y end
    end
    if not TX or not TY then return end
    local Rotation = VisitorFacing({
        Pitch = 0, Roll = 0,
        Yaw = math.deg(Atan2(TY - Point.Location.Y, TX - Point.Location.X)),
    })
    local Visit = {
        Visitor = Entry.Visitor, Point = Point, Treasure = Treasure, DisplayName = Treasure.DisplayTableName,
        Changed = Treasure.VisitTargetChanged,
        Location = Point.Location,
        Rotation = Rotation,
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

function YX_VisitorManager:GetAvailableVisitPoints(Display, Displays, Available)
    if UGCGameSystem.IsServer() then return end
    if type(Available) ~= "table" then return end
    VectorHelper.ArrayClear(Available)
    if not UGCObjectUtility.IsObjectValid(Display) then return Available end
    local Key = GameData.GetDisplayName(Display)
    local Points = Key and self.StationCache and self.StationCache[Key]
    if not Points or #Points == 0 then return Available end
    if not UGCObjectUtility.IsObjectValid(Displays) then return Available end
    local Treasure = Displays:GetDisplayedTreasure(Display)
    if not Treasure or not Treasure.VisitTargetChanged then return Available end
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

    -- 前几排优先，仅给新游客分配空位。
    for Row = 1, StationMaxRow do
        for _, Point in ipairs(Points) do
            if Point.Row == Row and not Point.Reservation and HasVisitSpace(self, Point) then
                Available[#Available + 1] = Point
            end
        end
        if #Available > 0 then break end
    end
    return Available, Treasure, Limit
end

local function ClearOptions(Options)
    for Index = #Options, 1, -1 do
        local Choice = Options[Index]
        Choice.Treasure = nil
        VectorHelper.ArrayClear(Choice.Points)
        Options[Index] = nil
    end
end

local function PickAppearance(Manager)
    if UGCGameSystem.IsServer() then return end
    local Choices = Manager.AppearanceChoices
    if #Choices == 1 then return Choices[1] end
    local Roll = math.random() * Choices[#Choices].Threshold
    for _, Choice in ipairs(Choices) do
        if Roll < Choice.Threshold then return Choice end
    end
    return Choices[#Choices]
end

local function TakeVisitor(Manager, Pool)
    if UGCGameSystem.IsServer() then return end
    while #Pool > 0 do
        local Visitor = table.remove(Pool)
        Manager.PooledCount = Manager.PooledCount - 1
        if UGCObjectUtility.IsObjectValid(Visitor) then return Visitor end
    end
end

-- All appearances share the original actor budget, including idle visitors.
local function MakePoolSpace(Manager)
    if UGCGameSystem.IsServer() then return end
    if #Manager.VisitorMembers + Manager.PooledCount < Manager.MaxVisitors then return end
    local Largest
    for _, Choice in ipairs(Manager.AppearanceChoices) do
        if not Largest or #Choice.Pool > #Largest then Largest = Choice.Pool end
    end
    local Visitor = TakeVisitor(Manager, Largest)
    if Visitor then Visitor:K2_DestroyActor() end
end

local function ScheduleVisit(Waiting, Entry)
    local Visit = Entry.Visit
    Entry.WakeAt = math.min(Visit.NextBubbleAt or Visit.LeaveAt, Visit.LeaveAt)
    local Index = #Waiting + 1
    while Index > 1 and Waiting[Index - 1].WakeAt < Entry.WakeAt do
        Index = Index - 1
    end
    table.insert(Waiting, Index, Entry)
end

local function TryTreasureBubble(Entry, Now)
    if UGCGameSystem.IsServer() then return end
    local Treasure = Entry.Visit.Treasure
    local Config = VisitorConfig(Treasure)
    if Config then Entry.Visitor:TryVisitBubble(Now, Treasure, Config.LineGroup) end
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

local function ContinueTour(self, Entry, Origin)
    if UGCGameSystem.IsServer() then return end
    local Displays = Entry.Remaining > 0 and GetDisplays(self)
    local Best, Treasure, Shortest
    if Displays and UGCObjectUtility.IsObjectValid(Displays)
        and UGCObjectUtility.IsObjectValid(self.Territory) then
        for _, Display in ipairs(self.Territory:GetConfiguredDisplayTables()) do
            if UGCObjectUtility.IsObjectValid(Display) and not Entry.Seen[GameData.GetDisplayName(Display)] then
                local Points, Target = self:GetAvailableVisitPoints(Display, Displays, self.NextPoints)
                for _, Point in ipairs(Points) do
                    local Distance = DistanceSquared2D(Origin, Point.Location)
                    if not Shortest or Distance < Shortest then
                        Best, Treasure, Shortest = Point, Target, Distance
                    end
                end
            end
        end
    end
    if self.NextPoints then VectorHelper.ArrayClear(self.NextPoints) end
    Entry.Visit = nil
    if Best and self:BeginVisitLeg(Entry, Best, Treasure, Origin) then return end
    if not self:BeginExitLeg(Entry, Origin) then self:FadeEntryInPlace(Entry) end
end

function YX_VisitorManager:OnLayoutChanged(Level)
    if UGCGameSystem.IsServer() then return end
    if not UGCObjectUtility.IsObjectValid(self.Territory) then return end
    local Key = CaptureLayout(self)
    if not self.PlayReady then
        self.ActiveLayoutKey = Key
        return
    end
    if SameLayout(Key, self.ActiveLayoutKey) then return end
    self.ActiveLayoutKey = Key
    self:ResetNavigation()
    if self.VisitorMembers then self:BeginRebuild() end
end

function YX_VisitorManager:BindLayoutDelegate()
    local Territory = self.Territory
    local Delegate = UGCObjectUtility.IsObjectValid(Territory) and Territory.LayoutChangedDelegate or nil
    if Delegate == self.LayoutDelegate then return end
    self:UnbindLayoutDelegate()
    if Delegate then
        Delegate:Add(self.OnLayoutChanged, self)
        self.LayoutDelegate = Delegate
    end
end

function YX_VisitorManager:UnbindLayoutDelegate()
    if self.LayoutDelegate then
        self.LayoutDelegate:Remove(self.OnLayoutChanged, self)
        self.LayoutDelegate = nil
    end
end

function YX_VisitorManager:ResetNavigation()
    self.NavBuild = nil
    self.NavGrid = nil
    self.NavReady = false
    self.StationCache = nil
    self.NavEntrance = nil
    self.NavEntranceFacing = nil
    self.NavExit = nil
end

function YX_VisitorManager:FailNavigation(Reason)
    self:ResetNavigation()
    ugcprint("[YX_VisitorManager] 游客导航不可用: " .. tostring(Reason))
    return false
end

function YX_VisitorManager:BeginNavigationBuild()
    self.NavBuild = nil
    local Territory = self.Territory
    if not UGCObjectUtility.IsObjectValid(Territory) then return false end
    local Entrance, Exit = self.Entrance, self.Exit
    if not UGCObjectUtility.IsObjectValid(Entrance) or not UGCObjectUtility.IsObjectValid(Exit) then
        return self:FailNavigation("缺少 Entrance/Exit 箭头")
    end
    local EntranceLoc = Entrance:K2_GetComponentLocation()
    local ExitLoc = Exit:K2_GetComponentLocation()
    local EntranceRot = Entrance:K2_GetComponentRotation()
    if not EntranceLoc or not ExitLoc or not EntranceRot then
        return self:FailNavigation("Entrance/Exit 位置无效")
    end
    local Bounds = Territory.TerritoryBounds
    if type(Bounds) ~= "table" and Territory.RefreshTerritoryBounds then
        Bounds = Territory:RefreshTerritoryBounds()
    end
    if type(Bounds) ~= "table" or not IsFiniteNumber(Bounds.MinX) or not IsFiniteNumber(Bounds.MaxX)
        or not IsFiniteNumber(Bounds.MinY) or not IsFiniteNumber(Bounds.MaxY) then
        return self:FailNavigation("领地范围无效")
    end
    local BaseBounds = Territory.ReadLayoutBounds and Territory:ReadLayoutBounds(Territory.Box)
    if type(BaseBounds) ~= "table" or not IsFiniteNumber(BaseBounds.MinX) or not IsFiniteNumber(BaseBounds.MaxX)
        or not IsFiniteNumber(BaseBounds.MinY) or not IsFiniteNumber(BaseBounds.MaxY) then
        return self:FailNavigation("领地一级范围无效")
    end
    -- 按一级边界中心选边并加对应边增量，不修改箭头组件，降级或重建不累计。
    local CenterX = (BaseBounds.MinX + BaseBounds.MaxX) * 0.5
    local CenterY = (BaseBounds.MinY + BaseBounds.MaxY) * 0.5
    local function LayoutPoint(Location)
        local X = Location.X
        if Location.X <= CenterX then
            X = X + (Bounds.MinX - BaseBounds.MinX)
        else
            X = X + (Bounds.MaxX - BaseBounds.MaxX)
        end
        local Y = Location.Y
        if Location.Y <= CenterY then
            Y = Y + (Bounds.MinY - BaseBounds.MinY)
        else
            Y = Y + (Bounds.MaxY - BaseBounds.MaxY)
        end
        return { X = X, Y = Y, Z = Location.Z }
    end
    local EntrancePoint = LayoutPoint(EntranceLoc)
    local ExitPoint = LayoutPoint(ExitLoc)
    local MinX = math.min(Bounds.MinX, EntrancePoint.X, ExitPoint.X) - NavStep
    local MaxX = math.max(Bounds.MaxX, EntrancePoint.X, ExitPoint.X) + NavStep
    local MinY = math.min(Bounds.MinY, EntrancePoint.Y, ExitPoint.Y) - NavStep
    local MaxY = math.max(Bounds.MaxY, EntrancePoint.Y, ExitPoint.Y) + NavStep
    local Displays = {}
    local Configured = Territory.GetConfiguredDisplayTables and Territory:GetConfiguredDisplayTables() or {}
    for Index = 1, #Configured do
        if UGCObjectUtility.IsObjectValid(Configured[Index]) then Displays[#Displays + 1] = Configured[Index] end
    end
    local Top, Bottom = GetGroundRange(self, EntrancePoint, ExitPoint, Displays)
    if not Top or not Bottom or Bottom >= Top then return self:FailNavigation("地面高度范围无效") end
    local Sample, Clear = Nav.NewClientQueries({
        WorldContext = self,
        GroundTopZ = Top, GroundBottomZ = Bottom,
        CapsuleRadius = NavCapsuleRadius, CapsuleHalfHeight = NavCapsuleHalfHeight,
        IgnoreActors = GetIgnoredActors(self),
    })
    if not Sample or not Clear then return self:FailNavigation("导航查询初始化失败") end
    local Grid = Nav.New(MinX, MinY, MaxX, MaxY, NavStep, NavMaxRise, Sample, Clear, VisitorSpacing, StationHeightTolerance)
    if not Grid then return self:FailNavigation("导航网格参数无效") end
    if Grid.total <= 0 or Grid.total > NavMaxCells then return self:FailNavigation("导航网格范围过大") end
    self.NavBuild = {
        Grid = Grid, Stage = "Sample", Displays = Displays,
        Entrance = EntrancePoint, Exit = ExitPoint,
        EntranceFacing = VisitorFacing(EntranceRot),
    }
    return true
end

function YX_VisitorManager:AdvanceNavigation()
    local Build = self.NavBuild
    if not Build then return end
    if Build.Stage == "Sample" then
        if Build.Grid:Build(NavSampleBatch) then
            if not Build.Grid:PrepareReachable(Build.Entrance) then
                self:FailNavigation("入口无法连接网格")
                return
            end
            Build.Stage = "Connect"
        end
        return
    end
    if Build.Stage == "Connect" then
        if Build.Grid:ExpandReachable(NavConnectivityBatch) then
            local Ix, Iy = Build.Grid:Connect(Build.Exit)
            if not Ix or not Build.Grid:IsReachable(Ix, Iy) then
                self:FailNavigation("出口不可达")
                return
            end
            Build.Stage = "Stations"
        end
        return
    end
    self.NavGrid = Build.Grid
    self.StationCache = BuildStations(Build.Grid, Build.Displays)
    self.NavEntrance = Build.Entrance
    self.NavEntranceFacing = Build.EntranceFacing
    self.NavExit = Build.Exit
    self.NavBuild = nil
    self.NavReady = true
end

function YX_VisitorManager:BindTerritory(Territory)
    if UGCGameSystem.IsServer() then return end
    if Territory == self.Territory then return end
    self:UnbindLayoutDelegate()
    if self.VisitorMembers then self:UnloadVisitorMembers() end
    self:ResetNavigation()
    self.Territory = Territory
    self.ActiveLayoutKey = nil
    if not UGCObjectUtility.IsObjectValid(Territory) then return end
    self:BindLayoutDelegate()
    self.ActiveLayoutKey = CaptureLayout(self)
    if self.PlayReady and self.AppearanceChoices then
        UpdateVisitorDistance(self, PlayerLocation())
    end
end

function YX_VisitorManager:BeginRebuild()
    self.Rebuilding = true
    self.NextSpawn = nil
    self.Walking, self.Waiting, self.VisitCells = {}, {}, {}
    for _, Entry in ipairs(self.VisitorMembers) do
        self:FadeEntryInPlace(Entry)
    end
    self:BeginNavigationBuild()
end

function YX_VisitorManager:FadeEntryInPlace(Entry)
    if UGCGameSystem.IsServer() then return end
    if Entry.Dying then return end
    self:ReleaseVisitPoint(Entry.Visit)
    Entry.Visit = nil
    Entry.Route = nil
    if UGCObjectUtility.IsObjectValid(Entry.Visitor) then Entry.Visitor:StopVisitBubble() end
    local Progress = Entry.Progress or 0
    if Progress < 0 then Progress = 0 elseif Progress > 1 then Progress = 1 end
    local Now = UGCGameSystem.GetTimeSeconds(self)
    local Duration = 0
    if Progress < 1 then Duration = math.max(0.05, (self.ExitSeconds or 0.05) * (1 - Progress)) end
    Entry.Dying = { StartProgress = Progress, Duration = Duration, StartTime = Now }
    if self.Walking then VectorHelper.ArrayRemoveValue(self.Walking, Entry) end
    if self.Waiting then
        if self.Waiting[#self.Waiting] == Entry then
            table.remove(self.Waiting)
        else
            VectorHelper.ArrayRemoveValue(self.Waiting, Entry)
        end
    end
    self.Dying = self.Dying or {}
    self.Dying[#self.Dying + 1] = Entry
end

function YX_VisitorManager:UpdateDying(Now)
    local Dying = self.Dying
    if not Dying or #Dying == 0 then return end
    for Index = #Dying, 1, -1 do
        local Entry = Dying[Index]
        local Done = false
        if not UGCObjectUtility.IsObjectValid(Entry.Visitor) then
            Done = true
        else
            local State = Entry.Dying
            if State.Duration <= 0 or State.StartProgress >= 1 then
                Done = true
            else
                local Alpha = math.min(1, (Now - State.StartTime) / State.Duration)
                local Progress = State.StartProgress + (1 - State.StartProgress) * Alpha
                if Progress > 1 then Progress = 1 end
                ApplyDissolve(Entry, Progress)
                if Alpha >= 1 then Done = true end
            end
        end
        if Done then
            table.remove(Dying, Index)
            VectorHelper.ArrayRemoveValue(self.VisitorMembers, Entry)
            self:RecycleVisitor(Entry)
        end
    end
end

function YX_VisitorManager:BeginVisitLeg(Entry, Point, Treasure, Origin)
    if UGCGameSystem.IsServer() then return end
    if not self.NavReady or not self.NavGrid or Entry.Visit then return false end
    local Path = self.NavGrid:FindPath(Origin, Point.Location)
    if not Path then return false end
    local Visit = self:ReserveVisitPoint(Entry, Point, Treasure)
    if not Visit then return false end
    Entry.Visit = Visit
    Entry.Route = BuildVisitorRoute(Path, Entry.Offset, self.MergeLength, self.NavGrid)
    Entry.RouteType = "Visit"
    Entry.Distance, Entry.Segment = 0, 1
    return true
end

function YX_VisitorManager:BeginExitLeg(Entry, Origin)
    if UGCGameSystem.IsServer() then return end
    if not self.NavReady or not self.NavGrid or not self.NavExit then return false end
    local Path = self.NavGrid:FindPath(Origin, self.NavExit)
    if not Path then return false end
    Entry.Visit = nil
    Entry.Route = BuildVisitorRoute(Path, Entry.Offset, self.MergeLength, self.NavGrid)
    Entry.RouteType = "Exit"
    Entry.Distance, Entry.Segment = 0, 1
    return true
end

function YX_VisitorManager:PlanVisit(Entry, Options)
    if UGCGameSystem.IsServer() then return end
    if #Options == 0 or math.random() < self.PassChance then return false end
    local Choice = VectorHelper.GetRandomValueByTable(Options)
    if not Choice then return false end
    local Point = VectorHelper.GetRandomValueByTable(Choice.Points)
    if not Point then return false end
    local Origin = Entry.Position or self.NavEntrance
    if not Origin then return false end
    if self:BeginVisitLeg(Entry, Point, Choice.Treasure, Origin) then
        Entry.Seen = {}
        Entry.Remaining = math.random(self.MinVisitCount, self.MaxVisitCount)
        return true
    end
    return false
end

function YX_VisitorManager:LeaveVisit(Entry)
    if UGCGameSystem.IsServer() then return end
    local Visit = Entry.Visit
    if not Visit or Visit.Leaving then return end
    Visit.Leaving = true
    local WaitingAtStation = Visit.LeaveAt ~= nil
    self:ReleaseVisitPoint(Visit)
    if WaitingAtStation then
        if self.Waiting[#self.Waiting] == Entry then
            table.remove(self.Waiting)
        else
            VectorHelper.ArrayRemoveValue(self.Waiting, Entry)
        end
        self.Walking[#self.Walking + 1] = Entry
        if UGCObjectUtility.IsObjectValid(Entry.Visitor) then Entry.Visitor:StartWalking() end
    end
    Visit.LeaveAt, Visit.NextBubbleAt = nil, nil
    Entry.Visit = nil
    local Origin = Entry.Position or Visit.Location
    ContinueTour(self, Entry, Origin)
end

function YX_VisitorManager:RecycleVisitor(Entry)
    if UGCGameSystem.IsServer() then return end
    self:ReleaseVisitPoint(Entry.Visit)
    Entry.Visit = nil
    Entry.Route, Entry.RouteType = nil, nil
    local Visitor = Entry.Visitor
    if UGCObjectUtility.IsObjectValid(Visitor) then
        Visitor:SetPooled(true)
        local Pool = Entry.Appearance and Entry.Appearance.Pool
        if Pool then
            Pool[#Pool + 1] = Visitor
            self.PooledCount = self.PooledCount + 1
        end
    end
end

function YX_VisitorManager:TrySpawnVisitor()
    if UGCGameSystem.IsServer() then return end
    if not self.VisitorMembers or not self.NavReady or not self.NavGrid
        or not self.NavEntrance or not self.NavEntranceFacing or self.Rebuilding then
        return
    end
    if #self.VisitorMembers >= self.MaxVisitors then return end
    local Territory = self.Territory
    if not UGCObjectUtility.IsObjectValid(Territory) then return end
    local Displays = GetDisplays(self)
    local Count, Options = 0, self.SpawnOptions
    local HasTreasure = false
    if UGCObjectUtility.IsObjectValid(Displays) then
        for _, Display in ipairs(Territory:GetConfiguredDisplayTables()) do
            local Index = #Options + 1
            local Choice = self.SpawnChoices[Index]
            if not Choice then
                Choice = { Points = {} }
                self.SpawnChoices[Index] = Choice
            end
            local Points, Treasure, Limit = self:GetAvailableVisitPoints(Display, Displays, Choice.Points)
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
    local Target = math.min(self.MaxVisitors, self.BaseCount + Count)
    if not HasTreasure or #self.VisitorMembers >= Target then
        ClearOptions(Options)
        return
    end

    local Start = self.NavEntrance
    local Facing = self.NavEntranceFacing
    local Appearance = PickAppearance(self)
    local Visitor = TakeVisitor(self, Appearance.Pool)
    if Visitor then
        Visitor:K2_SetActorLocationAndRotation(Start, Facing, false, nil, false)
        Visitor:SetPooled(false)
    else
        MakePoolSpace(self)
        Visitor = UGCActorComponentUtility.SpawnActor(self, Appearance.Class, Start, Facing,
            { X = 1, Y = 1, Z = 1 }, nil)
        if not UGCObjectUtility.IsObjectValid(Visitor) then
            ClearOptions(Options)
            return
        end
        Visitor:SetActorEnableCollision(false)
        Visitor:InitCrowdDissolve(self.BodyTemplate, self.HairTemplate, true)
    end
    local Entry = {
        Visitor = Visitor, Appearance = Appearance, Distance = 0,
        WalkFacing = { Pitch = 0, Roll = 0, Yaw = Facing.Yaw },
        WalkLocation = {},
        Position = { X = Start.X, Y = Start.Y, Z = Start.Z },
        WalkPhase = self.NextWalkPhase / WalkBatchCount,
        Speed = math.random(self.MinSpeed, self.MaxSpeed),
        Offset = math.random(-self.MaxOffset, self.MaxOffset),
        Entering = true, SpawnDistance = 0,
    }
    Entry.FadeInLength = Entry.Speed * (self.EntranceSeconds or 0.05)
    Entry.FadeOutLength = Entry.Speed * (self.ExitSeconds or 0.05)
    self.NextWalkPhase = (self.NextWalkPhase + 1) % WalkBatchCount
    ApplyDissolve(Entry, 1)
    local Planned = self:PlanVisit(Entry, Options)
    if not Planned then Planned = self:BeginExitLeg(Entry, Entry.Position) end
    ClearOptions(Options)
    if not Planned then
        self:RecycleVisitor(Entry)
        return Target - #self.VisitorMembers
    end
    self.VisitorMembers[#self.VisitorMembers + 1] = Entry
    self.Walking[#self.Walking + 1] = Entry
    Visitor:SetCrowdAnimationInterval(self.VisitorInterval)
    Visitor:StartWalking()
    return Target - #self.VisitorMembers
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
    self:ResetNavigation()
    if self.VisitorMembers then
        for Index = #self.VisitorMembers, 1, -1 do self:RecycleVisitor(self.VisitorMembers[Index]) end
    end
    self.Walking, self.Waiting, self.VisitCells = nil, nil, nil
    self.SpawnOptions, self.SpawnChoices, self.NextPoints = nil, nil, nil
    self.VisitorMembers, self.VisitorInterval = nil, nil
    self.Dying, self.Rebuilding, self.NextSpawn = nil, nil, nil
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
    self.Dying = {}
    self.NextWalkPhase = 0
    self.Rebuilding = false
    self.NextSpawn = nil
    self:ResetNavigation()
    self:BeginNavigationBuild()
    local Previous = UGCGameSystem.GetTimeSeconds(self)
    self.WalkTimer = UGCTimerUtility.CreateLuaTimer(0, function()
        if not UGCObjectUtility.IsObjectValid(self) or not self.WalkTimer then return end
        local Now = UGCGameSystem.GetTimeSeconds(self)
        local WalkClock = self.WalkHz and Now * self.WalkHz
        local Delta = Now - Previous
        Previous = Now
        if self.NavBuild then self:AdvanceNavigation() end
        self:UpdateDying(Now)
        local Walking = self.Walking
        for Index = #Walking, 1, -1 do
            local Entry = Walking[Index]
            if not UGCObjectUtility.IsObjectValid(Entry.Visitor) or self:MoveVisitor(Entry, Now, Delta * Entry.Speed, WalkClock) then
                table.remove(Walking, Index)
                VectorHelper.ArrayRemoveValue(self.VisitorMembers, Entry)
                self:RecycleVisitor(Entry)
            elseif Entry.Visit and Entry.Visit.LeaveAt then
                table.remove(Walking, Index)
                ScheduleVisit(self.Waiting, Entry)
            end
        end
        UpdateWaiting(self, Now)
        if self.Rebuilding and self.NavReady and #self.VisitorMembers == 0 then
            self.Rebuilding = false
            self.NextSpawn = Now
        end
        if self.NavReady and not self.Rebuilding then
            if not self.NextSpawn then self.NextSpawn = Now end
            if Now >= self.NextSpawn then
                self.NextSpawn = NextSpawnTime(Now, self:TrySpawnVisitor())
            end
        end
    end, true)
end

function YX_VisitorManager:ReceiveBeginPlay()
    YX_VisitorManager.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then return end
    self.PlayReady = true
    local Choices, Total = {}, 0
    for Class, Weight in pairs(self.VisitorAppearances or {}) do
        if Weight > 0 and UGCObjectUtility.IsObjectValid(Class) then
            Total = Total + Weight
            Choices[#Choices + 1] = { Class = Class, Threshold = Total, Pool = {} }
        end
    end
    if Total == 0 then return end
    self.AppearanceChoices, self.PooledCount = Choices, 0
    local Materials = self.DissolveMaterial
    if Materials and Materials:Num() >= 2 then
        self.BodyTemplate = Materials:Get(1)
        self.HairTemplate = Materials:Get(2)
        self.EntranceSeconds = math.max(0.05, self.DissolveInSeconds)
        self.ExitSeconds = math.max(0.05, self.DissolveOutSeconds)
    else
        ugcprint("[YX_VisitorManager] 未取得游客溶解配置，保留游客原材质")
    end
    if UGCObjectUtility.IsObjectValid(self.Territory) then
        self:BindLayoutDelegate()
        if not self.ActiveLayoutKey then self.ActiveLayoutKey = CaptureLayout(self) end
    end
    RegisterVisitors(self)
end

function YX_VisitorManager:MoveVisitor(Entry, Now, Step, WalkClock)
    if UGCGameSystem.IsServer() then return end
    local Route = Entry.Route
    if not Route then return true end
    local Length = Route.Length
    local Distance = Entry.Distance + Step
    local Evaluated = Distance > Length and Length or Distance
    if not Entry.FadeInLength then
        Entry.FadeInLength = Entry.Speed * (self.EntranceSeconds or 0.05)
        Entry.FadeOutLength = Entry.Speed * (self.ExitSeconds or 0.05)
    end
    local Desired = Entry.Progress or 0
    if Entry.Entering then
        local Travel = Evaluated - Entry.Distance
        if Travel > 0 then Entry.SpawnDistance = (Entry.SpawnDistance or 0) + Travel end
        local Alpha = 1 - Entry.SpawnDistance / Entry.FadeInLength
        if Alpha <= 0 then Alpha = 0; Entry.Entering = false end
        Desired = Alpha
    end
    if Entry.RouteType == "Exit" then
        local Remaining = Length - Evaluated
        if Remaining < Entry.FadeOutLength then
            local Alpha = 1 - Remaining / Entry.FadeOutLength
            if Alpha > Desired then Desired = Alpha end
        end
    end
    if Desired < 0 then Desired = 0 elseif Desired > 1 then Desired = 1 end
    ApplyDissolve(Entry, Desired)
    local Visit = Entry.Visit
    if Entry.RouteType == "Visit" and Visit and Distance >= Length then
        Entry.Distance = Length
        local Location, Rotation = Visit.Location, Visit.Rotation
        Entry.Visitor:K2_SetActorLocationAndRotation(Location, Rotation, false, nil, false)
        SetEntryPosition(Entry, Location)
        Entry.Visitor:StartVisiting()
        TryTreasureBubble(Entry, Now)
        Visit.NextBubbleAt = Now + self.BubbleInterval
        if Entry.Seen then Entry.Seen[Visit.DisplayName] = true end
        Entry.Remaining = (Entry.Remaining or 0) - 1
        local Duration = self.MinVisitSeconds + math.random() * (self.MaxVisitSeconds - self.MinVisitSeconds)
        Visit.LeaveAt = Now + Duration
        return
    end
    if Entry.RouteType == "Exit" and Distance >= Length then
        Entry.Distance = Length
        return true
    end
    Entry.Distance = Distance
    if WalkClock then
        local Slot = math.floor(WalkClock + Entry.WalkPhase)
        if Slot == Entry.WalkSlot then return end
        Entry.WalkSlot = Slot
    end
    local Location, Rotation = RouteTransformAt(Route, Entry, Distance)
    Entry.Visitor:K2_SetActorLocationAndRotation(Location, Rotation, false, nil, false)
    SetEntryPosition(Entry, Location)
end

function YX_VisitorManager:ReceiveEndPlay(Reason)
    UnregisterVisitors(self)
    self:UnbindLayoutDelegate()
    self:UnloadVisitorMembers()
    self:ResetNavigation()
    self.Territory, self.ActiveLayoutKey, self.PlayReady = nil, nil, false
    if self.AppearanceChoices then
        for _, Choice in ipairs(self.AppearanceChoices) do
            for _, Visitor in ipairs(Choice.Pool) do
                if UGCObjectUtility.IsObjectValid(Visitor) then Visitor:K2_DestroyActor() end
            end
        end
        self.AppearanceChoices, self.PooledCount = nil, nil
        self.BodyTemplate, self.HairTemplate = nil, nil
    end
    YX_VisitorManager.SuperClass.ReceiveEndPlay(self, Reason)
end

return YX_VisitorManager
