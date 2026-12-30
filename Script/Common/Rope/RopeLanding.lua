local Query = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainQuery")
local Rope = UGCGameSystem.UGCRequire("Script.Common.Rope.SdfRope")
local AreaBase = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
local Landing = {}
local floorGap = 2.4
-- 返程绳停用，绳索落点与起跳入口保留旧代码但不执行；共享落点判定保留给非绳索逻辑。

-- 落点允许比原始地表低多少，超过即视为洞底。
Landing.LandingSurfaceTolerance = 100
-- 落点与绳的水平距离下限：避开洞口边缘，防止落地后又滑回洞里。
Landing.LandingMinRopeDistance = 300

-- 仅供本模块使用，检查旋转后的盒子能容纳完整的竖直玩家胶囊。
function Landing.ContainsCapsule(transform, extent, center, radius, half)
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

-- 仅供落点搜索使用，角色身上的碰撞不能作为返程地面。
function Landing.IsStandableHit(bHit, hit, walkable, pawnClass)
    if not bHit or not hit or not hit.bBlockingHit or hit.bStartPenetrating
        or hit.ImpactNormal.Z < walkable then return false end
    if not hit.Actor or not UE.IsValid(pawnClass) then return true end
    local bResolved, hitActor = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr,hit.Actor)
    if not bResolved then hitActor = hit.Actor end
    return not UE.IsValid(hitActor) or not UGCObjectUtility.IsA(hitActor,pawnClass)
end

-- 传送后立即恢复水平速度，检查脚下支撑和前方一个身位的地面。
function Landing.MakeFlatFilter(terrain,pawn,ropeLocation,forward)
    do return end
    if not UGCGameSystem.IsServer() then return end
    local capsule, movement = pawn.CapsuleComponent, pawn.STCharacterMovement
    local radius, half = capsule:GetScaledCapsuleRadius(), capsule:GetScaledCapsuleHalfHeight()
    local walkable = UE.IsValid(movement) and movement:K2_GetWalkableFloorZ() or 0.7
    local pawnClass, ignored = UGCObjectUtility.FindClass("Pawn"), {pawn}
    return function(point)
        local z = point.Z-half-floorGap
        local surface = Query.GetSurfaceHeight(terrain,point.X,point.Y)
        if surface and z < surface-floorGap then return false end
        local dx = forward and forward.X or point.X-ropeLocation.X
        local dy = forward and forward.Y or point.Y-ropeLocation.Y
        local length = math.sqrt(dx*dx+dy*dy)
        if length > 0 then dx,dy = dx/length,dy/length else dx,dy = 1,0 end
        local function level(x,y)
            x,y = point.X+x*radius,point.Y+y*radius
            local ok,hit = UGCSceneQueryUtility.QueryByLineSingle(pawn,Vector.New(x,y,point.Z+half),
                Vector.New(x,y,z-floorGap),ESceneQueryType.TraceTeleport,ignored,true)
            return Landing.IsStandableHit(ok,hit,walkable,pawnClass) and math.abs(hit.ImpactPoint.Z-z) <= floorGap
        end
        return level(0,0) and level(dx,dy) and level(-dx,-dy) and level(-dy,dx)
            and level(dy,-dx) and level(2*dx,2*dy)
    end
end

-- 仅供本模块使用。与区域判定一致，按世界轴对齐的大厅盒寻找最近边界。
function Landing.LobbyDirection(origin)
    if not UGCGameSystem.IsServer() then return end
    local best, dx, dy
    for _, area in ipairs(AreaBase:GetLobbyAreaList()) do
        local box = area.Box
        if UE.IsValid(box) then
            local center, extent = box:K2_GetComponentLocation(), box:GetScaledBoxExtent()
            if center and extent then
                local x = math.max(center.X-extent.X,math.min(center.X+extent.X,origin.X))-origin.X
                local y = math.max(center.Y-extent.Y,math.min(center.Y+extent.Y,origin.Y))-origin.Y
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
    if length > 0 then return Vector.New(dx/length,dy/length,0) end
end

-- 不传策略时保留守卫的大厅方向和原有距离，不附加玩家的落点限制。
function Landing.FindLanding(actor, pawn, preferredPosition, options)
    do return nil,"rope_disabled" end
    if not UGCGameSystem.IsServer() then return nil,"server_only" end
    local ropeLocation = actor:K2_GetActorLocation()
    local direction = options and options.direction or Landing.LobbyDirection(ropeLocation)
    local distance = math.max(0,options and options.distanceCm or Landing.LandingMinRopeDistance)
    return Landing.Search(actor.SdfRopeTerrain,pawn,preferredPosition,ropeLocation,direction,distance,
        options and options.acceptLanding)
end

-- 仅供本模块使用。方向只影响候选顺序，所有候选（含兜底）共用同一套安全判定。
function Landing.Search(terrain,pawn,preferredPosition,ropeLocation,direction,minDistance,acceptLanding)
    do return nil,"rope_disabled" end
    if not UGCGameSystem.IsServer() then return nil,"server_only" end
    local cellSize = Query.GetCellSize(terrain)
    if not cellSize then
        return nil,"terrain_unavailable"
    end
    local box, capsule = terrain.LandingSearchBox, pawn.CapsuleComponent
    if not UE.IsValid(box) or not UE.IsValid(capsule) then return nil,"landing_box_or_capsule_unavailable" end
    local transform, extent = box:K2_GetComponentToWorld(), box:GetUnscaledBoxExtent()
    local radius, half = capsule:GetScaledCapsuleRadius(), capsule:GetScaledCapsuleHalfHeight()
    -- 完成返程时从原候选点附近重新查找。首次查找使用玩家所在位置。
    local origin = preferredPosition or pawn:K2_GetActorLocation()
    local reference = KismetMathLibrary.InverseTransformLocation(transform,origin)
    local dx, dy = direction and direction.X, direction and direction.Y
    local target
    if dx then
        target = Vector.New(ropeLocation.X+dx*minDistance,ropeLocation.Y+dy*minDistance,ropeLocation.Z)
    end
    local candidates, seen = {}, {}
    local x0 = math.max(-extent.X,math.min(extent.X,reference.X))
    local y0 = math.max(-extent.Y,math.min(extent.Y,reference.Y))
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
    local stride = math.max(cellSize,20)
    for iy=-4,4 do
        for ix=-4,4 do
            add(x0+ix*stride,y0+iy*stride)
            add(ix/4*extent.X*0.9,iy/4*extent.Y*0.9)
        end
    end
    -- 优先指定方向和目标距离，避免直接跨到搜索盒远端。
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
        local surfaceZ = Query.GetSurfaceHeight(terrain,p.X,p.Y)
        local bHit, hit = UGCSceneQueryUtility.QueryByLineSingle(pawn,Vector.New(p.X,p.Y,hi),
            Vector.New(p.X,p.Y,lo),ESceneQueryType.TraceTeleport,{pawn},true)
        if not Landing.IsStandableHit(bHit,hit,walkable,pawnClass) then return end
        local floor = hit.ImpactPoint
        -- 洞底同样可站立，只接受原始地表附近的落点。
        if surfaceZ and floor.Z < surfaceZ-Landing.LandingSurfaceTolerance then
            bBelowSurface = true
            return
        end
        bWalkableFloor = true
        local restZ = floor.Z+half-radius+radius/hit.ImpactNormal.Z
        local estimated = Vector.New(p.X,p.Y,restZ+floorGap)
        local bInside = Landing.ContainsCapsule(transform,extent,estimated,radius,half)
        local bCollisionReady = bInside and Query.IsCollisionReady(terrain,estimated,half+radius+25)
        bFitsInBox = bFitsInBox or bInside
        bCollisionPending = bCollisionPending or (bInside and not bCollisionReady)
        if not bCollisionReady then return end
        local bSupport, contact = UGCSceneQueryUtility.QueryByCapsuleSingle(pawn,
            Vector.New(p.X,p.Y,restZ+10),Vector.New(p.X,p.Y,restZ-4),
            ESceneQueryType.Teleport,radius,half,{pawn},true)
        if not Landing.IsStandableHit(bSupport,contact,walkable,pawnClass) then return end
        local center = contact.Location
        local landing = Vector.New(center.X,center.Y,center.Z+floorGap)
        if acceptLanding and not acceptLanding(landing,radius,half) then return end
        if Landing.ContainsCapsule(transform,extent,landing,radius,half)
            and not Query.IntersectsCapsule(terrain,pawn,landing) then return landing end
    end
    -- 优先离洞口足够远的落点。
    for _, candidate in ipairs(candidates) do
        local p = candidate.p
        if (p.X-ropeLocation.X)^2 + (p.Y-ropeLocation.Y)^2 >= minDistance^2 then
            local landing = tryCandidate(p)
            if landing then return landing end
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

-- 仅玩家返程使用。水平朝向沿用安全落点，按上绳时的移速选滞空时间，重力取角色实际值。
function Landing.PlanJump(terrain,pawn,start,landing,speed)
    do return end
    if not UGCGameSystem.IsServer() then return end
    local movement,capsule = pawn.STCharacterMovement,pawn.CapsuleComponent
    if not UE.IsValid(movement) or not UE.IsValid(capsule) then return nil,"no_movement" end
    if not movement.GetGravityZ or not pawn.LaunchCharacter then return nil,"jump_unavailable" end
    local gravity = -movement:GetGravityZ()
    local dx,dy,dz = landing.X-start.X,landing.Y-start.Y,landing.Z-start.Z
    local distance = math.sqrt(dx*dx+dy*dy)
    if not speed or speed <= 0 or gravity <= 0 or distance < 1 or distance > 900 then return nil,"jump_range" end
    local time = math.max(0.60,math.min(0.90,distance/speed))
    local vz = dz/time + gravity*time*0.5
    if vz <= 0 or vz >= gravity*time then return nil,"jump_height" end
    local velocity = Vector.New(dx/time,dy/time,vz)

    -- 独立查询显式排除移动时忽略的体积和队友。区块碰撞属于 terrain，不能把它加入忽略列表。
    local ignored = {pawn}
    for _,actor in ipairs(capsule:CopyArrayOfMoveIgnoreActors() or {}) do
        if UE.IsValid(actor) and actor ~= terrain then ignored[#ignored+1] = actor end
    end
    local radius,half = capsule:GetScaledCapsuleRadius(),capsule:GetScaledCapsuleHalfHeight()
    if not Query.IsCollisionReady(terrain,start,half+distance+math.abs(dz)+vz*vz/(2*gravity))
        or Query.IntersectsCapsule(terrain,pawn,start) then return nil,"jump_clearance" end
    local previous = start
    for i=1,6 do
        local t = time*i/6
        local point = Vector.New(start.X+velocity.X*t,start.Y+velocity.Y*t,start.Z+vz*t-gravity*t*t*0.5)
        local bHit,hit = UGCSceneQueryUtility.QueryByCapsuleSingle(pawn,previous,point,
            ESceneQueryType.Teleport,radius,half,ignored,true)
        if bHit and hit and hit.bBlockingHit then return nil,"jump_blocked" end
        previous = point
    end
    return velocity
end

-- 用实际着地位置验收，不把角色硬拉回预计落点，也不在洞底结算。
function Landing.IsSurfaceArrival(terrain,pawn,location)
    do return false end
    if not UGCGameSystem.IsServer() then return false end
    local box = UE.IsValid(terrain) and terrain.LandingSearchBox
    local capsule = pawn.CapsuleComponent
    if not UE.IsValid(box) or not UE.IsValid(capsule) then return false end
    local radius,half = capsule:GetScaledCapsuleRadius(),capsule:GetScaledCapsuleHalfHeight()
    local surface = Query.GetSurfaceHeight(terrain,location.X,location.Y)
    return surface and location.Z-half >= surface-Landing.LandingSurfaceTolerance
        and Landing.ContainsCapsule(box:K2_GetComponentToWorld(),box:GetUnscaledBoxExtent(),location,radius,half)
        and not Query.IntersectsCapsule(terrain,pawn,location)
end

return Landing
