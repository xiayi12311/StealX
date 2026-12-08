local Grid = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainGrid")
local Rope = {}

Rope.HoldSeconds = 1.5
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

function Rope.Create(terrain, pawn, controller, ownerKey, contact, triggerTransform, triggerExtent)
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
    local bHit, hit = UGCSceneQueryUtility.QueryByLineSingle(terrain,start,limit,
        ESceneQueryType.PlayerPawn,{pawn},true)
    local bottom = bHit and hit and hit.bBlockingHit and hit.ImpactPoint.Z or limit.Z
    if surface.Z-bottom < 1 then return false,"no_clearance_below_anchor" end
    local choice = Rope.ChooseMeshLength(lengths,surface.Z-bottom)
    local lowerPlane = Rope.BoxZRange(triggerTransform,triggerExtent,surface.X,surface.Y,surface.Z)
    if not lowerPlane then return false,"anchor_outside_trigger" end
    local top = math.min(surface.Z,lowerPlane)
    local minimum = math.max(surface.Z-choice.length,bottom,top-math.max(1,terrain.InteractionHeightCm))
    if top <= minimum then return false,"no_interactable_rope_segment" end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return false,"game_state_unavailable" end

    local actor = UGCActorComponentUtility.SpawnActor(terrain,class,surface,Rotator.New(0,0,0),Vector.New(1,1,1),nil)
    if not UE.IsValid(actor) then return false,"spawn_failed" end
    if not actor.InitializeSdfRope then
        actor:K2_DestroyActor()
        actor = nil
        return false,"rope_script_unavailable"
    end
    local active = game.SdfActiveRopes or {}
    game.SdfActiveRopes = active
    local previous = active[ownerKey]
    game.SdfRopeSerial = (game.SdfRopeSerial or 0) + 1
    local box = Rope.ProtectionBox(terrain.SdfRuntime.grid,x,y,z,terrain.ProtectionCells)
    actor:InitializeSdfRope(ownerKey,game.SdfRopeSerial,terrain,box,contact,
        choice.index,math.max(1,terrain.InteractionRadiusCm),top,minimum)
    terrain.SdfRuntime.ropeProtection[ownerKey] = box
    actor.SdfRopeCreator = controller
    controller.SdfOwnedRopeKey = ownerKey
    active[ownerKey] = actor
    -- 先登记新绳，旧绳清理只能移除它自己的保护盒和所有权记录。
    if UE.IsValid(previous) then Rope.Destroy(previous) end
    return true
end

function Rope.Unregister(actor)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    local active = UE.IsValid(game) and game.SdfActiveRopes
    local owner = actor.SdfRopeOwner
    if active and owner and active[owner] == actor then active[owner] = nil end
    local terrain = actor.SdfRopeTerrain
    local protections = UE.IsValid(terrain) and terrain.SdfRuntime and terrain.SdfRuntime.ropeProtection
    if protections and owner and protections[owner] == actor.SdfRopeProtection then protections[owner] = nil end
    actor.SdfRopeOwner, actor.SdfRopeTerrain, actor.SdfRopeProtection = nil,nil,nil
    actor.SdfRopeCreator = nil
end

function Rope.Destroy(actor)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(actor) then return end
    Rope.Unregister(actor)
    actor:K2_DestroyActor()
    actor = nil
end

function Rope.DestroyOwned(owner,controller)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    local active = UE.IsValid(game) and game.SdfActiveRopes
    local actor = active and owner and active[owner]
    if UE.IsValid(actor) and actor.SdfRopeCreator == controller then Rope.Destroy(actor) end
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

-- 交互范围用一段连续圆柱计算，绳子网格不参与重叠或阻挡。
function Rope.DistanceIfReachable(actor,pawn,owner)
    local info = UE.IsValid(actor) and actor.SdfRopeInfo
    if not info or info.owner ~= owner or not UE.IsValid(pawn) then return end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return end
    if not game.SdfRopeDeadTag then game.SdfRopeDeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead") end
    if UGCGameplayTagSystem.IsValidTag(game.SdfRopeDeadTag)
        and UGCPersistEffectSystem.HasDynamicState(pawn,game.SdfRopeDeadTag) then return end
    local p, a = pawn:K2_GetActorLocation(), actor:K2_GetActorLocation()
    local distance = (p.X-a.X)^2 + (p.Y-a.Y)^2
    local capsule = pawn.CapsuleComponent
    local half = UE.IsValid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
    if p.Z+half >= info.minimum and p.Z-half <= info.top and distance <= info.radius^2 then return distance end
end

function Rope.GetReachableOwned(pawn,owner)
    if not UE.IsValid(pawn) or not owner or owner <= 0 then return end
    local class = Rope.GetRopeClass()
    if not UE.IsValid(class) then return end
    local latest
    for _, actor in ipairs(UGCActorComponentUtility.GetAllActorsOfClass(pawn,class) or {}) do
        local info = UE.IsValid(actor) and actor.SdfRopeInfo
        -- 替换同步到达的短暂间隔内，客户端可能同时看到旧绳和新绳。
        if info and info.owner == owner and (not latest or info.serial > latest.SdfRopeInfo.serial) then
            latest = actor
        end
    end
    if Rope.DistanceIfReachable(latest,pawn,owner) then return latest end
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

-- 仅供本模块使用，提交碰撞前，SDF 数据与射线结果可能分别属于新旧版本。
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

-- 仅供落点搜索使用，角色身上的碰撞不能作为返程地面。
function Rope.IsStandableHit(bHit, hit, walkable, pawnClass)
    if not bHit or not hit or not hit.bBlockingHit or hit.bStartPenetrating
        or hit.ImpactNormal.Z < walkable then return false end
    if not hit.Actor or not UE.IsValid(pawnClass) then return true end
    local bResolved, hitActor = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr,hit.Actor)
    if not bResolved then hitActor = hit.Actor end
    return not UE.IsValid(hitActor) or not UGCObjectUtility.IsA(hitActor,pawnClass)
end

function Rope.FindLanding(actor, pawn)
    if not UGCGameSystem.IsServer() then return nil,"server_only" end
    local terrain = actor.SdfRopeTerrain
    if not UE.IsValid(terrain) or not terrain.SdfRuntime or not terrain.SdfRuntime.bReady then
        return nil,"terrain_unavailable"
    end
    local box, capsule = terrain.LandingSearchBox, pawn.CapsuleComponent
    if not UE.IsValid(box) or not UE.IsValid(capsule) then return nil,"landing_box_or_capsule_unavailable" end
    local transform, extent = box:K2_GetComponentToWorld(), box:GetUnscaledBoxExtent()
    local radius, half = capsule:GetScaledCapsuleRadius(), capsule:GetScaledCapsuleHalfHeight()
    local origin = actor.SdfRopeReturnPoint
    local reference = KismetMathLibrary.InverseTransformLocation(transform,origin)
    local candidates, seen = {}, {}
    local x0 = Grid.Clamp(reference.X,-extent.X,extent.X)
    local y0 = Grid.Clamp(reference.Y,-extent.Y,extent.Y)
    local function add(x,y)
        if math.abs(x) > extent.X or math.abs(y) > extent.Y then return end
        local p = KismetMathLibrary.TransformLocation(transform,Vector.New(x,y,0))
        local key = string.format("%.2f,%.2f",p.X,p.Y)
        if seen[key] then return end
        seen[key] = true
        candidates[#candidates+1] = {p=p,d=(p.X-origin.X)^2+(p.Y-origin.Y)^2,n=#candidates+1}
    end
    -- 入洞点周围按格长细采样，盒内其余位置均匀粗采样。
    local stride = math.max(terrain.SdfRuntime.grid.spacing,20)
    for iy=-4,4 do
        for ix=-4,4 do
            add(x0+ix*stride,y0+iy*stride)
            add(ix/4*extent.X*0.9,iy/4*extent.Y*0.9)
        end
    end
    table.sort(candidates,function(a,b) return a.d < b.d or (a.d == b.d and a.n < b.n) end)
    local pawnClass = UGCObjectUtility.FindClass("Pawn")
    local movement = pawn.STCharacterMovement
    local walkable = UE.IsValid(movement) and movement:K2_GetWalkableFloorZ() or 0.7
    local bWalkableFloor, bFitsInBox, bCollisionPending = false,false,false
    for _, candidate in ipairs(candidates) do
        local p = candidate.p
        local lo, hi = Rope.BoxZRange(transform,extent,p.X,p.Y,p.Z)
        if lo and hi > lo then
            local bHit, hit = UGCSceneQueryUtility.QueryByLineSingle(terrain,Vector.New(p.X,p.Y,hi),
                Vector.New(p.X,p.Y,lo),ESceneQueryType.TraceTeleport,{pawn},true)
            if Rope.IsStandableHit(bHit,hit,walkable,pawnClass) then
                bWalkableFloor = true
                local floor = hit.ImpactPoint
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
                        if Rope.ContainsCapsule(transform,extent,landing,radius,half) then return landing end
                    end
                end
            end
        end
    end
    if bCollisionPending then return nil,"collision_pending" end
    if bFitsInBox then return nil,"capsule_blocked_or_unsupported" end
    if bWalkableFloor then return nil,"capsule_outside_box" end
    return nil,"no_walkable_floor"
end

return Rope
