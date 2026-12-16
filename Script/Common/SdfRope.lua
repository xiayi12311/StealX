local Grid = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainGrid")
local AreaBase = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
local Rope = {}
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.NewPlayerGuide")

-- 落点允许比原始地表低多少，超过即视为洞底。
Rope.LandingSurfaceTolerance = 100
-- 落点与绳的水平距离下限：避开洞口边缘，防止落地后又滑回洞里。
Rope.LandingMinRopeDistance = 300
-- 持蛋玩家的吸附半径倍率，基础半径取场景配置。
Rope.CarryEggRadiusMultiplier = 2


local legacyLengths = {200,400,500,600,700,800,900,1000}
local voxelPath = "Asset/Blueprint/Voxel/"
local ropeClassPath = voxelPath .. "BP_SdfReturnRope.BP_SdfReturnRope_C"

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

-- 仅供本模块使用。四面体切分的底面和体对角线都经过面中心。
function Rope.HasAnchorVolume(field, x, y, z)
    local bottomA, bottomB = Grid.Sample(field,x,y,z), Grid.Sample(field,x+1,y+1,z)
    local diagonalTop = Grid.Sample(field,x+1,y+1,z+1)
    return bottomA + bottomB <= 0 and bottomA + diagonalTop < 0
end

-- 仅供本文件使用，计算锚点周围需要保护的体素范围。
function Rope.ProtectionBox(field, x, y, z, size)
    size = math.max(1, math.floor(size or 3))
    local box = {}
    for axis, cell in ipairs({x,y,z}) do
        local width = math.min(size, field.solid[axis])
        local first = Grid.Clamp(cell - math.floor(width / 2), field.solidMin[axis], field.solidMax[axis] - width)
        box[axis], box[axis+3] = first, first + width
    end
    return box
end

-- 仅供本模块使用，仅在触发点所在的体素地面上搜索底层。
function Rope.FindAnchor(terrain, point)
    if not UE.IsValid(terrain) then return end
    local state = terrain.SdfRuntime
    if not state or not state.bReady then return end

    local field, transform = state.grid, terrain:GetTransform()
    local halfX, halfY = field.solid[1]*field.spacing/2, field.solid[2]*field.spacing/2
    local center = KismetMathLibrary.TransformLocation(transform,Vector.New(0,0,-field.solid[3]*field.spacing/2))
    local column = KismetMathLibrary.InverseTransformLocation(transform,Vector.New(point.X,point.Y,center.Z))
    if math.abs(column.X) > halfX or math.abs(column.Y) > halfY then return end

    local z, bestDistance = field.solidMin[3], math.huge
    local originX, originY, bottomZ = Grid.Position(field,field.solidMin[1],field.solidMin[2],z)
    local base = KismetMathLibrary.TransformLocation(transform,Vector.New(originX,originY,bottomZ))
    local alongX = KismetMathLibrary.TransformLocation(transform,Vector.New(originX+field.spacing,originY,bottomZ))
    local alongY = KismetMathLibrary.TransformLocation(transform,Vector.New(originX,originY+field.spacing,bottomZ))
    local stepXX, stepXY = alongX.X-base.X, alongX.Y-base.Y
    local stepYX, stepYY = alongY.X-base.X, alongY.Y-base.Y
    local stepXZ, stepYZ = alongX.Z-base.Z, alongY.Z-base.Z
    local anchor, anchorX, anchorY, anchorKey
    for y = field.solidMin[2], field.solidMax[2]-1 do
        local oy = y - field.solidMin[2] + 0.5
        for x = field.solidMin[1], field.solidMax[1]-1 do
            local ox = x - field.solidMin[1] + 0.5
            local wx, wy = base.X + ox*stepXX + oy*stepYX, base.Y + ox*stepXY + oy*stepYY
            local distance = (wx-point.X)^2 + (wy-point.Y)^2
            if distance < bestDistance and Rope.HasAnchorVolume(field,x,y,z) then
                local key = Grid.ChunkKey(field, math.floor(x/Grid.ChunkSide), math.floor(y/Grid.ChunkSide),
                    math.floor(z/Grid.ChunkSide))
                anchor, anchorX, anchorY, anchorKey = Vector.New(wx,wy,base.Z+ox*stepXZ+oy*stepYZ), x, y, key
                bestDistance = distance
            end
        end
    end
    if anchor and not state.collisionDirty[anchorKey] then return anchor, anchorX, anchorY, z end
end

-- 仅供本模块使用，求地形原始地表在指定世界 XY 处的世界高度。
function Rope.SurfaceHeight(terrain, x, y)
    local state = terrain.SdfRuntime
    if not state or not state.bReady then return end
    local field, transform = state.grid, terrain:GetTransform()
    local topZ = field.origin[3] + field.solidMax[3]*field.spacing
    local a = KismetMathLibrary.TransformLocation(transform,Vector.New(0,0,topZ))
    local b = KismetMathLibrary.TransformLocation(transform,Vector.New(0,0,topZ+1))
    local nx, ny, nz = b.X-a.X, b.Y-a.Y, b.Z-a.Z
    if math.abs(nz) < 0.00001 then return end
    return a.Z - (nx*(x-a.X)+ny*(y-a.Y))/nz
end

-- 新触发点落在已有绳的触发盒内就复用，避免同一个洞里堆多根绳。
function Rope.FindReusable(terrain,point,triggerTransform,triggerExtent)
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
    if not UGCGameSystem.IsServer() then return false end
    local anchor, x, y, z = Rope.FindAnchor(terrain, contact)
    if not anchor then return false,"no_anchor" end
    local class = terrain.ReturnRopeClass
    if not UE.IsValid(class) then return false,"return_rope_class_unavailable" end
    local defaults = UGCObjectUtility.GetClassDefaultObject(class)
    if not UE.IsValid(defaults) then return false,"return_rope_defaults_unavailable" end
    local lengths = Rope.ReadMeshLengths(defaults)
    local longest = Rope.ChooseMeshLength(lengths,math.huge)
    if not longest then return false,"no_valid_rope_mesh" end
    -- 绳索从触发点正上方的原始地表垂下，XY 与触发点一致；侧面进入时允许起点位于地形内部。
    local surfaceZ = Rope.SurfaceHeight(terrain,contact.X,contact.Y)
    if not surfaceZ then return false,"surface_unavailable" end
    local surface = Vector.New(contact.X,contact.Y,surfaceZ)
    local start = Vector.New(surface.X,surface.Y,surface.Z-1)
    local limit = Vector.New(surface.X,surface.Y,surface.Z-longest.length-1)
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return false,"game_state_unavailable" end
    local ignored = {pawn}
    local volume = game:GetSpecialBlockingVolume()
    if volume then ignored[#ignored+1] = volume end
    local bHit, hit = UGCSceneQueryUtility.QueryByLineSingle(terrain,start,limit,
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
    local box = Rope.ProtectionBox(terrain.SdfRuntime.grid,x,y,z,terrain.ProtectionCells)
    actor:InitializeSdfRope(game.SdfRopeSerial,terrain,box,contact,
        choice.index,math.max(1,terrain.InteractionRadiusCm),top,minimum,needLength)
    terrain.SdfRuntime.ropeProtection[game.SdfRopeSerial] = box
    actor.SdfRopeTriggerTransform, actor.SdfRopeTriggerExtent = triggerTransform,triggerExtent
    active[game.SdfRopeSerial] = actor
    return true,nil,actor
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
        NewGuide.Notify("removed",actor,serial)
    end
    local terrain = actor.SdfRopeTerrain
    local protections = UE.IsValid(terrain) and terrain.SdfRuntime and terrain.SdfRuntime.ropeProtection
    if protections and serial and protections[serial] == actor.SdfRopeProtection then protections[serial] = nil end
    actor.SdfRopeTerrain, actor.SdfRopeProtection = nil,nil
end

function Rope.Destroy(actor)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(actor) then return end
    Rope.Unregister(actor)
    actor:K2_DestroyActor()
    actor = nil
end

-- 仅供区域刷新使用，销毁落在区域盒内的绳，返回销毁数量。
function Rope.DestroyInArea(area)
    if not UGCGameSystem.IsServer() or not UE.IsValid(area) then return 0 end
    local game = UGCGameSystem.GetGameState()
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
    local active = UE.IsValid(game) and game.SdfActiveRopes
    local matching = {}
    for _, rope in pairs(active or {}) do
        if UE.IsValid(rope) and rope.SdfRopeTerrain == terrain then
            matching[#matching+1] = rope
        end
    end
    for _, rope in ipairs(matching) do Rope.Destroy(rope) end
end

-- 先裁掉高度不重叠的轨迹，再求剩余线段到绳轴的最小水平距离。
local function SegmentDistanceSq(start,finish,anchor,low,high)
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

-- 交互范围用一段连续圆柱计算，绳子网格不参与重叠或阻挡。
function Rope.DistanceIfReachable(actor,pawn,carryingEgg,path)
    local info = UE.IsValid(actor) and actor.SdfRopeInfo
    if not info or not UE.IsValid(pawn) then return end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return end
    if not game.SdfRopeDeadTag then game.SdfRopeDeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead") end
    if UGCGameplayTagSystem.IsValidTag(game.SdfRopeDeadTag)
        and UGCPersistEffectSystem.HasDynamicState(pawn,game.SdfRopeDeadTag) then return end
    local p, a = pawn:K2_GetActorLocation(), actor:K2_GetActorLocation()
    local distance = (p.X-a.X)^2 + (p.Y-a.Y)^2
    local capsule = pawn.CapsuleComponent
    local half = UE.IsValid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
    local radius = carryingEgg and info.radius*Rope.CarryEggRadiusMultiplier or info.radius
    if p.Z+half >= info.minimum and p.Z-half <= info.top and distance <= radius^2 then return distance end
    if not path or #path == 0 then return end
    local movement = pawn.STCharacterMovement
    if not UE.IsValid(movement) or movement.bJustTeleported == true or movement.bJustTeleported == 1 then return end
    local best
    for i=1,#path do
        local finish = path[i+1]
        if not finish or not finish.airborne or Rope.CanAttachFromAir(actor,finish.groundZ) then
            local d = SegmentDistanceSq(path[i],finish or p,a,info.minimum-half,info.top+half)
            if d and d <= radius^2 and (not best or d < best) then best = d end
        end
    end
    return best
end

-- 供怪物复用玩家绳：返回水平距离内最近的绳索，不校验归属。
function Rope.FindNearest(pawn,maxDistance)
    if not UE.IsValid(pawn) or not maxDistance or maxDistance <= 0 then return end
    local class = Rope.GetRopeClass()
    if not UE.IsValid(class) then return end
    local location = pawn:K2_GetActorLocation()
    local nearest, nearestDistance
    for _, actor in ipairs(UGCActorComponentUtility.GetAllActorsOfClass(pawn,class) or {}) do
        if UE.IsValid(actor) and actor.SdfRopeInfo then
            local ropeLocation = actor:K2_GetActorLocation()
            local distance = (ropeLocation.X-location.X)^2 + (ropeLocation.Y-location.Y)^2
            if distance <= maxDistance^2 and (not nearest or distance < nearestDistance) then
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

function Rope.GetReachable(pawn, excluded, airborne, groundZ, path, exited)
    if not UE.IsValid(pawn) then return end
    local class = Rope.GetRopeClass()
    if not UE.IsValid(class) then return end
    local nearest, nearestDistance
    for _, actor in ipairs(UGCActorComponentUtility.GetAllActorsOfClass(pawn,class) or {}) do
        local info = UE.IsValid(actor) and actor.SdfRopeInfo
        -- 离开排除区的轨迹不能反过来触发上绳。
        local distance = info and not (exited and exited[info.serial])
            and Rope.DistanceIfReachable(actor,pawn,pawn.bCarryingEgg,path)
        if distance and not (excluded and excluded[actor.SdfRopeInfo.serial]) then
            if airborne and not Rope.CanAttachFromAir(actor,groundZ) then
                excluded[actor.SdfRopeInfo.serial] = {actor=actor}
            elseif not nearest or distance < nearestDistance then
                nearest, nearestDistance = actor, distance
            end
        end
    end
    return nearest
end

-- 仅供本模块使用，检查旋转后的盒子能容纳完整的竖直玩家胶囊。
function Rope.ContainsCapsule(transform, extent, center, radius, half)
    local p = KismetMathLibrary.InverseTransformLocation(transform,center)
    local px = KismetMathLibrary.InverseTransformLocation(transform,Vector.New(center.X+1,center.Y,center.Z))
    local py = KismetMathLibrary.InverseTransformLocation(transform,Vector.New(center.X,center.Y+1,center.Z))
    local pz = KismetMathLibrary.InverseTransformLocation(transform,Vector.New(center.X,center.Y,center.Z+1))
    for _, axis in ipairs({"X","Y","Z"}) do
        local z = pz[axis]-p[axis]
        local support = radius*math.sqrt((px[axis]-p[axis])^2+(py[axis]-p[axis])^2+z*z)
            + math.abs(z)*(half-radius)
        if math.abs(p[axis])+support > extent[axis] then return false end
    end
    return true
end

-- 将竖直胶囊投影到地形局部坐标，给每个轴保留 20 cm 余量。
function Rope.CreateRiseBounds(terrain, pawn)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    local capsule = pawn.CapsuleComponent
    if not state or not UE.IsValid(capsule) then return end
    local field, scale = state.grid, state.scale
    local transform = terrain:GetTransform()
    local origin = terrain:K2_GetActorLocation()
    local start = KismetMathLibrary.InverseTransformLocation(transform,origin)
    local lifted = KismetMathLibrary.InverseTransformLocation(transform,Vector.New(origin.X,origin.Y,origin.Z+100))
    local up = {(lifted.X-start.X)/100,(lifted.Y-start.Y)/100,(lifted.Z-start.Z)/100}
    local radius, half = capsule:GetScaledCapsuleRadius(), capsule:GetScaledCapsuleHalfHeight()
    local minimum, maximum = {}, {}
    for axis=1,3 do
        local support = (radius+20)/scale + math.abs(up[axis])*(half-radius)
        minimum[axis] = field.origin[axis] + field.solidMin[axis]*field.spacing - support
        maximum[axis] = field.origin[axis] + field.solidMax[axis]*field.spacing + support
    end
    return {transform=transform,up=up,minimum=minimum,maximum=maximum,half=half}
end

-- 对比当前位置和本帧目标，长帧也不能直接跨过体素检查范围。
function Rope.RiseMayTouchTerrain(bounds, position, distance)
    if not bounds then return true end
    local center = KismetMathLibrary.InverseTransformLocation(bounds.transform,position)
    local x2 = center.X + bounds.up[1]*distance
    if math.max(center.X,x2) < bounds.minimum[1] or math.min(center.X,x2) > bounds.maximum[1] then return false end
    local y2 = center.Y + bounds.up[2]*distance
    if math.max(center.Y,y2) < bounds.minimum[2] or math.min(center.Y,y2) > bounds.maximum[2] then return false end
    local z2 = center.Z + bounds.up[3]*distance
    return math.max(center.Z,z2) >= bounds.minimum[3] and math.min(center.Z,z2) <= bounds.maximum[3]
end

-- 仅在碰撞正在更新时检查扫掠段附近的区块。半径覆盖整段的胶囊及余量。
function Rope.HasCurrentRiseCollision(terrain, bounds, position, distance)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    if not state or not next(state.collisionDirty) then return true end
    if not bounds then return false end
    local halfTravel = distance*0.5
    return Rope.HasCurrentCollision(state,Vector.New(position.X,position.Y,position.Z+halfTravel),
        bounds.half+math.abs(halfTravel)+20)
end

-- 提交碰撞前，SDF 数据与射线结果可能分别属于新旧版本。
function Rope.HasCurrentCollision(state, point, radius)
    if not next(state.collisionDirty) then return true end
    local field, localPoint = state.grid, KismetMathLibrary.InverseTransformLocation(state.actor:GetTransform(),point)
    local lower, upper = {}, {}
    for axis, key in ipairs({"X","Y","Z"}) do
        local sample = (localPoint[key] - field.origin[axis])/field.spacing
        local span = radius/state.scale/field.spacing
        lower[axis] = math.max(0,math.floor((sample-span)/Grid.ChunkSide))
        upper[axis] = math.min(field.chunks[axis]-1,math.floor((sample+span)/Grid.ChunkSide))
    end
    for z=lower[3],upper[3] do
        for y=lower[2],upper[2] do
            for x=lower[1],upper[1] do
                if state.collisionDirty[Grid.ChunkKey(field,x,y,z)] then return false end
            end
        end
    end
    return true
end

-- 体素网格碰撞只能检测碰到表面的胶囊，胶囊完全包在里面时补查 SDF。
function Rope.CapsuleIntersectsTerrain(terrain, pawn, center)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    local capsule = pawn.CapsuleComponent
    if not state or not state.bReady or not UE.IsValid(capsule) then return false end
    local radius = capsule:GetScaledCapsuleRadius()
    local half = capsule:GetScaledCapsuleHalfHeight()
    local transform = terrain:GetTransform()
    local axisHalf = half-radius
    for endpoint = -1, 1 do
        local localPoint = KismetMathLibrary.InverseTransformLocation(transform,
            Vector.New(center.X,center.Y,center.Z+endpoint*axisHalf))
        if Grid.IsSolidAt(state.grid,localPoint.X,localPoint.Y,localPoint.Z) then return true end
    end

    -- 沿用落点使用的单目标胶囊接口。若其它实体挡住初始重叠查询，只在这次查询中排除它。
    local traceEnd = Vector.New(center.X,center.Y,center.Z-0.25)
    local traceRadius, traceHalf = math.max(1,radius-1),math.max(1,half-1)
    local ignored, seen = {pawn}, {[pawn]=true}
    while true do
        local bHit, hit = UGCSceneQueryUtility.QueryByCapsuleSingle(terrain,center,traceEnd,
            ESceneQueryType.Teleport,traceRadius,traceHalf,ignored,true)
        if not bHit or not hit or not hit.bStartPenetrating or not hit.Actor then return false end
        local bResolved, hitActor = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr,hit.Actor)
        if not bResolved then hitActor = hit.Actor end
        if not UE.IsValid(hitActor) or seen[hitActor] then return false end
        if state.chunkActors[UGCObjectUtility.GetObjectName(hitActor)] then return true end
        seen[hitActor] = true
        ignored[#ignored+1] = hitActor
    end
end

-- 仅供落点搜索使用，角色身上的碰撞不能作为返程地面。
function Rope.IsStandableHit(bHit, hit, walkable, pawnClass)
    if not bHit or not hit or not hit.bBlockingHit or hit.bStartPenetrating
        or hit.ImpactNormal.Z < walkable then return false end
    if not hit.Actor or not UE.IsValid(pawnClass) then return true end
    local bResolved, hitActor = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr,hit.Actor)
    if not bResolved then hitActor = hit.Actor end
    return not UE.IsValid(hitActor) or not UGCObjectUtility.IsA(hitActor,pawnClass)
end

-- 与区域判定一致，按世界轴对齐的大厅盒寻找最近边界。
local function lobbyDirection(origin)
    if not UGCGameSystem.IsServer() then return end
    local best, dx, dy
    for _, area in ipairs(AreaBase:GetLobbyAreaList()) do
        local box = area.Box
        if UE.IsValid(box) then
            local center, extent = box:K2_GetComponentLocation(), box:GetScaledBoxExtent()
            if center and extent then
                local x = Grid.Clamp(origin.X,center.X-extent.X,center.X+extent.X)-origin.X
                local y = Grid.Clamp(origin.Y,center.Y-extent.Y,center.Y+extent.Y)-origin.Y
                local d = x*x+y*y
                if not best or d < best then
                    best, dx, dy = d, x, y
                    if d == 0 then dx, dy = center.X-origin.X, center.Y-origin.Y end
                end
            end
        end
    end
    if not best then return end
    local length = math.sqrt(dx*dx+dy*dy)
    if length > 0 then return dx/length, dy/length end
end

function Rope.FindLanding(actor, pawn, preferredPosition)
    if not UGCGameSystem.IsServer() then return nil,"server_only" end
    local terrain = actor.SdfRopeTerrain
    if not UE.IsValid(terrain) or not terrain.SdfRuntime or not terrain.SdfRuntime.bReady then
        return nil,"terrain_unavailable"
    end
    local box, capsule = terrain.LandingSearchBox, pawn.CapsuleComponent
    if not UE.IsValid(box) or not UE.IsValid(capsule) then return nil,"landing_box_or_capsule_unavailable" end
    local transform, extent = box:K2_GetComponentToWorld(), box:GetUnscaledBoxExtent()
    local radius, half = capsule:GetScaledCapsuleRadius(), capsule:GetScaledCapsuleHalfHeight()
    -- 完成返程时从原候选点附近重新查找。首次查找使用玩家所在位置。
    local origin = preferredPosition or pawn:K2_GetActorLocation()
    local reference = KismetMathLibrary.InverseTransformLocation(transform,origin)
    local ropeLocation = actor:K2_GetActorLocation()
    local minDistance = Rope.LandingMinRopeDistance
    local dx, dy = lobbyDirection(ropeLocation)
    local target
    if dx then
        target = Vector.New(ropeLocation.X+dx*minDistance,ropeLocation.Y+dy*minDistance,ropeLocation.Z)
    end
    local candidates, seen = {}, {}
    local x0 = Grid.Clamp(reference.X,-extent.X,extent.X)
    local y0 = Grid.Clamp(reference.Y,-extent.Y,extent.Y)
    local function add(x,y)
        if math.abs(x) > extent.X or math.abs(y) > extent.Y then return end
        local p = KismetMathLibrary.TransformLocation(transform,Vector.New(x,y,0))
        local key = string.format("%.2f,%.2f",p.X,p.Y)
        if seen[key] then return end
        seen[key] = true
        local candidate = {p=p,d=(p.X-origin.X)^2+(p.Y-origin.Y)^2,n=#candidates+1}
        if target then
            candidate.forward = (p.X-ropeLocation.X)*dx+(p.Y-ropeLocation.Y)*dy > 0
            candidate.toTarget = (p.X-target.X)^2+(p.Y-target.Y)^2
        end
        candidates[#candidates+1] = candidate
    end
    if target then
        local localTarget = KismetMathLibrary.InverseTransformLocation(transform,target)
        add(localTarget.X,localTarget.Y)
    end
    -- 入洞点周围按格长细采样，盒内其余位置均匀粗采样。
    local stride = math.max(terrain.SdfRuntime.grid.spacing,20)
    for iy=-4,4 do
        for ix=-4,4 do
            add(x0+ix*stride,y0+iy*stride)
            add(ix/4*extent.X*0.9,iy/4*extent.Y*0.9)
        end
    end
    -- 先搜大厅侧，靠近离绳安全距离处，避免直接跨到搜索盒远端。
    table.sort(candidates,function(a,b)
        if a.forward ~= b.forward then return a.forward end
        if a.toTarget ~= b.toTarget then return a.toTarget < b.toTarget end
        return a.d < b.d or (a.d == b.d and a.n < b.n)
    end)
    local pawnClass = UGCObjectUtility.FindClass("Pawn")
    -- 玩家用 STCharacterMovement，怪物只有 CharacterMovement。
    local movement = pawn.STCharacterMovement or pawn.CharacterMovement
    local walkable = UE.IsValid(movement) and movement:K2_GetWalkableFloorZ() or 0.7
    local bWalkableFloor, bFitsInBox, bCollisionPending, bBelowSurface = false,false,false,false
    local function tryCandidate(p)
        local lo, hi = Rope.BoxZRange(transform,extent,p.X,p.Y,p.Z)
        if not (lo and hi > lo) then return end
        local surfaceZ = Rope.SurfaceHeight(terrain,p.X,p.Y)
        local bHit, hit = UGCSceneQueryUtility.QueryByLineSingle(terrain,Vector.New(p.X,p.Y,hi),
            Vector.New(p.X,p.Y,lo),ESceneQueryType.TraceTeleport,{pawn},true)
        if not Rope.IsStandableHit(bHit,hit,walkable,pawnClass) then return end
        local floor = hit.ImpactPoint
        -- 洞底同样可站立，只接受原始地表附近的落点。
        if surfaceZ and floor.Z < surfaceZ-Rope.LandingSurfaceTolerance then
            bBelowSurface = true
            return
        end
        bWalkableFloor = true
        local restZ = floor.Z+half-radius+radius/hit.ImpactNormal.Z
        local estimated = Vector.New(p.X,p.Y,restZ+2.4)
        local bInside = Rope.ContainsCapsule(transform,extent,estimated,radius,half)
        local bCollisionReady = bInside and Rope.HasCurrentCollision(terrain.SdfRuntime,estimated,half+radius+25)
        bFitsInBox = bFitsInBox or bInside
        bCollisionPending = bCollisionPending or (bInside and not bCollisionReady)
        if not bCollisionReady then return end
        local bSupport, contact = UGCSceneQueryUtility.QueryByCapsuleSingle(terrain,
            Vector.New(p.X,p.Y,restZ+10),Vector.New(p.X,p.Y,restZ-4),
            ESceneQueryType.Teleport,radius,half,{pawn},true)
        if not Rope.IsStandableHit(bSupport,contact,walkable,pawnClass) then return end
        local center = contact.Location
        local landing = Vector.New(center.X,center.Y,center.Z+2.4)
        if Rope.ContainsCapsule(transform,extent,landing,radius,half) then return landing end
    end
    -- 优先离洞口足够远的落点。
    for _, candidate in ipairs(candidates) do
        local p = candidate.p
        if (p.X-ropeLocation.X)^2 + (p.Y-ropeLocation.Y)^2 >= minDistance^2 then
            local landing = tryCandidate(p)
            if landing then return landing end
        end
        if lo and hi > lo then
            local surfaceZ = Rope.SurfaceHeight(terrain,p.X,p.Y)
            local bHit, hit = UGCSceneQueryUtility.QueryByLineSingle(terrain,Vector.New(p.X,p.Y,hi),
                Vector.New(p.X,p.Y,lo),ESceneQueryType.TraceTeleport,{pawn},true)
            if Rope.IsStandableHit(bHit,hit,walkable,pawnClass) then
                local floor = hit.ImpactPoint
                -- 洞底同样可站立，只接受原始地表附近的落点。
                if surfaceZ and floor.Z < surfaceZ-Rope.LandingSurfaceTolerance then
                    bBelowSurface = true
                else
                    bWalkableFloor = true
                    local restZ = floor.Z+half-radius+radius/hit.ImpactNormal.Z
                    local estimated = Vector.New(p.X,p.Y,restZ+2.4)
                    local bInside = Rope.ContainsCapsule(transform,extent,estimated,radius,half)
                    local bCollisionReady = bInside and Rope.HasCurrentCollision(terrain.SdfRuntime,estimated,half+radius+25)
                    bFitsInBox = bFitsInBox or bInside
                    bCollisionPending = bCollisionPending or (bInside and not bCollisionReady)
                    if bCollisionReady then
                        local bSupport, contact = UGCSceneQueryUtility.QueryByCapsuleSingle(terrain,
                            Vector.New(p.X,p.Y,restZ+10),Vector.New(p.X,p.Y,restZ-4),
                            ESceneQueryType.Teleport,radius,half,{pawn},true)
                        if Rope.IsStandableHit(bSupport,contact,walkable,pawnClass) then
                            local center = contact.Location
                            local landing = Vector.New(center.X,center.Y,center.Z+2.4)
                            if Rope.ContainsCapsule(transform,extent,landing,radius,half)
                                and not Rope.CapsuleIntersectsTerrain(terrain,pawn,landing) then return landing end
                        end
                    end
                end
            end
        end
    end
    -- 退而求其次：没有足够远的落点时，取离洞口最远的可用落点。
    local far = {}
    for _, candidate in ipairs(candidates) do
        local p = candidate.p
        far[#far+1] = {p=p, d=(p.X-ropeLocation.X)^2+(p.Y-ropeLocation.Y)^2, order=#far+1}
    end
    table.sort(far,function(a,b) return a.d > b.d or (a.d == b.d and a.order < b.order) end)
    for _, candidate in ipairs(far) do
        local landing = tryCandidate(candidate.p)
        if landing then return landing end
    end
    if bCollisionPending then return nil,"collision_pending" end
    if bFitsInBox then return nil,"capsule_blocked_or_unsupported" end
    if bWalkableFloor then return nil,"capsule_outside_box" end
    if bBelowSurface then return nil,"no_surface_level_floor" end
    return nil,"no_walkable_floor"
end

return Rope
