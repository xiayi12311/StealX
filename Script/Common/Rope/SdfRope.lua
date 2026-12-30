local Query = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainQuery")
local Delegate = require("common.Delegate")
local Rope = {}

local legacyLengths = {200,400,500,600,700,800,900,1000}
local voxelPath = "Asset/Blueprint/Voxel/"
local ropeClassPath = voxelPath .. "BP_SdfReturnRope.BP_SdfReturnRope_C"
-- 返程绳停用：生成、扫描与延迟检测入口保留旧代码但不执行，进洞盒登记与高速补判仍保留。

-- 仅供本模块使用，类引用随当前 GameState 缓存。
function Rope.GetRopeClass()
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return end
    if not UE.IsValid(game.SdfReturnRopeClass) then
        game.SdfReturnRopeClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(ropeClassPath))
    end
    return game.SdfReturnRopeClass
end

function Rope.GetMeshOption(source,index)
    local options = source.RopeMeshOptions
    if options then
        if index < 1 or index > options:Num() then return end
        local option = options:Get(index)
        if not option then return end
        -- OE 可以导出自定义结构的值，Lua 直接访问打包后的成员会返回 nil。
        local encoded = UGCStringTextUtility.ExportText(option)
        if type(encoded) ~= "string" then return end
        local length = tonumber(encoded:match("[,(]LengthCm[%w_]*%s*=%s*(%d+)"))
        local path = encoded:match("[,(]Mesh[%w_]*%s*=%s*StaticMesh'\"?(/[^\"']+)\"?'")
        if length and length > 0 and path then return length,path end
        return
    end
    -- 已经运行的 PIE 可能仍持有改版前的蓝图类。
    local legacy = source.RopeMeshes
    local length = legacyLengths[index]
    if not length or not legacy or index > legacy:Num() then return end
    local mesh = legacy:Get(index)
    if UE.IsValid(mesh) then return length,mesh end
end

-- 仅供本文件使用，读取各档绳索的配置长度。
function Rope.ReadMeshLengths(config)
    local options = config.RopeMeshOptions
    local count = options and options:Num() or #legacyLengths
    local lengths = {}
    for index = 1,count do
        local length = Rope.GetMeshOption(config,index)
        if length then lengths[#lengths+1] = {index=index,length=length} end
    end
    return lengths
end

-- 优先选择能覆盖距离的最短一档，否则使用最长一档。
function Rope.ChooseMeshLength(lengths,distance)
    local selected, longest
    for _, entry in ipairs(lengths) do
        if not longest or entry.length > longest.length then longest = entry end
        if entry.length >= distance and (not selected or entry.length < selected.length) then selected = entry end
    end
    return selected or longest
end

function Rope.BoxZRange(transform, extent, x, y, referenceZ)
    local point = KismetMathLibrary.InverseTransformLocation(transform, Vector.New(x,y,referenceZ))
    local above = KismetMathLibrary.InverseTransformLocation(transform, Vector.New(x,y,referenceZ + 1))
    local lo, hi = -math.huge, math.huge
    for _, axis in ipairs({"X","Y","Z"}) do
        local p, slope, half = point[axis], above[axis] - point[axis], extent[axis]
        if math.abs(slope) < 0.00001 then
            if math.abs(p) > half then return end
        else
            local a, b = (-half - p) / slope, (half - p) / slope
            lo, hi = math.max(lo, math.min(a,b)), math.min(hi, math.max(a,b))
        end
    end
    if lo <= hi then return referenceZ + lo, referenceZ + hi end
end

-- 新触发点落在已有绳的触发盒内就复用，避免同一个洞里堆多根绳。
function Rope.FindReusable(terrain,point,triggerTransform,triggerExtent)
    do return nil end
    local game = UGCGameSystem.GetGameState()
    local active = UE.IsValid(game) and game.SdfActiveRopes
    if not active then return end
    local terrainPath = UGCObjectUtility.GetObjectPathName(terrain)
    for _, actor in pairs(active) do
        if UE.IsValid(actor) and actor.SdfRopeTriggerTransform then
            -- Actor 不能直接比较，用对象路径判断是否同一地形。
            local ropeTerrain = actor.SdfRopeTerrain
            if UE.IsValid(ropeTerrain)
                and UGCObjectUtility.GetObjectPathName(ropeTerrain) == terrainPath
                and Rope.BoxZRange(actor.SdfRopeTriggerTransform,actor.SdfRopeTriggerExtent,
                    point.X,point.Y,point.Z) then
                return actor
            end
        end
    end
end

function Rope.Create(terrain, pawn, contact, triggerTransform, triggerExtent)
    do return false,"rope_disabled" end
    if not UGCGameSystem.IsServer() then return false end
    local anchor,reason,waitAt = Query.FindBottomAnchor(terrain,contact)
    if not anchor then return false,reason or "no_anchor",nil,waitAt end
    local class = terrain.ReturnRopeClass
    if not UE.IsValid(class) then return false,"return_rope_class_unavailable" end
    local defaults = UGCObjectUtility.GetClassDefaultObject(class)
    if not UE.IsValid(defaults) then return false,"return_rope_defaults_unavailable" end
    local lengths = Rope.ReadMeshLengths(defaults)
    local longest = Rope.ChooseMeshLength(lengths,math.huge)
    if not longest then return false,"no_valid_rope_mesh" end
    -- 绳索从触发点正上方的原始地表垂下，XY 与触发点一致；侧面进入时允许起点位于地形内部。
    local surfaceZ = Query.GetSurfaceHeight(terrain,contact.X,contact.Y)
    if not surfaceZ then return false,"surface_unavailable" end
    local surface = Vector.New(contact.X,contact.Y,surfaceZ)
    local start = Vector.New(surface.X,surface.Y,surface.Z-1)
    local limit = Vector.New(surface.X,surface.Y,surface.Z-longest.length-1)
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return false,"game_state_unavailable" end
    local ignored = {pawn}
    local volume = game:GetSpecialBlockingVolume()
    if volume then ignored[#ignored+1] = volume end
    local bHit, hit = UGCSceneQueryUtility.QueryByLineSingle(pawn,start,limit,
        ESceneQueryType.PlayerPawn,ignored,true)
    local bottom = bHit and hit and hit.bBlockingHit and hit.ImpactPoint.Z or limit.Z
    if surface.Z-bottom < 1 then return false,"no_clearance_below_anchor" end
    -- 绳子必须垂到洞底：选档只决定用哪个网格资源，长度不够时由绳索按 needLength 拉伸。
    local needLength = surface.Z-bottom
    local choice = Rope.ChooseMeshLength(lengths,needLength)
    local lowerPlane = Rope.BoxZRange(triggerTransform,triggerExtent,surface.X,surface.Y,surface.Z)
    if not lowerPlane then return false,"anchor_outside_trigger" end
    local top = math.min(surface.Z,lowerPlane)
    local minimum = math.max(bottom,top-math.max(1,terrain.InteractionHeightCm))
    if top <= minimum then return false,"no_interactable_rope_segment" end

    local actor = UGCActorComponentUtility.SpawnActor(terrain,class,surface,Rotator.New(0,0,0),Vector.New(1,1,1),nil)
    if not UE.IsValid(actor) then return false,"spawn_failed" end
    if not actor.InitializeSdfRope then
        actor:K2_DestroyActor()
        actor = nil
        return false,"rope_script_unavailable"
    end
    local active = game.SdfActiveRopes or {}
    game.SdfActiveRopes = active
    game.SdfRopeSerial = (game.SdfRopeSerial or 0) + 1
    actor:InitializeSdfRope(game.SdfRopeSerial,terrain,contact,
        choice.index,math.max(1,terrain.InteractionRadiusCm),top,minimum,needLength)
    -- 保留服务端实际下探的绳底，交互范围下界 minimum 可能比它高。
    actor.SdfRopeBottom = Vector.New(surface.X,surface.Y,bottom)
    actor.SdfRopeTriggerTransform, actor.SdfRopeTriggerExtent = triggerTransform,triggerExtent
    active[game.SdfRopeSerial] = actor
    if terrain.bEnablePassageCheck then Query.RegisterPassage(terrain,game.SdfRopeSerial,contact) end
    return true,nil,actor
end

-- 同一关卡实例可能由不同的 Lua 对象包装。
function Rope.BelongsToTerrain(actor,terrain)
    if not UGCGameSystem.IsServer() then return false end
    local owner = UE.IsValid(actor) and actor.SdfRopeTerrain
    return UE.IsValid(owner) and UE.IsValid(terrain) and (owner == terrain
        or UGCObjectUtility.GetObjectPathName(owner) == UGCObjectUtility.GetObjectPathName(terrain))
end

function Rope.GetSerial(actor)
    if not UGCGameSystem.IsServer() then return end
    local info = UE.IsValid(actor) and actor.SdfRopeInfo
    return info and info.serial
end

-- 绳索射线没有命中时 minimum 可落在地板下。引导使用洞底路线高度，交互和传送仍由原逻辑判定。
function Rope.GetGuideLocation(actor,floorZ)
    local info = UE.IsValid(actor) and actor.SdfRopeInfo
    if not info or not info.minimum or info.minimum > info.top or not floorZ then return end
    local p = actor:K2_GetActorLocation()
    local z = math.max(info.minimum,math.min(floorZ,info.top))
    return Vector.New(p.X,p.Y,z),info.radius
end

function Rope.Unregister(actor)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    local active = UE.IsValid(game) and game.SdfActiveRopes
    local info = actor.SdfRopeInfo
    local serial = info and info.serial
    if active and serial and active[serial] == actor then
        active[serial] = nil
        if actor.SdfRopeTerrain then Query.UnregisterPassage(actor.SdfRopeTerrain,serial) end
        Rope.Notify("removed",actor,serial)
    end
    actor.SdfRopeTerrain = nil
end

function Rope.Destroy(actor)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(actor) then return end
    Rope.Unregister(actor)
    actor:K2_DestroyActor()
    actor = nil
end

-- 仅供本模块使用。区域刷新或 GM 清绳时，取消同一范围内尚未生成的请求。
function Rope.CancelEntries(game,area)
    if not UGCGameSystem.IsServer() or not UE.IsValid(game) then return end
    for zone in pairs(game.SdfEntryZones or {}) do
        local terrain = zone.terrain
        if UE.IsValid(terrain) and (not area or area:IsPointInside(terrain:K2_GetActorLocation())) then
            terrain.SdfRopeEntries = nil
        end
    end
end

-- 仅供区域刷新使用，销毁落在区域盒内的绳，返回销毁数量。
function Rope.DestroyInArea(area)
    if not UGCGameSystem.IsServer() or not UE.IsValid(area) then return 0 end
    local game = UGCGameSystem.GetGameState()
    Rope.CancelEntries(game,area)
    local active = UE.IsValid(game) and game.SdfActiveRopes
    local matching = {}
    for _, rope in pairs(active or {}) do
        if UE.IsValid(rope) and area:IsPointInside(rope:K2_GetActorLocation()) then
            matching[#matching+1] = rope
        end
    end
    for _, rope in ipairs(matching) do Rope.Destroy(rope) end
    return #matching
end

-- 仅供 GM 使用，销毁场景内全部绳，返回销毁数量。
function Rope.DestroyAll()
    if not UGCGameSystem.IsServer() then return 0 end
    local game = UGCGameSystem.GetGameState()
    Rope.CancelEntries(game,nil)
    local active = UE.IsValid(game) and game.SdfActiveRopes
    local matching = {}
    for _, rope in pairs(active or {}) do
        if UE.IsValid(rope) then matching[#matching+1] = rope end
    end
    for _, rope in ipairs(matching) do Rope.Destroy(rope) end
    return #matching
end

function Rope.DestroyAttached(terrain)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    if UE.IsValid(game) and game.SdfEntryZones and terrain.SdfEntryZone then
        game.SdfEntryZones[terrain.SdfEntryZone] = nil
    end
    terrain.SdfEntryZone,terrain.SdfRopeEntries = nil,nil
    do return end
    local active = UE.IsValid(game) and game.SdfActiveRopes
    local matching = {}
    for _, rope in pairs(active or {}) do
        if UE.IsValid(rope) and rope.SdfRopeTerrain == terrain then
            matching[#matching+1] = rope
        end
    end
    for _, rope in ipairs(matching) do Rope.Destroy(rope) end
end

-- 仅供本模块使用。先裁掉高度不重叠的轨迹，再求剩余线段到绳轴的最小水平距离。
function Rope.SegmentDistanceSq(start,finish,anchor,low,high)
    local dz = finish.Z-start.Z
    local first,last = 0,1
    if dz == 0 then
        if start.Z < low or start.Z > high then return end
    else
        local a,b = (low-start.Z)/dz,(high-start.Z)/dz
        first,last = math.max(0,math.min(a,b)),math.min(1,math.max(a,b))
        if first > last then return end
    end
    local x,y = start.X-anchor.X,start.Y-anchor.Y
    local dx,dy = finish.X-start.X,finish.Y-start.Y
    local lengthSq = dx*dx+dy*dy
    local t = lengthSq > 0 and math.max(first,math.min(last,-(x*dx+y*dy)/lengthSq)) or first
    return (x+t*dx)^2 + (y+t*dy)^2
end

-- 持宝只放大基础圈。速度取已经应用宝物修正的移动属性，不读面板大数或瞬时跑速。
function Rope.GetAttachRadius(info,bCarryingOriginalTreasure,pawn)
    local base = info.radius * (bCarryingOriginalTreasure and (info.carry or 2) or 1)
    if not info.bSpeed or not pawn then return base,base end
    local scale = tonumber(UGCAttributeSystem.GetGameAttributeValue(pawn,"UGCGeneralMoveSpeedScale")) or 1
    if scale <= 1 or scale ~= scale then return base,base,scale end
    local extra = info.radius * info.factor * math.log(scale) / math.log(2)
    return base+math.min(info.maxExtra,extra),base,scale
end

-- 仅供本模块使用。点积限制接近角，叉积检查沿当前方向能否穿过原始吸附圈。
function Rope.IsApproaching(dx,dy,vx,vy,base,cosLimit)
    local dot = dx*vx+dy*vy
    if dot <= 0 then return false,"moving_away" end
    local speedSq = vx*vx+vy*vy
    if not (dot*dot >= speedSq*(dx*dx+dy*dy)*cosLimit*cosLimit*(1-1e-6)) then return false,"angle" end
    if not ((dx*vy-dy*vx)^2 <= speedSq*base*base) then return false,"miss_base" end
    return true
end

-- 移动方向优先用实际速度。客户端再核对最新操纵，避免折返时惯性仍指向绳子。
function Rope.HasApproach(pawn,info,p,a,base,radius,path)
    local velocity = pawn:GetVelocity()
    local vx,vy = velocity.X,velocity.Y
    if vx*vx+vy*vy < 1 then return false,"stationary" end
    local cosLimit = math.cos(math.rad(info.angle))
    local input
    if not UGCGameSystem.IsServer() then
        input = pawn:GetLastMovementInputVector()
        if input and input.X*input.X+input.Y*input.Y <= 0.15^2 then input = nil end
        if input and input.X*vx+input.Y*vy <= 0 then return false end
    end
    local dx,dy = a.X-p.X,a.Y-p.Y
    local bApproaching,reason = Rope.IsApproaching(dx,dy,vx,vy,base,cosLimit)
    if bApproaching then
        return not input or Rope.IsApproaching(dx,dy,input.X,input.Y,base,cosLimit)
    end
    -- 一帧跨过绳心时只能沿刚才的直行段补判。转身离开、绕行或已跑远均不回吸。
    if not path or dx*vx+dy*vy > 0 or dx*dx+dy*dy > (radius*2)^2 then return false,reason end
    local finish = p
    for i=#path,1,-1 do
        local prev = path[i]
        local sx,sy = finish.X-prev.X,finish.Y-prev.Y
        if sx*sx+sy*sy > 0.01 then
            if sx*vx+sy*vy <= 0 or (input and sx*input.X+sy*input.Y <= 0) then return false,"reversed" end
            local x,y = a.X-prev.X,a.Y-prev.Y
            if x*sx+y*sy > 0 then
                local bSegment,segmentReason = Rope.IsApproaching(x,y,sx,sy,base,cosLimit)
                if not bSegment then return false,"segment_"..segmentReason end
                local bVelocity,velocityReason = Rope.IsApproaching(x,y,vx,vy,base,cosLimit)
                if not bVelocity then return false,"sweep_"..velocityReason end
                return not input or Rope.IsApproaching(x,y,input.X,input.Y,base,cosLimit)
            end
        end
        finish = prev
    end
    return false,reason
end

-- 只在即将吸附时扫掠到实际对齐点。移动忽略列表不会自动传给独立查询。
function Rope.HasClearPath(actor,pawn,p,a)
    local capsule = pawn.CapsuleComponent
    if not UE.IsValid(capsule) then return false,"no_capsule" end
    local radius = math.max(1,capsule:GetScaledCapsuleRadius()-1)
    local half = math.max(radius,capsule:GetScaledCapsuleHalfHeight()-1)
    local terrain = actor.SdfRopeTerrain
    if UGCGameSystem.IsServer() and not Query.IsCollisionReady(terrain,p,half+math.sqrt((a.X-p.X)^2+(a.Y-p.Y)^2)) then
        return false,"collision_pending"
    end
    local ignored = {pawn,actor}
    for _,other in ipairs(capsule:CopyArrayOfMoveIgnoreActors() or {}) do
        if UE.IsValid(other) and other ~= terrain then ignored[#ignored+1] = other end
    end
    for _,other in pairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        if UE.IsValid(other) and other ~= pawn then ignored[#ignored+1] = other end
    end
    -- OE 的 Teleport 封装使用第一个查询通道、简单碰撞，省略调试参数会触发绑定警告。
    local color = UGCObjectUtility.NewStruct("LinearColor")
    local bHit,hit = KismetSystemLibrary.CapsuleTraceSingle(pawn,p,Vector.New(a.X,a.Y,p.Z),
        radius,half,ETraceTypeQuery.TraceTypeQuery1,false,ignored,EDrawDebugTrace.None,nil,true,color,color,0)
    if bHit then return false,hit and hit.bStartPenetrating and "path_penetrating" or "path_blocked" end
    return true
end

-- 前四个返回值沿用吸附判定结果。拒绝时另返回原因和可用的判定距离平方。
function Rope.PlayerDistance(actor,pawn,path)
    local info = actor.SdfRopeInfo
    if not info or not info.zone or info.zone <= 0 or info.zone ~= pawn.RopeTerrainId then
        return nil,nil,nil,nil,"zone_mismatch"
    end
    local radius,base,scale = Rope.GetAttachRadius(info,pawn.bCarryingOriginalTreasure,pawn)
    local distance,reason,nearest = Rope.DistanceIfReachable(actor,pawn,pawn.bCarryingOriginalTreasure,path,radius)
    if not distance then return nil,radius,base,scale,reason,nearest end
    local p,a = pawn:K2_GetActorLocation(),actor:K2_GetActorLocation()
    if info.bApproach then
        local bApproaching,why = Rope.HasApproach(pawn,info,p,a,base,radius,path)
        if not bApproaching then return nil,radius,base,scale,why,distance end
    end
    if info.bCheckPath then
        local bClear,why = Rope.HasClearPath(actor,pawn,p,a)
        if not bClear then return nil,radius,base,scale,why,distance end
    end
    -- 复用本次判定的距离平方和半径参数，避免上绳切换移动模式后重读属性。
    return distance,radius,base,scale
end

-- 交互范围用一段连续圆柱计算，绳子网格不参与重叠或阻挡。
function Rope.DistanceIfReachable(actor,pawn,bCarryingOriginalTreasure,path,overrideRadius)
    local info = UE.IsValid(actor) and actor.SdfRopeInfo
    if not info or not UE.IsValid(pawn) then return nil,"invalid_target" end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return nil,"no_game_state" end
    if not game.SdfRopeDeadTag then game.SdfRopeDeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead") end
    if UGCGameplayTagSystem.IsValidTag(game.SdfRopeDeadTag)
        and UGCPersistEffectSystem.HasDynamicState(pawn,game.SdfRopeDeadTag) then return nil,"dead" end
    local p, a = pawn:K2_GetActorLocation(), actor:K2_GetActorLocation()
    local distance = (p.X-a.X)^2 + (p.Y-a.Y)^2
    local capsule = pawn.CapsuleComponent
    local half = UE.IsValid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
    local radius = overrideRadius or Rope.GetAttachRadius(info,bCarryingOriginalTreasure)
    local best = p.Z+half >= info.minimum and p.Z-half <= info.top and distance or nil
    if best and best <= radius^2 then return best end
    local movement = pawn.STCharacterMovement
    if path and #path > 0 and UE.IsValid(movement)
        and movement.bJustTeleported ~= true and movement.bJustTeleported ~= 1 then
        for i=1,#path do
            local finish = path[i+1]
            if not finish or not finish.bAirborne or Rope.CanAttachFromAir(actor,finish.groundZ) then
                local d = Rope.SegmentDistanceSq(path[i],finish or p,a,info.minimum-half,info.top+half)
                if d and (not best or d < best) then best = d end
            end
        end
    end
    -- 距离不通过时也保留合法高度内的最近值，供专服记录偏差。
    if not best then return nil,"height" end
    if not (best <= radius^2) then return nil,"distance",best end
    return best
end

-- 门卫可能已追到外区，按绑定区域筛绳。回位时不传距离上限。
function Rope.FindNearestInArea(pawn, area, maxDistance)
    do return end
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(pawn) or not UE.IsValid(area) then return end
    if maxDistance and maxDistance <= 0 then return end
    local limitSq = maxDistance and maxDistance^2 or math.huge
    local class = Rope.GetRopeClass()
    if not UE.IsValid(class) then return end
    local location = pawn:K2_GetActorLocation()
    local nearest, nearestDistance
    for _, actor in ipairs(UGCActorComponentUtility.GetAllActorsOfClass(pawn,class) or {}) do
        if UE.IsValid(actor) and actor.SdfRopeInfo then
            local ropeLocation = actor:K2_GetActorLocation()
            local distance = (ropeLocation.X-location.X)^2 + (ropeLocation.Y-location.Y)^2
            if distance <= limitSq and (not nearest or distance < nearestDistance)
                and area:IsPointInside(ropeLocation) then
                nearest, nearestDistance = actor, distance
            end
        end
    end
    return nearest
end

-- 洞口边缘可能低于原始地表，只有离地前脚底已在交互区上沿以下才算洞内起跳。
function Rope.CanAttachFromAir(actor,groundZ)
    local info = actor.SdfRopeInfo
    return groundZ ~= nil and info ~= nil and groundZ < info.top
end

-- 客户端只看当前进洞盒的绳索。远处只比距离平方，提前留出一个远扫周期的移动量。
function Rope.GetReachable(pawn,excluded,bAirborne,groundZ,path,exited)
    do return end
    if UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    local ropes = UE.IsValid(game) and game.SdfClientRopes and game.SdfClientRopes[pawn.RopeTerrainId]
    if not ropes then return end
    local p = pawn:K2_GetActorLocation()
    local v = pawn:GetVelocity()
    local speed = math.sqrt(v.X*v.X+v.Y*v.Y)
    local travel = 0
    for i=2,#path do
        local prev,nextPoint = path[i-1],path[i]
        travel = travel+math.abs(nextPoint.X-prev.X)+math.abs(nextPoint.Y-prev.Y)
    end
    local nearest,nearestDistance,interval
    for serial,actor in pairs(ropes) do
        local info = UE.IsValid(actor) and actor.SdfRopeInfo
        if info and info.zone == pawn.RopeTerrainId then
            local a = actor:K2_GetActorLocation()
            local distanceSq = (p.X-a.X)^2+(p.Y-a.Y)^2
            local base = info.radius*(pawn.bCarryingOriginalTreasure and info.carry or 1)
            local limit = base+(info.bSpeed and info.maxExtra or 0)
            local due = info.farTime
            local near = math.max(info.nearDistance,limit+math.max(speed*due,travel))
            if distanceSq <= near*near then
                due = math.min(due,info.nearTime,base/math.max(1,speed))
                if not excluded[serial] and not (exited and exited[serial]) then
                    if bAirborne and not Rope.CanAttachFromAir(actor,groundZ) then
                        -- 地表掉入洞内时不靠方向过滤，否则静止落地会漏掉排除圈。
                        local radius = Rope.GetAttachRadius(info,pawn.bCarryingOriginalTreasure,pawn)
                        if Rope.DistanceIfReachable(actor,pawn,pawn.bCarryingOriginalTreasure,path,radius) then
                            excluded[serial] = {actor=actor}
                        end
                    else
                        local distance = Rope.PlayerDistance(actor,pawn,path)
                        if distance and (not nearest or distance < nearestDistance) then
                            nearest,nearestDistance = actor,distance
                        end
                    end
                end
            end
            interval = math.min(interval or due,due)
        end
    end
    return nearest,interval,nearestDistance
end

-- 同一局的订阅方使用同一个委托，模块自身不保存跨局状态。
function Rope.GetEvents()
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return end
    game.ReturnRopeEvents = game.ReturnRopeEvents or Delegate.New()
    return game.ReturnRopeEvents
end

function Rope.Notify(kind, actor, key)
    if not UGCGameSystem.IsServer() then return end
    -- 成功返程即结束本次进洞，先解开该玩家的去重，再通知陷阱等订阅方。
    if kind == "returned" and key and UE.IsValid(actor) then
        local terrain = actor.SdfRopeTerrain
        if UE.IsValid(terrain) and terrain.SdfRopeEntries then
            terrain.SdfRopeEntries[key] = nil
            if not next(terrain.SdfRopeEntries) then terrain.SdfRopeEntries = nil end
        end
    end
    local game = UGCGameSystem.GetGameState()
    local events = UE.IsValid(game) and game.ReturnRopeEvents
    if events then events:Broadcast(kind,actor,key) end
end

-- 按局枚举有效的返程绳，订阅方不接触注册表。
function Rope.ActiveRopes()
    if not UGCGameSystem.IsServer() then return function() end end
    local game = UGCGameSystem.GetGameState()
    local active = UE.IsValid(game) and game.SdfActiveRopes or {}
    local serial, actor
    return function()
        repeat
            serial,actor = next(active,serial)
        until not serial or UE.IsValid(actor)
        return serial,actor
    end
end

function Rope.GetBySerial(serial)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    local ropes = UE.IsValid(game) and game.SdfActiveRopes
    local actor = ropes and ropes[serial]
    if UE.IsValid(actor) and actor.SdfRopeInfo and actor.SdfRopeInfo.serial == serial then return actor end
end

-- 地形和进洞盒在一局内固定。登记时缓存世界包围盒，下降轨迹靠近时再精确检查盒内坐标。
function Rope.RegisterEntryBox(terrain, box)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return end
    local transform, extent = box:K2_GetComponentToWorld(), box:GetUnscaledBoxExtent()
    game.SdfRopeZoneSerial = (game.SdfRopeZoneSerial or 0)+1
    local zone = {terrain=terrain, id=game.SdfRopeZoneSerial, transform=transform, extent=extent,
        minX=math.huge, minY=math.huge, minZ=math.huge, maxX=-math.huge, maxY=-math.huge, maxZ=-math.huge}
    for x=-1,1,2 do
        for y=-1,1,2 do
            for z=-1,1,2 do
                local v = KismetMathLibrary.TransformLocation(transform,Vector.New(x*extent.X,y*extent.Y,z*extent.Z))
                zone.minX,zone.maxX = math.min(zone.minX,v.X),math.max(zone.maxX,v.X)
                zone.minY,zone.maxY = math.min(zone.minY,v.Y),math.max(zone.maxY,v.Y)
                zone.minZ,zone.maxZ = math.min(zone.minZ,v.Z),math.max(zone.maxZ,v.Z)
            end
        end
    end
    game.SdfEntryZones = game.SdfEntryZones or {}
    if terrain.SdfEntryZone then game.SdfEntryZones[terrain.SdfEntryZone] = nil end
    terrain.SdfEntryZone = zone
    game.SdfEntryZones[zone] = true
end

-- 仅供本模块使用。中心已经入盒，或相邻采样间从上方穿过薄盒，均取原盒顶上的位置。
function Rope.EntryContact(zone, prev, current)
    if current.Z > zone.maxZ or prev.Z < zone.minZ
        or math.max(prev.X,current.X) < zone.minX or math.min(prev.X,current.X) > zone.maxX
        or math.max(prev.Y,current.Y) < zone.minY or math.min(prev.Y,current.Y) > zone.maxY then return end
    local t,e = zone.transform,zone.extent
    local a = KismetMathLibrary.InverseTransformLocation(t,Vector.New(prev.X,prev.Y,prev.Z))
    local b = KismetMathLibrary.InverseTransformLocation(t,current)
    if a.Z > e.Z and b.Z <= e.Z then
        local fraction = (a.Z-e.Z)/(a.Z-b.Z)
        local x,y = a.X+(b.X-a.X)*fraction, a.Y+(b.Y-a.Y)*fraction
        if math.abs(x) <= e.X and math.abs(y) <= e.Y then
            return KismetMathLibrary.TransformLocation(t,Vector.New(x,y,e.Z))
        end
    end
    if math.abs(b.X) <= e.X and math.abs(b.Y) <= e.Y and math.abs(b.Z) <= e.Z then
        local _,top = Rope.BoxZRange(t,e,current.X,current.Y,current.Z)
        if top then return Vector.New(current.X,current.Y,top) end
    end
end

-- 仅用服务端已有的连续下落轨迹，正常移动、传送和返程不走此入口。
function Rope.CheckEntryBoxes(pawn, prev, current)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    local zones = UE.IsValid(game) and game.SdfEntryZones
    if not zones then return end
    for zone in pairs(zones) do
        local contact = Rope.EntryContact(zone,prev,current)
        if contact then
            local terrain = zone.terrain
            -- 进洞高速补判脱离 bEnableReturnRope。
            if UE.IsValid(terrain) then
                terrain:HandleSdfEntry(pawn,terrain.RopeTriggerBox,false,nil,contact)
            end
        end
    end
end

function Rope.TrackTerrainEntry(pawn,pc)
    if not UGCGameSystem.IsServer() then return end
    local movement = pawn.STCharacterMovement
    if not UE.IsValid(pc) or not UE.IsValid(movement) or pc:IsGameplayPawnDead(pawn)
        or UGCGameSystem.GetPlayerPawnByPlayerController(pc) ~= pawn
        or movement.bJustTeleported == true or movement.bJustTeleported == 1 then
        pawn.TerrainEntrySample = nil
        return
    end
    local grounded = movement:IsMovingOnGround()
    local falling = not grounded and movement:IsFalling()
    if not grounded and not falling then pawn.TerrainEntrySample = nil return end
    local current = pawn:K2_GetActorLocation()
    local prev = pawn.TerrainEntrySample
    if prev and prev.pc == pc then
        if (falling or prev.falling) and prev.Z > current.Z then Rope.CheckEntryBoxes(pawn,prev,current) end
    elseif falling and pawn:GetVelocity().Z < -1 then
        Rope.CheckEntryBoxes(pawn,current,current)
    end
    prev = prev or {}
    prev.X,prev.Y,prev.Z,prev.falling,prev.pc = current.X,current.Y,current.Z,falling,pc
    pawn.TerrainEntrySample = prev
end

-- 仅供本模块使用。区分原生事件与中心轨迹补判，碰撞等待期间不重复输出。
function Rope.LogEntry(terrain,entry,result)
    ugcprint(string.format("[OLA] type=event module=SdfRope side=server event=spawn player=%d target=%s source=%s result=%s",
        entry.owner,UGCObjectUtility.GetObjectName(terrain),entry.source,result))
end

-- 仅供本模块使用。等待期间其他玩家可能已生成绳索，每次尝试均先查复用。
function Rope.TryEntry(terrain,entry)
    do return end
    if not UGCGameSystem.IsServer() then return end
    local contact,transform,extent = entry.contact,entry.transform,entry.extent
    local actor = Rope.FindReusable(terrain,contact,transform,extent)
    local reason,waitAt
    entry.waitAt = nil
    if not actor then
        local bCreated
        bCreated,reason,actor,waitAt = Rope.Create(terrain,entry.pawn,contact,transform,extent)
        if not bCreated then
            if reason == "collision_pending" then
                entry.waitAt = waitAt or contact
                if entry.bWaiting then return end
                entry.bWaiting = true
            elseif entry.source == "overlap" then
                -- 位置相关的失败才允许补试。资源或配置错误不会因换点而恢复。
                entry.bRetryCenter = reason == "no_clearance_below_anchor" or reason == "no_interactable_rope_segment"
                    or reason == "anchor_outside_trigger" or reason == "no_anchor"
            end
            Rope.LogEntry(terrain,entry,reason or "rejected")
            return
        end
        reason = "created"
    end
    local climbing = entry.pawn.YXRopeClimbingComponent
    if UE.IsValid(climbing) then climbing.PassageRope = actor end
    Rope.Notify("rope",actor,entry.owner)
    Rope.LogEntry(terrain,entry,reason or "reused")
end

-- 仅供本模块使用。等待原生点的碰撞时记下首次穿盒点，原生点失败后最多补试一次。
function Rope.RetryAtCenter(terrain,entry,center)
    do return end
    if not UGCGameSystem.IsServer() or entry.source ~= "overlap" or not center then return end
    if entry.waitAt then
        entry.centerContact = entry.centerContact or center
    elseif entry.bRetryCenter then
        entry.source,entry.contact = "center",center
        entry.bRetryCenter,entry.centerContact = nil,nil
        Rope.TryEntry(terrain,entry)
    end
end

-- 仅由服务端地形更新驱动。玩家穿过盒子后仍使用入洞点，碰撞未提交时不重复搜索底层。
function Rope.UpdateEntries(terrain)
    if not UGCGameSystem.IsServer() then return end
    -- 返程绳停用：只保留进洞去重记录的过期清理，旧生成与补试逻辑保留但不执行。
    do
        local entries = terrain.SdfRopeEntries
        if not entries then return end
        local now = UGCGameSystem.GetTimeSeconds(terrain)
        for owner,entry in pairs(entries) do
            if now >= entry.expires then entries[owner] = nil end
        end
        if not next(entries) then terrain.SdfRopeEntries = nil end
        return
    end
    local entries = terrain.SdfRopeEntries
    local now = UGCGameSystem.GetTimeSeconds(terrain)
    for owner,entry in pairs(entries) do
        if now >= entry.expires then
            if entry.waitAt then Rope.LogEntry(terrain,entry,"collision_timeout") end
            entries[owner] = nil
        elseif entry.waitAt and Query.IsCollisionReady(terrain,entry.waitAt,0) then
            local controller = UGCGameSystem.GetPlayerControllerByPlayerKey(owner)
            local pawn = entry.pawn
            if not terrain.bEnableReturnRope or not UE.IsValid(controller) or not UE.IsValid(pawn)
                or not UE.IsValid(pawn.CapsuleComponent)
                or UGCGameSystem.GetPlayerPawnByPlayerController(controller) ~= pawn
                or controller:IsGameplayPawnDead(pawn)
                or (UE.IsValid(pawn.YXRopeClimbingComponent) and pawn.YXRopeClimbingComponent:IsUsingRope())
                or pawn:K2_GetActorLocation().Z > entry.contact.Z+pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()+10 then
                entries[owner] = nil
                Rope.LogEntry(terrain,entry,"cancelled")
            else
                Rope.TryEntry(terrain,entry)
                if entry.centerContact then Rope.RetryAtCenter(terrain,entry,entry.centerContact) end
            end
        end
    end
    if not next(entries) then terrain.SdfRopeEntries = nil end
end

-- 原生重叠按脚底穿过盒顶判定。中心轨迹已在专服验证，落地帧垂直速度可能已清零。
function Rope.OnTerrainEntry(terrain,entry,box,bFromSweep,hit,fallback)
    do return end
    if not UGCGameSystem.IsServer() then return end
    if entry.contact then
        if fallback then Rope.RetryAtCenter(terrain,entry,fallback) end
        return
    end
    local transform,extent = box:K2_GetComponentToWorld(),box:GetUnscaledBoxExtent()
    entry.source = fallback and "center" or "overlap"
    if fallback then
        entry.contact = fallback
    else
        local pawn = entry.pawn
        local velocity, position = pawn:GetVelocity(), pawn:K2_GetActorLocation()
        if velocity.Z >= -1 or not UE.IsValid(pawn.CapsuleComponent) then return end
        local halfHeight = pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()
        local contact = bFromSweep and hit and hit.ImpactPoint
        if not contact or math.abs(contact.Z-position.Z) > halfHeight+5 then contact = position end
        local _,top = Rope.BoxZRange(transform,extent,contact.X,contact.Y,contact.Z)
        if not top then
            contact = position
            _,top = Rope.BoxZRange(transform,extent,contact.X,contact.Y,contact.Z)
        end
        if not top then return end
        local feet = position.Z-halfHeight
        if feet < top-math.max(10,math.abs(velocity.Z)*0.12) or feet > top+10 then return end
        entry.contact = Vector.New(contact.X,contact.Y,top)
    end
    -- 只有确认向下穿盒后才允许扫描该地形。等待锚点期间也能使用同地形已有的绳索。
    if terrain.SdfEntryZone then entry.pawn.RopeTerrainId = terrain.SdfEntryZone.id end
    entry.transform,entry.extent = transform,extent
    Rope.TryEntry(terrain,entry)
end

return Rope
