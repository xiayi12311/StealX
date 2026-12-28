local Grid = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainGrid")
local Passage = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainPassage")
local Query = {}

-- 洞口数据仅由专服维护。入口固定为对应轴上离绳索最近、能连到出口的格点。
function Query.RegisterPassage(terrain, serial, point, axis)
    if not UGCGameSystem.IsServer() then return end
    local runtime = terrain and UE.IsValid(terrain) and terrain.SdfRuntime
    local state = runtime and runtime.passage
    axis = axis or 3
    local a = state and state.axes[axis]
    if not a or not point then return end
    if state.bDynamic then
        local game = UGCGameSystem.GetGameState()
        local radius
        if game and UE.IsValid(game) then radius = game:GetAreaTreasureRadius(runtime.soilAreaID,axis) end
        Passage.SetAreaRadius(state,axis,radius)
    end
    local p = KismetMathLibrary.InverseTransformLocation(terrain:GetTransform(),point)
    Passage.Register(state,axis,serial,{p.X,p.Y,p.Z})
    local g = state.grid
    return g.origin[axis]+a.levels[#a.levels]*g.spacing
end

function Query.UnregisterPassage(terrain, serial, axis)
    if not UGCGameSystem.IsServer() then return end
    local runtime = terrain and UE.IsValid(terrain) and terrain.SdfRuntime
    if runtime then Passage.Unregister(runtime.passage,axis or 3,serial) end
end

-- 界面只读上一次完成的结果。跨区域大件需要更高阈值时排队补算，不能在刷新 UI 时同步跑完。
function Query.PeekPassageRadius(terrain, serial, requiredRadius)
    if not UGCGameSystem.IsServer() then return end
    local runtime = UE.IsValid(terrain) and terrain.SdfRuntime
    local state = runtime and runtime.passage
    local axis = state and state.axes[3]
    local rope = axis and axis.ropes[serial]
    if not rope then return end
    if state.bDynamic and requiredRadius and requiredRadius > axis.free then
        Passage.SetLimit(state,axis,requiredRadius)
    end
    return rope.radius, rope.bFree
end

-- 返回世界厘米半径、是否整路免检。未绑定时半径为空，不能据此强制掉落。
function Query.GetPassageRadius(terrain, serial, axis, requiredRadius)
    if not UGCGameSystem.IsServer() then return end
    local runtime = terrain and UE.IsValid(terrain) and terrain.SdfRuntime
    if runtime then return Passage.Read(runtime.passage,axis or 3,serial,requiredRadius) end
end

-- 对外只提供查询结果，调用方不持有区块、格点或脏标记表。
function Query.GetCellSize(terrain)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    if state and state.bReady then return state.grid.spacing end
end

-- 用配置的可挖盒判断，不依赖射线命中的对象，挖空后仍保留原禁放范围。
function Query.OverlapsDigRegion(terrain, point, radius, above, below)
    if not UE.IsValid(terrain) then return false end
    local state = terrain.SdfRuntime
    local grid = state and state.grid
    if not grid then
        -- 初始化期间尚未生成区块，按地形的完整范围保守处理。
        grid = Grid.Create(terrain.CellsX, terrain.CellsY, terrain.CellsZ, terrain.CellSizeCm)
    end
    local lo, hi = Grid.GetDigBounds(grid)
    if not lo then return false end
    local p = KismetMathLibrary.InverseTransformLocation(terrain:GetTransform(), point)
    local scale = terrain:GetActorScale3D()
    if (p.Z - hi[3])*scale.Z > above or (lo[3] - p.Z)*scale.Z > below then return false end
    -- 按圆心到局部矩形的最短世界距离判断，接触边缘也禁止，角落不按外接正方形误判。
    local dx = math.max(lo[1] - p.X, p.X - hi[1], 0) * scale.X
    local dy = math.max(lo[2] - p.Y, p.Y - hi[2], 0) * scale.Y
    return dx*dx + dy*dy <= (radius + 0.01)^2
end

-- 地形还挂着进洞触发盒等组件，只接受已登记的区块碰撞。
function Query.IsChunkHit(terrain, hitComponent)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    if not state or not hitComponent then return false end
    local bResolved, component = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr, hitComponent)
    if not bResolved then component = hitComponent end
    return UE.IsValid(component) and state.collisionComponents[component] == true
end

-- 仅供本模块使用。四面体切分的底面和体对角线都经过面中心。
function Query.HasAnchorVolume(field, x, y, z)
    local sample = field.digRegion and Grid.SurfaceSample or Grid.Sample
    local bottomA, bClippedA = sample(field,x,y,z)
    local bottomB = sample(field,x+1,y+1,z)
    if bottomA + bottomB > 0 then return false end
    local diagonalTop, bClippedTop = sample(field,x+1,y+1,z+1)
    -- 贴边后体对角线可能两端都为零。与格内判定一致，保留墙外的实体，排除挖空的内角。
    if bottomA == 0 and diagonalTop == 0 and (bClippedA or bClippedTop) then
        return not Grid.IsOpenDigCorner(field,x,y,z)
    end
    return bottomA + diagonalTop < 0
end

-- 在底层查找距世界坐标竖线最近的有效实心格，碰撞尚未提交时不返回锚点。
function Query.FindBottomAnchor(terrain, point)
    if not UE.IsValid(terrain) then return end
    local state = terrain.SdfRuntime
    if not state then return end
    if not state.bReady then return nil,"collision_pending" end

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
    local anchor, anchorKey
    for y = field.solidMin[2], field.solidMax[2]-1 do
        local oy = y - field.solidMin[2] + 0.5
        for x = field.solidMin[1], field.solidMax[1]-1 do
            local ox = x - field.solidMin[1] + 0.5
            local wx, wy = base.X + ox*stepXX + oy*stepYX, base.Y + ox*stepXY + oy*stepYY
            local distance = (wx-point.X)^2 + (wy-point.Y)^2
            if distance < bestDistance and Query.HasAnchorVolume(field,x,y,z) then
                local key = Grid.ChunkKey(field, math.floor(x/Grid.ChunkSide), math.floor(y/Grid.ChunkSide),
                    math.floor(z/Grid.ChunkSide))
                anchor, anchorKey = Vector.New(wx,wy,base.Z+ox*stepXZ+oy*stepYZ), key
                bestDistance = distance
            end
        end
    end
    if not anchor then return end
    -- 第三个返回值只用来等碰撞就绪，补试时重新确认实体仍然存在。
    if state.collisionDirty[anchorKey] then return nil,"collision_pending",anchor end
    return anchor
end

-- 查询原始顶面高度，切削后实际落脚点仍需场景检测。
function Query.GetSurfaceHeight(terrain, x, y)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    if not state or not state.bReady then return end
    local field, transform = state.grid, terrain:GetTransform()
    local topZ = field.origin[3] + field.solidMax[3]*field.spacing
    local a = KismetMathLibrary.TransformLocation(transform,Vector.New(0,0,topZ))
    local b = KismetMathLibrary.TransformLocation(transform,Vector.New(0,0,topZ+1))
    local nx, ny, nz = b.X-a.X, b.Y-a.Y, b.Z-a.Z
    if math.abs(nz) < 0.00001 then return end
    return a.Z - (nx*(x-a.X)+ny*(y-a.Y))/nz
end

-- 将竖直胶囊投影到地形局部坐标，给每个轴保留 20 cm 余量。
function Query.GetCapsuleBounds(terrain, pawn)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    local capsule = UE.IsValid(pawn) and pawn.CapsuleComponent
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
function Query.MayIntersectVerticalSweep(bounds, position, distance)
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
function Query.IsVerticalSweepReady(terrain, bounds, position, distance)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    if not state or not next(state.collisionDirty) then return true end
    if not bounds then return false end
    local halfTravel = distance*0.5
    return Query.HasCurrentCollision(state,Vector.New(position.X,position.Y,position.Z+halfTravel),
        bounds.half+math.abs(halfTravel)+20)
end

-- 只检查给定世界空间球体覆盖的区块。
function Query.IsCollisionReady(terrain, point, radius)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    return state and state.bReady and Query.HasCurrentCollision(state,point,radius) or false
end

-- 仅供本模块使用。提交碰撞前，SDF 数据与射线结果可能分别属于新旧版本。
function Query.HasCurrentCollision(state, point, radius)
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
function Query.IntersectsCapsule(terrain, pawn, center)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    local capsule = UE.IsValid(pawn) and pawn.CapsuleComponent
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
        local bHit, hit = UGCSceneQueryUtility.QueryByCapsuleSingle(pawn,center,traceEnd,
            ESceneQueryType.Teleport,traceRadius,traceHalf,ignored,true)
        if not bHit or not hit or not hit.bStartPenetrating or not hit.Actor then return false end
        local bResolved, hitActor = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr,hit.Actor)
        if not bResolved then hitActor = hit.Actor end
        if not UE.IsValid(hitActor) or seen[hitActor] then return false end
        if hitActor == terrain and Query.IsChunkHit(terrain,hit.Component) then return true end
        seen[hitActor] = true
        ignored[#ignored+1] = hitActor
    end
end

return Query
