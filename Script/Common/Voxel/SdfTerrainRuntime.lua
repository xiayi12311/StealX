local Grid = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainGrid")
local Passage = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainPassage")
local Surface = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainSurface")
local Mesh = UGCGameSystem.UGCRequire("Script.Common.Voxel.VoxelMineMesh")
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local Runtime = {}

local terrainPath = "Asset/Blueprint/Voxel/BP_SdfTerrain.BP_SdfTerrain_C"
local terrainClass
local brushPath = "Asset/Blueprint/Voxel/BP_SdfBrush.BP_SdfBrush_C"
local chunksPerTick = 12
local crackBatchTriangles = 24
local maxReusableCrackTriangles = 256
local defaultMaterialPath = "/Engine/EngineMaterials/WorldGridMaterial.WorldGridMaterial"
local texturedMaterialPath = "/Engine/EngineMaterials/EmissiveTexturedMaterial.EmissiveTexturedMaterial"
local defaultTextureTileCells = 10
local woundSection = 7
local timingClockLibrary
local monitoredServerTerrains = 0
local surfaceFields = {
    "SurfaceMinX", "SurfaceMaxX", "SurfaceMinY", "SurfaceMaxY", "SurfaceBottom", "SurfaceTop",
}

local modeTime, modeFrames = 1, 2
local defaultBrushRadiusCm = 70
local frameEstimateStepMs = 2.5
local defaultVertexDamage = 1

local syncPacketLimit = 800 - 16 -- 预留地形重置代次前缀
local syncBodyLimit = syncPacketLimit - 64

-- 仅供本模块使用
function Runtime.CreateSchedule(actor)
    local mode = tonumber(actor.SdfOptimizationMode)
    if mode ~= modeTime and mode ~= modeFrames then return nil end
    local budget = actor.SdfWorkBudgetMs
    if not Grid.IsFinite(budget) or budget <= 0 then budget = 15 end
    local frames = actor.SdfWorkFrameCount
    if not Grid.IsFinite(frames) or frames < 1 then frames = 10 end
    return {
        mode=mode, budgetSeconds=Grid.Clamp(budget, 0.25, 50) / 1000,
        frameCount=Grid.Clamp(math.floor(frames), 1, 60), jobs={}, first=1, last=0, received=0,
        initialSubmitCount=0, initialSubmitSeconds=0,
    }
end

function Runtime.GetSurfaceMask(actor)
    local mask = 0
    for index, field in ipairs(surfaceFields) do
        -- Keep the old Blueprint values until the asset and its placed instances are migrated.
        local bExposed = actor["b" .. field]
        if bExposed == nil then bExposed = actor[field] end
        if bExposed == true or (field == "SurfaceTop" and bExposed == nil) then
            mask = mask + 2 ^ (index - 1)
        end
    end
    return mask
end

-- 仅供本模块使用。仅为碰到外露面且已配置外观的方向建立显示段。
function Runtime.GetDigFaces(actor, grid)
    local region = grid.digRegion
    if not region or region.bEmpty then return end
    local axes, faces = {"X", "Y", "Z"}, {}
    for face, field in ipairs(surfaceFields) do
        local axis = math.ceil(face / 2)
        local bTouching = (face % 2 == 0 and region.last[axis] == grid.solidMax[axis])
            or (face % 2 == 1 and region.first[axis] == grid.solidMin[axis])
        if grid.exposed[face] and bTouching and
            (UE.IsValid(actor["Dig"..field.."Material"]) or UE.IsValid(actor["Dig"..field.."Texture"])) then
            local u, v = axis % 3 + 1, (axis + 1) % 3 + 1
            faces[face] = {u=axes[u], v=axes[v], u0=region.lower[u], u1=region.upper[u],
                v0=region.lower[v], v1=region.upper[v]}
        end
    end
    if next(faces) then return faces end
end

function Runtime.Create(actor)
    local scale = actor:GetActorScale3D()
    assert(scale.X > 0 and math.abs(scale.X - scale.Y) < 1e-4 and math.abs(scale.X - scale.Z) < 1e-4,
        "SDF terrain requires a positive uniform scale")
    local componentClass = UGCObjectUtility.FindClass("ProceduralMeshComponent")
    assert(UE.IsValid(componentClass), "SDF terrain mesh class unavailable")
    local grid = Grid.Create(actor.CellsX, actor.CellsY, actor.CellsZ, actor.CellSizeCm,
        Runtime.GetSurfaceMask(actor), actor.bEnableSdfInterpolation)
    if actor.bEnableDigRegion == true then
        grid.digRegion = Grid.CreateDigRegion(grid, actor.DigRegionCellsX, actor.DigRegionCellsY, actor.DigRegionCellsZ,
            actor.DigRegionOffsetX, actor.DigRegionOffsetY, actor.DigRegionOffsetZ)
    end
    local bIsServer = UGCGameSystem.IsServer()
    local bRenderMeshes = not bIsServer
    local bVertexHealthEnabled = actor.bEnableVertexHealth == true
    local cracks
    local crackClass
    if bRenderMeshes and bVertexHealthEnabled and actor.bEnableCrackOverlay == true
        and UE.IsValid(actor.CrackOverlayMaterial) then
        crackClass = UGCObjectUtility.FindClass("RuntimeMeshComponent")
    end
    if crackClass and UE.IsValid(crackClass) then
        local parameter = actor.CrackProgressParameter
        local offset = actor.CrackOverlayOffsetCm
        local interior = actor.InteriorCrackOverlayMaterial
        local budget = actor.SdfCrackBudgetMs
        if not Grid.IsFinite(budget) or budget <= 0 then budget = 2 end
        cracks = {
            first=1, last=0, jobs={}, budgetSeconds=budget/1000,
            componentClass=crackClass, material=actor.CrackOverlayMaterial, materials={},
            interior=UE.IsValid(interior) and interior ~= actor.CrackOverlayMaterial and interior or nil,
            stages=Grid.Clamp(Grid.PositiveInt(actor.CrackStageCount) or 10, 1, 32),
            parameter=parameter and parameter ~= "" and parameter or "Dissolve",
            startValue=Grid.IsFinite(actor.CrackProgressStart) and actor.CrackProgressStart or 0,
            endValue=Grid.IsFinite(actor.CrackProgressEnd) and actor.CrackProgressEnd or 1,
            offset=Grid.Clamp(Grid.IsFinite(offset) and offset or 0.15, 0, 1) / scale.X,
        }
        grid.bTrackCracks = true
    end
    local bDrawWounds = bRenderMeshes and bVertexHealthEnabled
        and (cracks ~= nil or UE.IsValid(actor.WoundedMaterial) or UE.IsValid(actor.WoundedTexture))
    local vertexMaxHealth = bIsServer and bVertexHealthEnabled
        and (Grid.PositiveInt(actor.VertexMaxHealth) or 1) or nil
    local brushRadiusMultiplier = actor.BrushRadiusMultiplier
    if not Grid.IsFinite(brushRadiusMultiplier) or brushRadiusMultiplier < 1 then brushRadiusMultiplier = 1 end
    local textureTile
    if bRenderMeshes then
        local cells = actor.TextureTileCells
        if not Grid.IsFinite(cells) or cells < 1 then cells = defaultTextureTileCells end
        cells = Grid.Clamp(math.floor(cells), 1, 256)
        local x, y, z = Grid.Position(grid, grid.solidMin[1], grid.solidMin[2], grid.solidMin[3])
        textureTile = {cells=cells, inverseSize=1 / (grid.spacing * cells), x=x, y=y, z=z}
    end
    local state = {actor=actor, grid=grid, componentClass=componentClass, bEnableSdfTiming=false,
        targets={}, collisionComponents={}, initial=Grid.InitialSurfaceChunks(grid), nextInitial=1,
        bIsServer=bIsServer, bUnifiedCollision=actor.bEnableSdfCollisionUnion ~= false,
        protectedRegions={}, collisionDirty={}, changedChunks={},
        scale=scale.X, edits={}, applied=0, fieldApplied=0, pendingGeometry={}, pendingChunks={}, surfaceCache={},
        pendingHits={}, acceptedHitCount=0, cutCount=0, confirmedHitCount=0, predictions={},
        confirmedRecords={}, authorityInbox={}, authorityHead=0,
        vertexMaxHealth=vertexMaxHealth, bDrawWounds=bDrawWounds, pendingInitialWounds=bDrawWounds and {}, cracks=cracks,
        digFaces=bRenderMeshes and Runtime.GetDigFaces(actor, grid),
        materials={}, bRenderMeshes=bRenderMeshes, textureTile=textureTile, schedule=Runtime.CreateSchedule(actor),
        brushRadiusMultiplier=brushRadiusMultiplier}
    --[[
    if bIsServer and actor.bEnablePassageCheck == true then
        local passage = Passage.Create(grid,scale.X,actor,function() return Runtime.TimingNow(actor) end)
        state.passage = passage
        if passage and UGCGameSystem.IsDebug() == true then
            passage.bDebug = actor.bDebugPassage == true
            if actor.bMonitorPassage == true then
                passage.monitor = PerformanceMonitor.New(actor,{bEnabled=true,module="SdfPassage",
                    target=UGCObjectUtility.GetObjectName(actor), metrics={sample=true,regions=true,distance=true,
                        links=true,paths=true,bind=true,sync=true}})
            end
        end
    end
    ]]
    if actor.bEnableSdfTiming ~= true or UGCGameSystem.IsDebug() ~= true then return state end
    state.timingOptions = {
        bHit=actor.bMonitorSdfHit ~= false,
        bSchedule=actor.bMonitorSdfSchedule ~= false,
        bSurface=actor.bMonitorSdfSurface ~= false,
        bZeroFallback=actor.bMonitorSdfZeroFallback == true,
        bFixed=actor.bMonitorSdfFixed == true,
        bSubmission=actor.bMonitorSdfSubmission ~= false,
        bCracks=cracks ~= nil and actor.bMonitorSdfCracks == true,
        bCrackDetails=actor.bMonitorSdfCrackDetails == true,
        bSync=actor.bMonitorSdfSync ~= false,
    }
    local options = state.timingOptions
    Runtime.SetTimingEnabled(state, options.bHit or options.bSchedule or options.bSurface or options.bZeroFallback
        or options.bFixed or options.bSubmission or options.bSync or options.bCracks)
    return state
end

-- 服务端以实心格为单位注册闭区间，首格为 (1,1,1)。共享边界格点也受保护。
-- 仅在增删时复制索引，保证已入队操作保留当时的保护范围。
function Runtime.AddProtectedRegion(terrain, firstCell, lastCell)
    if not UGCGameSystem.IsServer() then return end
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    if not state or not firstCell or not lastCell then return end
    local field, box = state.grid, {}
    for axis, key in ipairs({"X","Y","Z"}) do
        local first, last = Grid.PositiveInt(firstCell[key]), Grid.PositiveInt(lastCell[key])
        if not first or not last or first > last or last > field.solid[axis] then return end
        box[axis] = field.solidMin[axis] + first - 1
        box[axis+3] = field.solidMin[axis] + last
    end
    local handle, regions = {}, {}
    for id, existing in pairs(state.protectedRegions) do regions[id] = existing end
    regions[handle] = box
    state.protectedRegions = regions
    return handle
end

function Runtime.RemoveProtectedRegion(terrain, handle)
    if not UGCGameSystem.IsServer() then return false end
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    if not state or not state.protectedRegions[handle] then return false end
    local regions = {}
    for id, box in pairs(state.protectedRegions) do
        if id ~= handle then regions[id] = box end
    end
    state.protectedRegions = regions
    return true
end

-- 只记录本次新增的忽略项，恢复时保留其他玩法的设置。
function Runtime.IgnoreTerrainCollision(terrain, capsule)
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    if not state or not UE.IsValid(capsule) then return end
    for _, actor in ipairs(capsule:CopyArrayOfMoveIgnoreActors() or {}) do
        if actor == terrain then return {} end
    end
    capsule:IgnoreActorWhenMoving(terrain, true)
    return {terrain}
end

function Runtime.RestoreTerrainCollision(capsule, added)
    if not UE.IsValid(capsule) then return end
    for _, actor in ipairs(added) do
        if UE.IsValid(actor) then capsule:IgnoreActorWhenMoving(actor,false) end
    end
end

-- 仅供本模块使用
function Runtime.GetSectionMaterial(state, section)
    local cached = state.materials[section]
    if cached and UE.IsValid(cached.value) then return cached.value, cached.bUseTangents end

    local name = section == 0 and "Interior" or section == woundSection and "Wounded" or surfaceFields[section]
    if section > woundSection then name = "Dig" .. surfaceFields[section - woundSection] end
    local material = state.actor[name .. "Material"]
    local bUseTangents = UE.IsValid(material)
    if not bUseTangents then
        local texture = state.actor[name .. "Texture"]
        if UE.IsValid(texture) then
            if not UE.IsValid(state.textureMaterial) then
                state.textureMaterial = UE.LoadObject(texturedMaterialPath)
            end
            material = KismetMaterialLibrary.CreateDynamicMaterialInstance(state.actor, state.textureMaterial)
            assert(UE.IsValid(material), "SDF terrain texture material unavailable")
            material:SetTextureParameterValue("Texture", texture)
        else
            if not UE.IsValid(state.defaultMaterial) then
                state.defaultMaterial = UE.LoadObject(defaultMaterialPath)
            end
            material = state.defaultMaterial
        end
    end
    state.materials[section] = {value=material, bUseTangents=bUseTangents}
    return material, bUseTangents
end

-- 仅供本模块使用
function Runtime.ProjectionAxis(geometry, triangle, face)
    if face ~= 0 then return math.ceil(face / 2) end

    local vertices, indices = geometry.vertices, geometry.indices
    local a, b, c = vertices[indices[triangle] + 1], vertices[indices[triangle + 1] + 1], vertices[indices[triangle + 2] + 1]
    local ux, uy, uz = b.X-a.X, b.Y-a.Y, b.Z-a.Z
    local vx, vy, vz = c.X-a.X, c.Y-a.Y, c.Z-a.Z
    local x = math.abs(uy*vz - uz*vy)
    local y = math.abs(uz*vx - ux*vz)
    local z = math.abs(ux*vy - uy*vx)
    -- Project each cut triangle onto the plane on which it has the most area.
    if z >= x and z >= y then return 3 end
    return x >= y and 1 or 2
end

-- 仅供本模块使用
function Runtime.ProjectTexture(tile, point, axis)
    local x, y, z = point.X-tile.x, point.Y-tile.y, point.Z-tile.z
    local scale = tile.inverseSize
    if axis == 1 then return {X=y*scale, Y=z*scale} end
    if axis == 2 then return {X=x*scale, Y=z*scale} end
    return {X=x*scale, Y=y*scale}
end

-- 仅供本模块使用。沿投影 UV 的 +U 求切线，反向面翻转副切线，让法线贴图的 +V 与投影一致。
function Runtime.ProjectTangent(normal, axis)
    local x, y, z = normal.X, normal.Y, normal.Z
    local bFlip = (axis == 1 and x < 0) or (axis == 2 and y > 0) or (axis == 3 and z < 0)
    -- V 轴叉乘法线，按 UV 朝向调整符号。选面使用投影面积最大的轴。
    local tx, ty, tz = -y, x, 0
    if axis == 3 then tx, ty, tz = z, 0, -x end
    local length = math.sqrt(tx*tx + ty*ty + tz*tz)
    if length < 1e-8 then return {TangentX={X=1,Y=0,Z=0}, bFlipTangentY=false} end
    local scale = (bFlip and -1 or 1) / length
    return {TangentX={X=tx*scale,Y=ty*scale,Z=tz*scale}, bFlipTangentY=bFlip}
end

-- 仅供底面组装。投影轴、UV 和已计算的切线也供裂纹组装使用。
function Runtime.AppendRenderTriangle(state, section, geometry, i, face)
    local cache = geometry.crackAttributes
    local axis = geometry.projectionAxes and geometry.projectionAxes[i]
    if not axis then
        axis = Runtime.ProjectionAxis(geometry, i, face)
        if cache and geometry.projectionAxes then geometry.projectionAxes[i] = axis end
    end
    local vertexMap = section.vertexMaps[axis]
    if not vertexMap then
        vertexMap = {}
        section.vertexMaps[axis] = vertexMap
    end
    for j = i, i + 2 do
        local vertex = geometry.indices[j] + 1
        local index = vertexMap[vertex]
        if index == nil then
            index = #section.vertices
            vertexMap[vertex] = index
            local point = geometry.vertices[vertex]
            local normal = geometry.normals[vertex]
            -- 同一几何的各档位共享偏移点。UV 和切线还区分投影轴，可直接沿用底面计算结果。
            local key = cache and (vertex * 3 + axis)
            section.vertices[index+1] = point
            section.normals[index+1] = normal
            if section.tangents then
                local byNormal = cache and cache.tangents[axis]
                local tangent = byNormal and byNormal[normal]
                if not tangent then
                    tangent = Runtime.ProjectTangent(normal, axis)
                    if byNormal then byNormal[normal] = tangent end
                end
                section.tangents[index+1] = tangent
            end
            local uv = cache and cache.uv[key]
            if not uv then
                uv = Runtime.ProjectTexture(state.textureTile, point, axis)
                if cache then cache.uv[key] = uv end
            end
            section.uv[index+1] = uv
        end
        section.indices[#section.indices + 1] = index
    end
end

-- 仅扣血且三角形归档未变时不重新提交。切面重建后即使索引相同也要更新位置。
function Runtime.SameCrackGroup(before, after)
    if before == after then return true end
    if not before or #before ~= #after then return false end
    for i, index in ipairs(after) do
        if before[i] ~= index then return false end
    end
    return true
end

-- 同一地形内共享动态实例，只在首次使用该档或实例失效时创建。
function Runtime.CreateCrackMaterial(state, stage)
    local cracks = state.cracks
    local parent = stage > cracks.stages and cracks.interior or cracks.material
    local material = KismetMaterialLibrary.CreateDynamicMaterialInstance(state.actor, parent)
    if UE.IsValid(material) then
        -- 首档和末档分别落在配置的两端。仅一档时沿用末档。
        local progress = cracks.stages == 1 and 1 or ((stage-1) % cracks.stages) / (cracks.stages-1)
        -- 有些材质的溶解值越高，裂纹反而越少。只映射材质参数，档位仍随受伤程度递增。
        local value = cracks.startValue + (cracks.endValue - cracks.startValue) * progress
        material:SetScalarParameterValue(cracks.parameter, value)
        cracks.materials[stage] = material
    end
    return material
end

-- 裂纹只占用客户端显示预算。队列保留每个区块的一个位置，新命中覆盖旧进度。
function Runtime.HasCrackWork(state)
    local cracks = state.cracks
    return cracks ~= nil and cracks.first <= cracks.last
end

function Runtime.ReleaseCrackJob(job)
    if job.target.crackJob == job then job.target.crackJob = nil end
    local ops = job.ops
    if not ops.monitor then return end
    if job.compareBatch then
        -- 被覆盖的任务也消耗了已执行的分档工作。未提交的半成品不计入下方三类。
        ops.monitor:AddCount("crack_evaluated", job.evaluated)
        ops.monitor:AddCount("crack_added", job.added)
        ops.monitor:AddCount("crack_regraded", job.regraded)
        ops.monitor:AddCount("crack_resubmitted", job.submitted - job.added - job.regraded)
    end
    ops.monitor:AddCount("crack_triangles", job.submitted)
    ops.pending = ops.pending - 1
    if ops.bClosed and ops.pending == 0 then ops.monitor:Destroy() end
end

function Runtime.CancelCracks(state)
    local cracks = state.cracks
    if not cracks then return end
    for i = cracks.first, cracks.last do Runtime.ReleaseCrackJob(cracks.jobs[i]) end
    cracks.first, cracks.last, cracks.jobs = 1, 0, {}
    cracks.spareSection = nil
end

-- 格点可能先于网格提交发生变化，旧任务下一次唤醒时不能继续读新血量或提交旧面。
function Runtime.InvalidateCracks(state, chunk)
    local target = state.targets[chunk.key]
    local render = target and target.render
    if render and render.crackJob then render.crackVersion = render.crackVersion + 1 end
end

function Runtime.ClearCrackGroups(target)
    if target.crackGroups and UE.IsValid(target.crackComponent) then
        for stage in pairs(target.crackGroups) do Mesh.ClearSection(target.crackComponent, stage-1) end
    end
    target.crackGroups = nil
end

-- 仅专项监控使用。各段按顺序清除或替换，先保留本次刷新前的覆盖集合。
function Runtime.PreviousCrackCoverage(target, old)
    if not target.crackGroups then return old and old.before end
    local before = {}
    for stage, group in pairs(target.crackGroups) do
        before[stage] = group.coverage
    end
    return before
end

function Runtime.QueueCracks(state, target, geometry, ops, wound)
    local cracks = state.cracks
    local health, maximum = state.grid.vertexHealth, state.grid.crackMaxHealth
    -- 首次扣血尚未细分就回滚时，空的裂纹平面仍可在下一次命中时追加小格。
    local bDamaged = cracks and maximum and health and next(health)
        and (#geometry.indices > 0 or geometry.crackPlane ~= nil)
    local old = target.crackJob
    local compareBatch = ops and ops.CompareCrackBatch
    local before = compareBatch and bDamaged and Runtime.PreviousCrackCoverage(target, old)
    -- 换面时马上清段。单纯扣血时保留显示，直到对应材质段可以完整替换。
    if not wound or not bDamaged then Runtime.ClearCrackGroups(target) end
    if not bDamaged and not old then return end
    target.crackVersion = (target.crackVersion or 0) + 1
    if not bDamaged then return end
    local changed = wound and wound.crackKeys
    if target.bCrackRescan or (geometry.crackMaximum and geometry.crackMaximum ~= maximum)
        or (target.crackGroups and not UE.IsValid(target.crackComponent)) then
        changed = nil
    end
    target.bCrackRescan = nil
    local index = cracks.last + 1
    if old then
        index = old.index
        if changed and old.changed and old.geometry == geometry and old.maximum == maximum then
            for key in pairs(old.changed) do changed[key] = true end
        else
            changed = nil
        end
        Runtime.ReleaseCrackJob(old)
    else
        cracks.last = index
    end
    if ops then ops.pending = ops.pending + 1 end
    local job = {
        index=index, version=target.crackVersion, target=target, geometry=geometry,
        ops=ops or Runtime, health=health, maximum=maximum, changed=changed,
        stages=cracks.stages, bSeparateInterior=cracks.interior ~= nil,
        stageCount=cracks.interior and 2*cracks.stages or cracks.stages,
        previous=target.crackGroups, groups={}, stage=1,
    }
    if wound and (target.bNeedsGrid or geometry.crackPlane) then
        job.planeChunk = wound
        job.subdivision = old and old.geometry == geometry and old.subdivision
    end
    if ops then job.submitted = 0 end
    if compareBatch then
        job.compareBatch, job.before = compareBatch, before
        job.evaluated, job.added, job.regraded = 0, 0, 0
    end
    cracks.jobs[index], target.crackJob = job, job
end

-- 切开后索引会重排，格点键也可能由多个交点共用。用偏移前的局部坐标识别同一片三角形。
-- 诊断键按几何缓存，仅开启裂纹三角形详细统计且该三角确实参与构网时生成。
function Runtime.CrackPointKey(geometry, vertex)
    local keys = geometry.crackPointKeys
    local key = keys[vertex]
    if not key then
        local p = geometry.vertices[vertex]
        key = string.format("%.17g,%.17g,%.17g", p.X+0, p.Y+0, p.Z+0)
        keys[vertex] = key
    end
    return key
end

function Runtime.CrackTriangleKey(geometry, i)
    local keys = geometry.crackTriangleKeys
    local key = keys[i]
    if key then return key end
    local indices = geometry.indices
    local a = Runtime.CrackPointKey(geometry, indices[i]+1)
    local b = Runtime.CrackPointKey(geometry, indices[i+1]+1)
    local c = Runtime.CrackPointKey(geometry, indices[i+2]+1)
    if a > b then a, b = b, a end
    if b > c then b, c = c, b end
    if a > b then a, b = b, a end
    key = a .. "|" .. b .. "|" .. c
    keys[i] = key
    return key
end

-- 仅比较本批要提交的三角，不扫描整个旧网格。旧段集合随对应分组释放。
function Runtime.CompareCrackBatch(job, group, first, last)
    local geometry, section = job.geometry, job.section
    if not geometry.crackTriangleKeys then
        geometry.crackTriangleKeys, geometry.crackPointKeys = {}, {}
    end
    if first == 1 then
        group.coverage = {}
        section.added, section.regraded = 0, 0
    end
    local before, stage = job.before, job.stage
    local same = before and before[stage]
    for j = first, last do
        local key = Runtime.CrackTriangleKey(geometry, group[j])
        group.coverage[key] = true
        if not (same and same[key]) then
            local prior
            if before then
                for oldStage, coverage in pairs(before) do
                    if coverage[key] then prior = oldStage; break end
                end
            end
            if not prior then
                section.added = section.added+1
            elseif (prior-1) % job.stages ~= (stage-1) % job.stages then
                section.regraded = section.regraded+1
            end
        end
    end
end

-- 仅供裂纹队列使用。每块地形最多保留一套已提交的数组，取出后由当前任务独占。
function Runtime.TakeCrackSection(cracks)
    local section = cracks.spareSection
    if section then
        cracks.spareSection = nil
        -- 上一段用过的编号全部小于新起点。复用投影轴映射，不必反复建表或清空散列键。
        section.indexBase = section.indexBase + section.vertexCount
    else
        section = Mesh.NewGeometry()
        section.tangents, section.vertexMaps, section.indexBase = {}, {{},{},{}}, 0
    end
    section.vertexCount = 0
    return section
end

-- 仅段内复用索引，不同档位共享几何属性。完成组装后再单独调度引擎提交。
function Runtime.BuildCrackMesh(state, job, group)
    local geometry, section = job.geometry, job.section
    if not section then
        geometry.crackAttributes = geometry.crackAttributes or {positions={}, uv={}, tangents={{},{},{}}}
        section = Runtime.TakeCrackSection(state.cracks)
        job.section = section
    end
    local cache, offset = geometry.crackAttributes, state.cracks.offset
    local positions, records = cache.positions, geometry.crackRecords
    local uvCache, tangentCache = cache.uv, cache.tangents
    local src, points, normals = geometry.indices, geometry.vertices, geometry.normals
    local axes, maps, indexBase = geometry.projectionAxes, section.vertexMaps, section.indexBase
    local vertices, indices, outNormals = section.vertices, section.indices, section.normals
    local tangents, uv = section.tangents, section.uv
    local first = job.nextTriangle or 1
    local count, cursor = section.vertexCount, (first-1)*3
    local last = math.min(#group, first + crackBatchTriangles - 1)
    for j = first, last do
        local i = group[j]
        local axis = axes[i]
        if not axis then
            axis = Runtime.ProjectionAxis(geometry, i, geometry.faces[src[i]+1])
            axes[i] = axis
        end
        local map = maps[axis]
        local byNormal = tangentCache[axis]
        for k = i, i+2 do
            local v = src[k]+1
            local index = map[v]
            if not index or index < indexBase then
                index = indexBase + count
                map[v] = index
                count = count+1
                local normal = normals[v]
                local shifted = positions[v]
                if not shifted then
                    -- 增量更新只沿用位置和法线未变的记录。整块重建或首次细分时没有记录。
                    local record = records and records[v]
                    if record and record.crackOffset == offset then
                        shifted = record.crackPosition
                    else
                        local p = points[v]
                        shifted = {X=p.X+normal.X*offset, Y=p.Y+normal.Y*offset, Z=p.Z+normal.Z*offset}
                        if record then record.crackOffset, record.crackPosition = offset, shifted end
                    end
                    positions[v] = shifted
                end
                local tangent = byNormal[normal]
                if not tangent then
                    tangent = Runtime.ProjectTangent(normal, axis)
                    byNormal[normal] = tangent
                end
                local key = v*3+axis
                local coord = uvCache[key]
                if not coord then
                    coord = Runtime.ProjectTexture(state.textureTile, points[v], axis)
                    uvCache[key] = coord
                end
                vertices[count], outNormals[count] = shifted, normal
                tangents[count], uv[count] = tangent, coord
            end
            cursor = cursor+1
            indices[cursor] = index - indexBase
        end
    end
    section.vertexCount = count
    job.nextTriangle = last+1
    job.bReady = last == #group
    if job.bReady then
        -- 新段从头覆盖旧数组，只清除未覆盖的尾部。跨帧构建期间数组由本任务独占。
        for i = #vertices, count+1, -1 do
            vertices[i], outNormals[i], tangents[i], uv[i] = nil, nil, nil, nil
        end
        for i = #indices, cursor+1, -1 do indices[i] = nil end
    end
end

function Runtime.SubmitCrackMesh(state, job, group)
    local target, stage, section = job.target, job.stage, job.section
    local component = target.crackComponent
    if not UE.IsValid(component) then
        component = Runtime.CreateChunkComponent(state, "Cracks_" .. target.chunkKey, true, state.cracks.componentClass)
        target.crackComponent, target.crackGroups = component, nil
    end
    local material = state.cracks.materials[stage]
    if not UE.IsValid(material) then material = job.ops.CreateCrackMaterial(state, stage) end
    local live = target.crackGroups or {}
    -- OE 移动端原地更新双 UV 段会触发 RuntimeMeshCore.h:362。先清段再建，段号与档位一一对应。
    if live[stage] then Mesh.ClearSection(component, stage-1) end
    live[stage] = nil
    if UE.IsValid(material) then
        component:CreateMeshSection_Blueprint(stage-1, section.vertices, section.indices, section.normals,
            section.tangents, section.uv, section.uv, {}, false, false, false, 0)
        component:SetMaterial(stage-1, material)
        live[stage], target.crackGroups = group, live
        if job.ops.monitor then job.submitted = job.submitted + #group end
        if job.compareBatch then
            job.added = job.added + section.added
            job.regraded = job.regraded + section.regraded
        end
    end
    -- 仅复用有界的数组和数字映射。不同段的编号范围不重叠。
    if #group <= maxReusableCrackTriangles then
        section.added, section.regraded = nil, nil
        state.cracks.spareSection = section
    end
    job.section, job.nextTriangle, job.bReady = nil, nil, nil
end

function Runtime.StepCracks(state, job)
    local target = job.target
    -- 命中只入队，检查是否需要扩展平面也放在裂纹预算内。
    if job.planeChunk then
        job.subdivision = Surface.PrepareCrackSubdivision(job.planeChunk, job.geometry, job.changed, job.subdivision)
        job.planeChunk = nil
    end
    if job.subdivision then
        local subdivide = job.ops.SubdivideCrackChunk or Surface.StepCrackSubdivision
        local geometry = subdivide(state.grid, job.subdivision)
        if geometry then
            if job.changed then
                local covered = geometry.crackPlane.covered
                for key in pairs(job.changed) do covered[key] = true end
            end
            job.geometry, target.geometry = geometry, geometry
            if job.ops.monitor and job.subdivision.bAddedCells then
                job.ops.monitor:AddCount("crack_subdivided_chunks", 1)
            end
            target.bNeedsGrid, job.subdivision = false, nil
        end
        return
    end
    if not job.bGrouped then
        local step = job.ops.StepCrackGroups or Surface.StepCrackGroups
        job.bGrouped = step(job)
        return
    end
    while job.stage <= job.stageCount do
        local stage = job.stage
        local group = job.groups[stage]
        local old = target.crackGroups and target.crackGroups[stage]
        if job.bReady then
            job.ops.SubmitCrackMesh(state, job, group)
            job.stage = stage+1
            return
        elseif group and (job.section or not Runtime.SameCrackGroup(old, group)
            or not UE.IsValid(target.crackComponent)) then
            local first = job.nextTriangle or 1
            job.ops.BuildCrackMesh(state, job, group)
            if job.compareBatch then job.compareBatch(job, group, first, job.nextTriangle-1) end
            return
        elseif old and not group then
            if UE.IsValid(target.crackComponent) then Mesh.ClearSection(target.crackComponent, stage-1) end
            target.crackGroups[stage] = nil
            job.stage = stage+1
            return
        end
        job.stage = stage+1
    end
    job.geometry.crackMaximum = job.maximum
    if target.crackGroups and not next(target.crackGroups) then target.crackGroups = nil end
    return true
end

-- 与地形分帧互不等待。只统计实际执行片段，不将排队和跨帧等待算入裂纹耗时。
function Runtime.AdvanceCracks(state)
    if not Runtime.HasCrackWork(state) then return end
    local cracks = state.cracks
    local start = Runtime.WorkClock(state)
    local deadline = start + cracks.budgetSeconds
    repeat
        local job = cracks.jobs[cracks.first]
        local target, monitor = job.target, job.ops.monitor
        local bDone, now
        if target.crackVersion ~= job.version then
            target.bCrackRescan = true
            bDone = true
        else
            repeat
                bDone = Runtime.StepCracks(state, job)
                now = Runtime.WorkClock(state)
            until bDone or now >= deadline
            if monitor then monitor:Record("crack_overlay", now-start) end
        end
        if not bDone then return end
        cracks.jobs[cracks.first] = nil
        cracks.first = cracks.first + 1
        Runtime.ReleaseCrackJob(job)
        if cracks.first > cracks.last then
            cracks.first, cracks.last = 1, 0
            return
        end
        start = Runtime.WorkClock(state)
    until start >= deadline
end

function Runtime.SubmitRenderedSections(state, target, geometry, crackOps, initialWound)
    if not geometry.bFixed and state.cracks and target.bDisableCollision and not target.bNeedsGrid then
        geometry.crackAttributes = {positions={}, uv={}, tangents={{},{},{}}}
    end
    local sections = {}
    local faces, indices = geometry.faces, geometry.indices
    local health = not geometry.bFixed and state.bDrawWounds and not state.cracks and target.bDisableCollision and state.grid.vertexHealth
    local wounded = health and next(health) and {}
    for i = 1, #indices, 3 do
        local face = faces[indices[i] + 1]
        local sectionIndex = face
        if wounded and face ~= 0 then
            for j = i, i + 2 do
                local vertex = indices[j] + 1
                if wounded[vertex] == nil then
                    wounded[vertex] = Grid.IsWoundedSurfaceVertex(state.grid, geometry.vertices[vertex])
                end
                if wounded[vertex] then
                    sectionIndex = woundSection
                    break
                end
            end
        end
        local dig = not geometry.bFixed and state.digFaces and state.digFaces[sectionIndex]
        if dig then
            -- 初始平面已在区域边界分段，切削后每片三角形都在一格内，重心即可判定归属。
            local points = geometry.vertices
            local a, b, c = points[indices[i]+1], points[indices[i+1]+1], points[indices[i+2]+1]
            local u, v = (a[dig.u]+b[dig.u]+c[dig.u])/3, (a[dig.v]+b[dig.v]+c[dig.v])/3
            if u >= dig.u0 and u <= dig.u1 and v >= dig.v0 and v <= dig.v1 then
                sectionIndex = woundSection + face
            end
        end
        local section = sections[sectionIndex]
        if not section then
            section = Mesh.NewGeometry()
            local material, bUseTangents = Runtime.GetSectionMaterial(state, sectionIndex)
            section.material = material
            if bUseTangents and not target.bSkipTangents then section.tangents = {} end
            section.vertexMaps = {}
            sections[sectionIndex] = section
        end
        Runtime.AppendRenderTriangle(state, section, geometry, i, face)
    end

    local active = target.sections
    local lastSection = state.digFaces and woundSection + #surfaceFields or woundSection
    for face = 0, lastSection do
        local section = sections[face]
        if section then
            Mesh.Submit(target, section, face)
            if not active[face] then
                target.component:SetMaterial(face, section.material)
            end
            active[face] = true
        elseif active[face] then
            Mesh.ClearSection(target.component, face)
            active[face] = nil
        end
    end
    if not geometry.bFixed and target.bDisableCollision and (state.cracks or target.crackGroups) then
        Runtime.QueueCracks(state, target, geometry, crackOps, initialWound)
    end
end

-- 覆盖层只补受伤小格。旧版材质替换仍在首次受伤时细分整块平面，碰撞保持原样。
function Runtime.SubmitWoundGeometry(state, chunk, render, crackOps)
    state.changedChunks[chunk.key] = chunk
    if state.cracks then
        if state.pendingInitialWounds[chunk.key] then
            -- 初始区块已经受伤时先提交原底面，再分帧细分并按完整血量重算。
            render.bCrackRescan = true
            Runtime.SubmitRenderedSections(state, render, render.geometry, crackOps, chunk)
        else
            Runtime.QueueCracks(state, render, render.geometry, crackOps, chunk)
        end
        return
    end
    if render.bNeedsGrid then
        local base, last = Grid.ChunkBounds(state.grid, chunk)
        render.geometry = Surface.BuildInitialChunk(state.grid, base, last, true)
        render.bNeedsGrid = false
    end
    Runtime.SubmitRenderedSections(state, render, render.geometry, crackOps)
end

-- 仅供本模块将完整边界提交成一个碰撞网格，按位置合并材质或法线分开的顶点。
function Runtime.SubmitCollision(target, geometry)
    local collision = Mesh.NewGeometry()
    local byPosition, vertexMap = {}, {}
    for index, point in ipairs(geometry.vertices) do
        local byY = byPosition[point.X]
        if not byY then byY = {}; byPosition[point.X] = byY end
        local byZ = byY[point.Y]
        if not byZ then byZ = {}; byY[point.Y] = byZ end
        local unique = byZ[point.Z]
        if unique == nil then
            unique = #collision.vertices
            collision.vertices[unique + 1] = point
            byZ[point.Z] = unique
        end
        vertexMap[index] = unique
    end
    for i, index in ipairs(geometry.indices) do collision.indices[i] = vertexMap[index + 1] end
    Mesh.Submit(target, collision, nil)
end

-- 仅供本模块使用。翻越校验需要双端共用同一个命中 Actor，区块网格仍由各端独立生成。
function Runtime.CreateChunkComponent(state, key, bRenderOnly, componentClass)
    local name = (bRenderOnly and "SdfRender_" or "SdfChunk_") .. key
    local component = STExtraBlueprintFunctionLibrary.FindOrCreateComponent(
        state.actor, componentClass or state.componentClass, name, not bRenderOnly, true)
    assert(UE.IsValid(component), "SDF mesh component unavailable: " .. name)
    local snap = EAttachmentRule.SnapToTarget
    local bAttached = component:K2_AttachToComponent(UGCActorComponentUtility.GetRootComponent(state.actor),
        "", snap, snap, snap, false)
    assert(bAttached, "SDF mesh attachment failed: " .. name)
    component.bGenerateOverlapEvents = false
    component:SetReceivesDecals(false)
    if bRenderOnly then
        component:SetCollisionEnabled(0)
    else
        -- 保留原来的各通道响应，只将碰撞类别设为原生翻越可识别的静态地形。
        component:SetCollisionProfileName("BlockAllDynamic")
        component:SetCollisionObjectType(ECollisionChannel.ECC_WorldStatic)
        state.collisionComponents[component] = true
    end
    return component
end

function Runtime.Submit(state, chunk, geometry, crackOps)
    if state.grid.edited[chunk.key] then state.changedChunks[chunk.key] = chunk end
    local target = state.targets[chunk.key]
    if not target then
        if #geometry.indices == 0 then return end
        local component = Runtime.CreateChunkComponent(state, chunk.key, false)
        target = {component=component, meshBinding=state.meshBinding, sections={}}
        if state.bRenderMeshes and (state.bUnifiedCollision or state.bDrawWounds or state.digFaces) then
            local renderComponent = Runtime.CreateChunkComponent(state, chunk.key, true)
            component:SetVisibility(false, false, false)
            target.render = {component=renderComponent, meshBinding=state.meshBinding, sections={}, bDisableCollision=true}
        end
        state.targets[chunk.key] = target
    end
    local display = not geometry.bFixed and state.digFaces and Surface.DigRegionGeometry(state.grid, chunk, geometry, state.digFaces) or geometry
    if target.render then
        if state.bUnifiedCollision then
            Runtime.SubmitCollision(target, geometry)
        else
            Mesh.Submit(target, geometry, nil)
        end
        if state.bDrawWounds and not geometry.bFixed then
            target.render.chunkKey = chunk.key
            target.render.geometry = display
            target.render.bNeedsGrid = not state.grid.edited[chunk.key]
        end
        -- 若初始化前已经切开该区块，仍要先提交完整底面，不能只更新裂纹。
        if target.render.bNeedsGrid and state.pendingInitialWounds and state.pendingInitialWounds[chunk.key] then
            Runtime.SubmitWoundGeometry(state, chunk, target.render, crackOps)
        else
            Runtime.SubmitRenderedSections(state, target.render, display, crackOps)
        end
    elseif state.bRenderMeshes then
        Runtime.SubmitRenderedSections(state, target, display)
    elseif state.bUnifiedCollision then
        Runtime.SubmitCollision(target, geometry)
    else
        Mesh.Submit(target, geometry, nil)
    end
    if state.pendingInitialWounds then state.pendingInitialWounds[chunk.key] = nil end
    state.meshBinding = target.meshBinding
end

-- 仅供本模块使用
function Runtime.SubmitPendingChunk(state, chunk, profile)
    local crackOps = profile and profile.crackOps
    local key = chunk.key
    if chunk.bVisualOnly then
        local target = state.targets[key]
        local render = target and target.render
        if render then Runtime.SubmitWoundGeometry(state, chunk, render, crackOps) end
    else
        Runtime.Submit(state, chunk, state.pendingGeometry[key], crackOps)
    end
    state.pendingChunks[key], state.pendingGeometry[key], state.collisionDirty[key] = nil, nil, nil
    if profile and profile.bSubmission then profile.chunks = profile.chunks+1 end
end

function Runtime.FlushGeometry(state, profile)
    local immediate = state.immediateTiming
    profile = profile or immediate
    local ops = profile and profile.operations or Runtime
    for _, chunk in pairs(state.pendingChunks) do ops.SubmitPendingChunk(state, chunk, profile) end
    if immediate then
        if immediate.bSchedule then Runtime.CountWorkFrame(immediate, immediate.firstWorkAt) end
        Runtime.ReportTiming(state, immediate, 1)
        state.immediateTiming = nil
    end
end

local function BuildExitExtension(state)
    local tags = state.actor.Tags
    if not tags then return end
    for i = 1, tags:Num() do
        local length, center, width, depth = tags:Get(i):match("^TombExitExtension:([^:]+):([^:]+):([^:]+):([^:]+)$")
        length, center, width, depth = tonumber(length), tonumber(center), tonumber(width), tonumber(depth)
        if Grid.IsFinite(length) and Grid.IsFinite(center) and Grid.IsFinite(width) and Grid.IsFinite(depth) then
            local geometry = Surface.BuildExitExtension(state.grid, length, center, width, depth)
            if geometry then
                Runtime.Submit(state, {key="TombExit"}, geometry)
                -- Keep physical collision, but never accept shovel hits on this fixed component.
                state.collisionComponents[state.targets.TombExit.component] = nil
                return
            end
        end
    end
end

function Runtime.BuildInitial(state)
    if state.nextInitial == 1 and not state.targets.TombExit then BuildExitExtension(state) end
    local last = math.min(#state.initial, state.nextInitial + chunksPerTick - 1)
    for i = state.nextInitial, last do
        local chunk = state.initial[i]
        if not state.targets[chunk.key] and not state.pendingChunks[chunk.key] then
            local geometry = Surface.BuildChunk(state.grid, chunk)
            local schedule = state.schedule
            if schedule and schedule.mode == modeFrames and schedule.initialSubmitCount < 6 then
                local started = Runtime.WorkClock(state)
                Runtime.Submit(state, chunk, geometry)
                -- The first submission also warms up the mesh and material bindings.
                if schedule.initialSubmitCount > 0 then
                    schedule.initialSubmitSeconds = schedule.initialSubmitSeconds + Runtime.WorkClock(state) - started
                end
                schedule.initialSubmitCount = schedule.initialSubmitCount + 1
            else
                Runtime.Submit(state, chunk, geometry)
            end
        end
        state.nextInitial = i + 1
    end
    state.bReady = state.nextInitial > #state.initial
    local schedule = state.schedule
    if state.bReady and schedule and schedule.mode == modeFrames and not schedule.frameEstimateSeconds then
        Runtime.CalibrateFrameSchedule(state)
    end
end

function Runtime.ToLocal(state, worldPoint)
    local localPoint = KismetMathLibrary.InverseTransformLocation(state.actor:GetTransform(),
        Vector.New(worldPoint.X, worldPoint.Y, worldPoint.Z))
    return {X=localPoint.X, Y=localPoint.Y, Z=localPoint.Z}
end

-- 命中判定使用地形局部厘米坐标，容差仅用于抵消世界坐标变换的浮点误差。
function Runtime.IsDigPointAllowed(state, worldPoint)
    local region = state.grid.digRegion
    if not region then return true end
    if region.bEmpty or not Grid.IsFiniteVector(worldPoint) then return false end
    local point = Runtime.ToLocal(state, worldPoint)
    local lower, upper = region.lower, region.upper
    local tolerance = 0.01
    return point.X >= lower[1] - tolerance and point.X <= upper[1] + tolerance
        and point.Y >= lower[2] - tolerance and point.Y <= upper[2] + tolerance
        and point.Z >= lower[3] - tolerance and point.Z <= upper[3] + tolerance
end

-- A cut wall can face upwards. It is part of the original surface only on an enabled outer plane.
function Runtime.IsOuterSurfaceHit(state, hitPoint, hitNormal)
    local point = Runtime.ToLocal(state, hitPoint)
    local direction = KismetMathLibrary.InverseTransformDirection(state.actor:GetTransform(),
        Vector.New(hitNormal.X, hitNormal.Y, hitNormal.Z))
    local coordinates, components = {point.X, point.Y, point.Z}, {direction.X, direction.Y, direction.Z}
    local field = state.grid
    local tolerance = math.max(0.05, field.spacing * 0.001)
    for axis = 1, 3 do
        local component = components[axis]
        if math.abs(component) >= 0.99 then
            local bMaximum = component > 0
            local face = bMaximum and axis * 2 or axis * 2 - 1
            local boundary = bMaximum and field.solidMax[axis] or field.solidMin[axis]
            local plane = field.origin[axis] + boundary * field.spacing
            if field.exposed[face] and math.abs(coordinates[axis] - plane) <= tolerance then return true end
        end
    end
    return false
end

-- 仅供本模块使用。合并同一批或同一帧的扣血格点。没有键的回滚要求全量刷新。
function Runtime.MergeCrackKeys(pending, chunk)
    if not pending.bVisualOnly or not pending.crackKeys then return end
    if not chunk.crackKeys then
        pending.crackKeys = nil
        return
    end
    for key in pairs(chunk.crackKeys) do pending.crackKeys[key] = true end
end

-- 仅供本模块使用。构建待提交的区块几何或残血表面。
function Runtime.BuildPendingChunk(state, chunk, changedRows, profile, job)
    profile = profile and profile.bSurface and profile
    if chunk.bVisualOnly then
        if state.pendingChunks[chunk.key] then
            Runtime.MergeCrackKeys(state.pendingChunks[chunk.key], chunk)
        elseif state.targets[chunk.key] then
            state.pendingChunks[chunk.key] = chunk
        elseif state.pendingInitialWounds then
            state.pendingInitialWounds[chunk.key] = true
        end
        return 0
    end
    local cache = state.surfaceCache
    if not cache then
        cache = {}
        state.surfaceCache = cache
    end
    local geometry
    if not job then
        geometry = Surface.UpdateChunk(state.grid, chunk, changedRows, cache, profile)
    elseif not job.chunkUpdate then
        job.chunkUpdate = Surface.BeginChunkUpdate(state.grid, chunk, changedRows, cache, profile)
        return
    else
        geometry = Surface.StepChunkUpdate(job.chunkUpdate)
        if not geometry then return end
        job.chunkUpdate = nil
    end
    local triangles = #geometry.indices / 3
    if profile then
        profile.triangles = profile.triangles + triangles
        profile.visitedCells = (profile.visitedCells or 0) + geometry.visitedCells
    end
    state.pendingChunks[chunk.key] = chunk
    state.pendingGeometry[chunk.key] = geometry
    return triangles
end

function Runtime.ResolveShovelLevel(attacker)
    if not UGCGameSystem.IsServer() then return end
    local playerState = UGCGameSystem.GetPlayerStateByPlayerPawn(attacker)
    return UE.IsValid(playerState) and Grid.PositiveInt(playerState.ShovelLevel) or 1
end

-- 仅供本模块校验表中的额外笔刷放大倍率。
function Runtime.ValidBrushMultiplier(value)
    if Grid.IsFinite(value) and value >= 1 then return value end
end

-- 仅供本模块使用。按等级降序查找，力量和范围倍率各自沿用最近的低等级有效值。
function Runtime.ReadShovelLevels(dataTable)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(dataTable) then return end
    local rows = UGCGameSystem.GetDataTableData(dataTable)
    if not rows then return end
    local levels = {}
    for name, row in pairs(rows) do
        local level = Grid.PositiveInt(row.Level)
        local strength = row.StrengthMultiplier
        if not Grid.IsFinite(strength) or strength <= 0 then strength = nil end
        local brush = Runtime.ValidBrushMultiplier(row.BrushMultiplier)
        if level and (strength or brush) then
            levels[#levels + 1] = {name=tostring(name), level=level, strengthMultiplier=strength, brushMultiplier=brush}
        end
    end
    if #levels == 0 then return end
    table.sort(levels, function(a, b)
        if a.level == b.level then return a.name < b.name end
        return a.level > b.level
    end)
    return levels
end

function Runtime.ResolveShovelDigSettings(level)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    local strength, brush
    if UE.IsValid(game) then
        if not game.SdfShovelLevels then
            game.SdfShovelLevels = Runtime.ReadShovelLevels(game.ShovelLevelTable)
        end
        level = Grid.PositiveInt(level) or 1
        for _, row in ipairs(game.SdfShovelLevels or {}) do
            if row.level <= level then
                strength = strength or row.strengthMultiplier
                brush = brush or row.brushMultiplier
                if strength and brush then break end
            end
        end
    end
    return {strengthMultiplier=strength or 1, brushMultiplier=brush or 1}
end

-- 仅供本模块使用。按推荐面板力量排序，跳过大厅、无效行及重复锚点。
function Runtime.ReadStrengthAnchors()
    if not UGCGameSystem.IsServer() then return end
    local index = GameData.GetAreaIndex()
    if not index then return end
    local rows = {}
    for id, row in pairs(index.ByID) do
        if id > 0 then
            local panel = tonumber(BigNumber.ParseConfig(row.StrengthNeed) or "")
            local power, brush = row.ActualStrength, row.StrengthBrushMultiplier
            if Grid.IsFinite(panel) and panel > 0 and Grid.IsFinite(power) and power > 0
                and Grid.IsFinite(brush) and brush > 0 then
                rows[#rows+1] = {id=id, panel=panel, power=power, brush=brush}
            end
        end
    end
    if #rows == 0 then return end
    table.sort(rows, function(a, b)
        if a.panel == b.panel then return a.id < b.id end
        return a.panel < b.panel
    end)
    local anchors = {}
    for _, row in ipairs(rows) do
        local prev = anchors[#anchors]
        if not prev or row.panel > prev.panel then
            if prev then row.logSpan = math.log(row.panel / prev.panel) end
            anchors[#anchors+1] = row
        end
    end
    return anchors
end

-- 仅供本模块使用。首段从零线性增长，末段延续最后一段斜率，不按玩家所在区域切档。
function Runtime.EvaluateStrength(anchors, panel)
    local lower = anchors[1]
    if panel <= lower.panel then
        local t = panel / lower.panel
        return lower.power * t, lower.brush * t
    end
    for i = 2, #anchors do
        local upper = anchors[i]
        if panel <= upper.panel or i == #anchors then
            local t = math.log(panel / lower.panel) / upper.logSpan
            return lower.power + (upper.power - lower.power) * t,
                lower.brush + (upper.brush - lower.brush) * t
        end
        lower = upper
    end
    return lower.power, lower.brush
end

function Runtime.ResolveStrengthDigSettings(attacker)
    if not UGCGameSystem.IsServer() then return end
    local playerState = UGCGameSystem.GetPlayerStateByPlayerPawn(attacker)
    if not UE.IsValid(playerState) or not playerState.bStrengthLoaded then return end
    -- 存档和训练仍用精确整数字符串，只有挖掘插值需要浮点数。
    local panel = tonumber(playerState.PlayerStrength)
    if not Grid.IsFinite(panel) or panel < 0 then return end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return end
    if not game.SdfStrengthAnchors then game.SdfStrengthAnchors = Runtime.ReadStrengthAnchors() end
    if game.SdfStrengthAnchors then
        return Runtime.EvaluateStrength(game.SdfStrengthAnchors, panel)
    end
end

-- 已入队的操作沿用命中时的保护区快照，空表也有效。仅服务端直接调用时补取当前范围。
function Runtime.ApplyGridEdit(state, operation, profile)
    if state.bIsServer and operation.protection == nil then operation.protection = state.protectedRegions end
    local prediction = operation.prediction
    local edit = Grid.SubtractBrush(state.grid, operation.shapes, operation.protection,
        operation.vertexDamage, operation.vertexMaxHealth, state.bDrawWounds, prediction and not prediction.bConfirmed,
        profile and profile.bSurface)
    if Runtime.HasCrackWork(state) then
        for _, chunk in ipairs(edit.chunks) do Runtime.InvalidateCracks(state, chunk) end
        if edit.woundChunks then
            for _, chunk in pairs(edit.woundChunks) do Runtime.InvalidateCracks(state, chunk) end
        end
    end
    if prediction and not prediction.bConfirmed then prediction.edit = edit end
    if not state.bIsServer and operation.hitId then
        state.fieldApplied = operation.hitId
        if state.confirmedRecords then state.confirmedRecords[operation.hitId] = nil end
    end
    if profile and profile.bHit then
        profile.samples = profile.samples + edit.changedSamples
        profile.damaged = profile.damaged + edit.damagedSamples
        profile.protected = profile.protected + edit.protectedWrites
    end
    if profile and profile.bSurface then
        local counts = profile.counts
        counts.classChangedSamples = (counts.classChangedSamples or 0) + edit.classChangedSamples
    end
    if state.bIsServer then
        if state.passage then Passage.Invalidate(state.passage,edit) end
        for _, chunk in ipairs(edit.chunks) do state.collisionDirty[chunk.key] = true end
        if profile and profile.bHit and operation.swing then
            local result = edit.changedSamples > 0 and "samples_changed"
                or (edit.damagedSamples > 0 and "health_damaged")
                or (edit.protectedWrites > 0 and "protected" or "no_sample_change")
            ugcprint(string.format("[SdfMelee] swing=%s result=%s samples=%d protected_writes=%d damaged_samples=%d",
                operation.swing,result,edit.changedSamples,edit.protectedWrites,edit.damagedSamples))
        end
    end
    return edit
end

function Runtime.Apply(state, operation)
    local profile = operation.profile
    local ops = profile and profile.operations or Runtime
    local edit = ops.ApplyGridEdit(state, operation, profile)
    Runtime.FinalizeHitField(state, operation, edit)
    local triangleCount = 0
    for _, chunk in ipairs(edit.chunks) do
        triangleCount = triangleCount + ops.BuildPendingChunk(state, chunk, edit.changedRows, profile)
    end
    return edit.changedSamples, #edit.chunks, triangleCount, edit.damagedSamples
end

-- 仅供本模块使用
function Runtime.AppendDirty(edit, dirty, seen, changedRows)
    for _, row in ipairs(edit.changedRows) do
        changedRows[#changedRows + 1] = row
    end
    for _, chunk in ipairs(edit.chunks) do
        local previous = seen[chunk.key]
        if not previous then
            seen[chunk.key] = chunk
            dirty[#dirty + 1] = chunk
        elseif previous.bVisualOnly then
            previous.bVisualOnly = nil
            previous.bWasEdited = chunk.bWasEdited
        end
    end
    if edit.woundChunks then
        for key, chunk in pairs(edit.woundChunks) do
            if seen[key] then
                Runtime.MergeCrackKeys(seen[key], chunk)
            else
                seen[key] = chunk
                dirty[#dirty + 1] = chunk
            end
        end
    end
end

-- 常规同步只带近期连续记录。正式包保留最新序号，超长单条走补齐分页。
function Runtime.BuildSyncTail(records, last, bPending)
    local first, bytes = last + 1, 0
    while first > 1 do
        local record = records[first - 1]
        if not record then break end
        local nextBytes = bytes + #record + (bytes > 0 and 1 or 0)
        if nextBytes > syncBodyLimit then break end
        first, bytes = first - 1, nextBytes
    end
    if bPending and first > last then return nil end
    local body = table.concat(records, ";", first, last)
    if bPending then return tostring(first) .. "|" .. body, first end
    return string.format("D|%d|%d|%s", last, first, body), first
end

-- 补齐响应走指定客户端。超长单条按字节分段，等完整后再按命中顺序应用。
function Runtime.BuildHistoryPage(state, first, offset)
    if not UGCGameSystem.IsServer() then return end
    if not Grid.IsFinite(first) or first < 1 or first % 1 ~= 0 or first > #state.edits then return end
    local records = state.edits
    local record = records[first]
    if not Grid.IsFinite(offset) or offset < 0 or offset % 1 ~= 0 or offset >= #record then return end
    local head = #records
    if offset > 0 or #record > syncBodyLimit then
        local header = string.format("P|%d|%d|%d|%d|", head, first, offset, #record)
        return header .. string.sub(record, offset + 1, offset + syncPacketLimit - #header)
    end
    local last, bytes = first, #record
    while last < head and bytes + 1 + #records[last + 1] <= syncBodyLimit do
        last = last + 1
        bytes = bytes + 1 + #records[last]
    end
    return string.format("D|%d|%d|%s", head, first, table.concat(records, ";", first, last))
end

-- Legacy spheres keep their four-number record. Extra axes describe capsules and boxes.
function Runtime.EncodeEdit(operation)
    local records = {}
    for _, shape in ipairs(operation.shapes) do
        local center = shape.center
        local record = string.format("%.17g,%.17g,%.17g,%.17g", center.X, center.Y, center.Z, shape.radius or 0)
        local axes = shape.boxAxes or {shape.halfAxis}
        for _, axis in ipairs(axes) do
            record = record .. string.format(",%.17g,%.17g,%.17g", axis.X, axis.Y, axis.Z)
        end
        records[#records + 1] = record
    end
    local boxes = {}
    for _, box in pairs(operation.protection or {}) do boxes[#boxes + 1] = table.concat(box, ",") end
    table.sort(boxes)
    local record = table.concat(records, "/")
    if #boxes > 0 then record = record .. "!" .. table.concat(boxes, "/") end
    if operation.vertexDamage then
        record = record .. string.format("~%d,%d", operation.vertexDamage, operation.vertexMaxHealth)
    end
    local contact = operation.hitEffect
    if contact then
        record = record .. string.format("@%.17g,%.17g,%.17g,%.17g,%.17g,%.17g",
            contact.x, contact.y, contact.z, contact.nx, contact.ny, contact.nz)
    end
    return record
end

-- 仅供本模块使用
function Runtime.EnqueueWork(state, operations, worldRadius, snapshotCount, profile)
    local schedule = state.schedule
    schedule.last = schedule.last + 1
    schedule.jobs[schedule.last] = {
        operations=operations, worldRadius=worldRadius, snapshotCount=snapshotCount, profile=profile,
        nextOperation=1, nextTask=1, dirty={}, seen={}, rows={},
        samples=0, triangles=0, frames=0,
    }
end

function Runtime.HasScheduledWork(state)
    return state.schedule ~= nil and state.schedule.first <= state.schedule.last
end

-- 本地实时钟同时给调度预算和诊断使用，双端跨度各自计算。
function Runtime.TimingNow(actor)
    if not timingClockLibrary then
        timingClockLibrary = GameplayStatics or UE.UGameplayStatics or UE.GameplayStatics
        if not timingClockLibrary then
            timingClockLibrary = UGCObjectUtility.GetClassDefaultObject(UGCObjectUtility.FindClass("GameplayStatics"))
        end
    end
    local seconds, fraction = timingClockLibrary.GetAccurateRealTime(actor, 0, 0)
    return seconds + fraction
end

function Runtime.WorkClock(state)
    return Runtime.TimingNow(state.actor)
end

function Runtime.SetTimingEnabled(state, bEnabled)
    if state.bEnableSdfTiming == bEnabled then return end
    if state.bIsServer and state.timingOptions and state.timingOptions.bHit then
        monitoredServerTerrains = monitoredServerTerrains + (bEnabled and 1 or -1)
    end
    state.bEnableSdfTiming = bEnabled
end

function Runtime.HasMonitoredTerrain()
    return monitoredServerTerrains > 0
end

function Runtime.NewTiming(actor, source, options, existing)
    local profile = existing or {source=source, values={}, counts={},
        clock=function() return Runtime.TimingNow(actor) end,
        samples=0, damaged=0, protected=0, chunks=0, triangles=0, work=0, peak=0}
    -- 装备挥击开始时还不知道会命中哪块地形。
    if not options then return profile end
    -- 地形重置会从头编号。绑定时记下代数，跨帧完成的裂纹沿用本次切削的轮次。
    profile.generation = actor.SdfGeneration or 0
    profile.bHit = options.bHit
    profile.bSchedule = options.bSchedule
    profile.bSurface = options.bSurface or options.bZeroFallback or options.bFixed
    profile.bSubmission = options.bSubmission
    profile.bSync = options.bSync
    profile.bOverall = options.bHit or options.bSchedule or options.bSubmission or options.bSync
    profile.bFixedDetail = options.bFixed
    if options.bZeroFallback then profile.zeroMasks = {} end
    if not options.bHit then profile.values.windup = nil end
    -- 不同切削可以同时排队。绑定在本次操作上，避免计时数据跨序号混合。
    local monitor = PerformanceMonitor.New(actor,{
        bEnabled=true,module="SdfCut",target=UGCObjectUtility.GetObjectName(actor),
        metrics={sdf=options.bHit,extract=profile.bSurface,submission=options.bSubmission,
            work_frame=options.bSchedule,total=profile.bOverall}
    })
    if monitor then profile.clock = monitor.clock end
    profile.monitor = monitor
    profile.operations = {
        ApplyGridEdit=PerformanceMonitor.Bind(monitor,"sdf",Runtime.ApplyGridEdit),
        BuildPendingChunk=PerformanceMonitor.Bind(monitor,"extract",Runtime.BuildPendingChunk),
        SubmitPendingChunk=PerformanceMonitor.Bind(monitor,"submission",Runtime.SubmitPendingChunk)
    }
    if options.bCracks then
        -- 地形上报后裂纹仍可能跨帧，最后一个引用释放时才输出独立统计。
        local overlay = PerformanceMonitor.New(actor,{
            bEnabled=true,module="SdfCut",target=UGCObjectUtility.GetObjectName(actor),
            metrics={crack_overlay=true,crack_subdivide=true,crack_group=true,crack_material=true,
                crack_build=true,crack_submit=true,crack_match=options.bCrackDetails}
        })
        if overlay then
            profile.crackOps = {
                monitor=overlay, pending=0,
                SubdivideCrackChunk=PerformanceMonitor.Bind(overlay,"crack_subdivide",Surface.StepCrackSubdivision),
                StepCrackGroups=PerformanceMonitor.Bind(overlay,"crack_group",Surface.StepCrackGroups),
                CreateCrackMaterial=PerformanceMonitor.Bind(overlay,"crack_material",Runtime.CreateCrackMaterial),
                BuildCrackMesh=PerformanceMonitor.Bind(overlay,"crack_build",Runtime.BuildCrackMesh),
                SubmitCrackMesh=PerformanceMonitor.Bind(overlay,"crack_submit",Runtime.SubmitCrackMesh),
                -- Bind 在计时项禁用时会返回原函数，详细统计关闭时必须跳过整个比对。
                CompareCrackBatch=options.bCrackDetails and PerformanceMonitor.Bind(overlay,"crack_match",Runtime.CompareCrackBatch),
            }
        end
    end
    return profile
end

function Runtime.IsSyncTimingEnabled(actor)
    local state = actor.SdfRuntime
    if state then return state.bEnableSdfTiming and state.timingOptions.bSync end
    -- 首份同步可能早于地形初始化。
    return actor.bEnableSdfTiming == true and actor.bMonitorSdfSync ~= false and UGCGameSystem.IsDebug() == true
end

-- 仅供本模块使用。累加当前工作帧耗时并更新最长工作帧。
function Runtime.CountWorkFrame(profile, startedAt)
    profile.lastWorkAt = profile.clock()
    local seconds = profile.lastWorkAt - startedAt
    profile.work = profile.work + seconds
    profile.peak = math.max(profile.peak, seconds)
    if profile.monitor then profile.monitor:Record("work_frame",seconds) end
end

-- 仅供本模块汇总，不把计时数据写入切削同步记录。
function Runtime.ReportTiming(state, profile, frames)
    local finishedAt = profile.lastWorkAt or profile.clock()
    local values,monitor = profile.values,profile.monitor
    local run = (profile.source or "unknown") .. "_g" .. profile.generation
    if monitor then
        monitor.run,monitor.operation = run,profile.lastSeq
        for _,name in ipairs({"sdf","extract","submission"}) do
            local stat = monitor.metrics[name]
            if stat and stat.count>0 then values[name] = stat.total/1000 end
        end
        if profile.bOverall then
            values.total = finishedAt - (profile.hitQueuedAt or profile.receivedAt or profile.queuedAt or finishedAt)
            monitor:Record("total",values.total)
        end
        monitor:Destroy()
        profile.monitor,profile.operations = nil,nil
    end
    local ops = profile.crackOps
    if ops then
        ops.monitor.run, ops.monitor.operation = run, profile.lastSeq
        ops.bClosed, profile.crackOps = true, nil
        if ops.pending == 0 then ops.monitor:Destroy() end
    end
    if profile.bSurface then Runtime.ReportSurfaceTiming(state, profile) end
    if not profile.bOverall then return end
    local firstWorkAt = profile.firstWorkAt or profile.queuedAt
    if profile.bSchedule then
        if profile.queuedAt then values.work_queue_wait = firstWorkAt - profile.queuedAt end
        if profile.receivedAt then values.receive_to_work_queue = profile.queuedAt - profile.receivedAt end
        if profile.hitDequeuedAt then
            values.hit_queue_wait = profile.hitDequeuedAt - (profile.hitWaitStartedAt or profile.hitDequeuedAt)
        end
        values.frame_wait = math.max(0, finishedAt - firstWorkAt - profile.work)
        values.work_total = profile.work
        values.peak_work_frame = profile.peak
    end
    local keys, phases = {}, {}
    for key in pairs(values) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do phases[#phases + 1] = string.format("%s_ms=%.3f", key, values[key] * 1000) end
    local counts = profile.counts
    local terrainName = UGCObjectUtility.GetObjectName(state.actor)
    local side = state.bIsServer and "server" or "client"
    if profile.bSchedule then
        ugcprint(string.format("[SdfSchedule] terrain=%s side=%s source=%s seq=%d frames=%d timer_arms=%d budget_yields=%d over_budget_frames=%d",
            terrainName, side, profile.source, profile.lastSeq or 0, frames,
            counts.timerArms or 0, counts.budgetYields or 0, counts.overBudgetFrames or 0))
    end
    ugcprint(string.format(
        "[SdfTimingDetail] terrain=%s side=%s source=%s swing=%s first_seq=%d seq=%d frames=%d samples=%d damaged_samples=%d protected_writes=%d chunks=%d triangles=%d visited_cells=%d surface_cells=%d rebuilt_triangles=%d %s",
        terrainName, side, profile.source, profile.swing or "-", profile.firstSeq or 0, profile.lastSeq or 0, frames,
        profile.samples, profile.damaged, profile.protected, profile.chunks, profile.triangles,
        profile.visitedCells or 0, profile.surfaceCells or 0, profile.rebuiltTriangles or 0, table.concat(phases, " ")))
end

-- 仅供本模块使用，汇总整次切削的表面计数和掩码分布。
function Runtime.ReportSurfaceTiming(state, profile)
    local terrainName = UGCObjectUtility.GetObjectName(state.actor)
    local side = state.bIsServer and "server" or "client"
    local counts = profile.counts
    local lastSeq = profile.lastSeq or 0
    ugcprint(string.format(
        "[SdfSurfaceTiming] terrain=%s side=%s source=%s seq=%d fixed_cells=%d mixed_cells=%d zero_cells=%d zero_fallback_cells=%d zero_endpoint_vertices=%d zero_thickness_candidates=%d zero_thickness_rejected=%d alternating_cells=%d alternating_faces=%d mask_cache_hits=%d fixed_reused_cells=%d isolated_zero_cells=%d zero_template_cells=%d candidate_cells=%d rebuilt_triangles=%d class_changed_samples=%d flat_plane_cells=%d seeded_top_cells=%d seeded_bottom_cells=%d",
        terrainName, side, profile.source, lastSeq,
        counts.fixedCells or 0, counts.mixedCells or 0, counts.zeroCells or 0, counts.zeroFallbackCells or 0,
        counts.zeroEndpointVertices or 0, counts.zeroThicknessCandidates or 0, counts.zeroThicknessRejected or 0,
        counts.alternatingCells or 0, counts.alternatingFaces or 0, counts.maskCacheHits or 0,
        counts.reusedFixedCells or 0, counts.isolatedZeroCells or 0, counts.zeroTemplateCells or 0,
        profile.visitedCells or 0, profile.rebuiltTriangles or 0, counts.classChangedSamples or 0, counts.flatPlaneCells or 0, counts.seededTopCells or 0, counts.seededBottomCells or 0))
    if profile.zeroMasks then
        ugcprint(string.format("[SdfZeroFallbackTiming] terrain=%s side=%s source=%s first_seq=%d seq=%d edge_hits=%d edge_misses=%d gradient_recomputes=%d",
            terrainName,side,profile.source,profile.firstSeq or 0,lastSeq,
            counts.zeroEdgeHits or 0,counts.zeroEdgeMisses or 0,counts.zeroGradientRecomputes or 0))
        Runtime.ReportZeroMasks(terrainName,side,lastSeq,profile.zeroMasks)
    end
    if profile.bFixedDetail then
        ugcprint(string.format("[SdfFixedTemplateTiming] terrain=%s side=%s source=%s first_seq=%d seq=%d vertex_hits=%d new_vertices=%d triangles=%d",
            terrainName,side,profile.source,profile.firstSeq or 0,lastSeq,
            counts.fixedVertexHits or 0,counts.fixedNewVertices or 0,counts.fixedTriangles or 0))
    end
end

-- 仅供本模块使用。按掩码输出次数。
function Runtime.ReportZeroMasks(terrainName, side, seq, masks)
    local keys = {}
    for key in pairs(masks) do keys[#keys+1] = key end
    table.sort(keys)
    for first=1,#keys,24 do
        local values = {}
        for index=first,math.min(first+23,#keys) do
            local key = keys[index]
            local row = masks[key]
            values[#values+1] = string.format("%04X:%d",key,row)
        end
        ugcprint(string.format("[SdfZeroMaskTiming] terrain=%s side=%s seq=%d masks_key_cells=%s",
            terrainName,side,seq,table.concat(values,",")))
    end
end

-- The log prefix provides the local clock; the synchronized world clock is an estimate across endpoints.
function Runtime.LogSync(actor, event, firstIndex, lastIndex)
    if not Runtime.IsSyncTimingEnabled(actor) then return end
    local gameState = UGCGameSystem.GetGameState()
    local serverWorldMs = UE.IsValid(gameState) and gameState:GetServerWorldTimeSeconds() * 1000 or -1
    ugcprint(string.format("[SdfTiming] terrain=%s event=%s seq=%d first_seq=%d server_world_ms=%.3f",
        UGCObjectUtility.GetObjectName(actor), event, lastIndex, firstIndex, serverWorldMs))
end

-- Sample a representative cut on a disposable grid when initial terrain is ready.
function Runtime.CalibrateFrameSchedule(state)
    local schedule, grid = state.schedule, state.grid
    local radiusCm = defaultBrushRadiusCm * state.brushRadiusMultiplier
    local scratch = Grid.Create(grid.solid[1], grid.solid[2], grid.solid[3], grid.spacing,
        Runtime.GetSurfaceMask(state.actor), grid.bEnableInterpolation)
    local coords, direction = {}, {0, 0, 1}
    for axis = 1, 3 do
        coords[axis] = scratch.solidMin[axis] + math.floor(scratch.solid[axis] / 2)
    end
    for face = 6, 1, -1 do
        if scratch.exposed[face] then
            local axis = math.ceil(face / 2)
            local bPositive = face % 2 == 0
            coords[axis] = bPositive and scratch.solidMax[axis] or scratch.solidMin[axis]
            direction = {0, 0, 0}
            direction[axis] = bPositive and 1 or -1
            break
        end
    end
    local x, y, z = Grid.Position(scratch, coords[1], coords[2], coords[3])
    local sampleShapes
    local brush = Runtime.GetBrush(state)
    if UE.IsValid(brush) then
        if brush.GetBrushShapes and brush.UpdateSdfBrushPose then
            local transform = state.actor:GetTransform()
            local position = KismetMathLibrary.TransformLocation(transform, Vector.New(x, y, z))
            local normal = KismetMathLibrary.TransformDirection(transform, Vector.New(direction[1], direction[2], direction[3]))
            brush:UpdateSdfBrushPose(position, normal)
            local shapes, sampleRadius = Runtime.LocalizeShapes(state, brush:GetBrushShapes(state.brushRadiusMultiplier))
            if shapes then sampleShapes, radiusCm = shapes, sampleRadius end
        end
        if not UGCGameSystem.IsServer() then
            brush:K2_DestroyActor()
            state.brush = nil
        end
    end
    sampleShapes = sampleShapes or {{center={X=x, Y=y, Z=z}, radius=radiusCm / state.scale}}
    local start = Runtime.WorkClock(state)
    local edit = Grid.SubtractBrush(scratch, sampleShapes)
    local fieldSeconds = Runtime.WorkClock(state) - start
    start = Runtime.WorkClock(state)
    local cache = {}
    for _, chunk in ipairs(edit.chunks) do Surface.UpdateChunk(scratch, chunk, edit.changedRows, cache) end
    local chunkCount = math.max(1, #edit.chunks)
    schedule.extractEstimateSeconds = math.max(0.0001, (Runtime.WorkClock(state) - start) / chunkCount)
    schedule.submitEstimateSeconds = math.max(0.0001,
        schedule.initialSubmitSeconds / math.max(1, schedule.initialSubmitCount - 1))
    local totalSeconds = fieldSeconds + chunkCount * (schedule.extractEstimateSeconds + schedule.submitEstimateSeconds)
    local rawSliceMs = totalSeconds * 1000 / schedule.frameCount
    local sliceMs = math.max(frameEstimateStepMs, math.ceil(rawSliceMs / frameEstimateStepMs) * frameEstimateStepMs)
    schedule.frameEstimateSeconds = sliceMs / 1000
    if state.bEnableSdfTiming and state.timingOptions.bSchedule then
        ugcprint(string.format("[SdfTerrain] frame calibration frames=%d radius_cm=%.3f chunks=%d estimated_total_ms=%.3f estimated_frame_ms=%.3f",
            schedule.frameCount, radiusCm, #edit.chunks, totalSeconds * 1000, sliceMs))
    end
end

-- 仅供本模块使用
function Runtime.CompleteWork(state, job)
    local schedule = state.schedule
    if job.snapshotCount then
        local firstIndex = state.applied + 1
        state.applied = job.snapshotCount
        Runtime.LogSync(state.actor, "client_rebuild_complete", firstIndex, job.snapshotCount)
    else
        Runtime.CommitHit(state, job.operations[1])
        if job.profile and job.profile.bSchedule then
            ugcprint(string.format("[SdfTerrain] cut samples=%d chunks=%d triangles=%d radius_cm=%.3f work_frames=%d mode=%d",
                job.samples, #job.dirty, job.triangles, job.worldRadius, job.frames, schedule.mode))
        end
    end
    schedule.jobs[schedule.first] = nil
    schedule.first = schedule.first + 1
    if schedule.first > schedule.last then schedule.first, schedule.last = 1, 0 end
end

function Runtime.AdvanceScheduledWork(state)
    local schedule = state.schedule
    local index = schedule.first
    local job = schedule.jobs[index]
    if not job then return end

    local profile = job.profile
    local startedAt = Runtime.WorkClock(state)
    if profile and profile.bOverall and not profile.firstWorkAt then profile.firstWorkAt = startedAt end
    local deadline = Runtime.ProcessScheduledWork(state, job, profile, startedAt)
    if profile and profile.bSchedule then
        Runtime.CountWorkFrame(profile, startedAt)
        local counts = profile.counts
        if profile.lastWorkAt > deadline then counts.overBudgetFrames = (counts.overBudgetFrames or 0) + 1 end
        if schedule.jobs[index] == job then counts.budgetYields = (counts.budgetYields or 0) + 1 end
    end
    if profile and schedule.jobs[index] ~= job then Runtime.ReportTiming(state, profile, job.frames) end
end

-- 仅供本模块推进游戏线程上的工作，诊断开关不参与预算判定。
function Runtime.ProcessScheduledWork(state, job, profile, startedAt)
    local ops = profile and profile.operations or Runtime
    local schedule = state.schedule
    job.frames = job.frames + 1
    local bFrameMode = schedule.mode == modeFrames
    local budget = bFrameMode and schedule.frameEstimateSeconds or schedule.budgetSeconds
    local deadline = startedAt + (job.rebuildBudget or budget)
    local bWorked = false
    while job.nextOperation <= #job.operations do
        if bWorked and Runtime.WorkClock(state) >= deadline then return deadline end
        local operation = job.operations[job.nextOperation]
        local edit = ops.ApplyGridEdit(state, operation, profile)
        job.samples = job.samples + edit.changedSamples
        if not job.snapshotCount then Runtime.FinalizeHitField(state, operation, edit) end
        Runtime.AppendDirty(edit, job.dirty, job.seen, job.rows)
        job.nextOperation = job.nextOperation + 1
        bWorked = true
    end

    local chunkCount = #job.dirty
    if chunkCount == 0 then
        Runtime.CompleteWork(state, job)
        return deadline
    end
    if bFrameMode and not job.rebuildBudget then
        local estimatedWork = chunkCount * (schedule.extractEstimateSeconds + schedule.submitEstimateSeconds)
        local perFrameMs = math.ceil(estimatedWork * 1000 / schedule.frameCount / frameEstimateStepMs) * frameEstimateStepMs
        job.rebuildBudget = math.max(budget, perFrameMs / 1000)
        deadline = startedAt + job.rebuildBudget
    end

    -- 先提取相邻区块，再提交。目标帧数过去后仍遵守预算，至少允许执行一个不可分步骤。
    local taskCount = 2 * chunkCount
    while job.nextTask <= taskCount do
        local index = job.nextTask
        local bExtracting = index <= chunkCount
        if bWorked then
            local nextCost = not bExtracting and bFrameMode and schedule.submitEstimateSeconds or 0
            if Runtime.WorkClock(state) + nextCost >= deadline then return deadline end
        end
        if bExtracting then
            local triangles = ops.BuildPendingChunk(state, job.dirty[index], job.rows, profile, job)
            if triangles then
                job.triangles = job.triangles + triangles
                job.nextTask = index + 1
            end
        else
            ops.SubmitPendingChunk(state, job.dirty[index - chunkCount], profile)
            job.nextTask = index + 1
        end
        bWorked = true
    end
    Runtime.CompleteWork(state, job)
    return deadline
end

function Runtime.LocalizeAxis(transform, axis, scale)
    if not Grid.IsFiniteVector(axis) then return end
    local value = KismetMathLibrary.InverseTransformDirection(transform, Vector.New(axis.X, axis.Y, axis.Z))
    return {X=value.X / scale, Y=value.Y / scale, Z=value.Z / scale}
end

function Runtime.LocalizeShapes(state, worldShapes)
    if not worldShapes or #worldShapes == 0 then return end
    local shapes, maximumExtent = {}, 0
    local transform = state.actor:GetTransform()
    for _, worldShape in ipairs(worldShapes) do
        if not Grid.IsFiniteVector(worldShape.center) then return end
        local shape = {center=Runtime.ToLocal(state, worldShape.center)}
        if worldShape.boxAxes then
            shape.boxAxes = {}
            for index, axis in ipairs(worldShape.boxAxes) do
                local localAxis = Runtime.LocalizeAxis(transform, axis, state.scale)
                if not localAxis then return end
                shape.boxAxes[index] = localAxis
                maximumExtent = math.max(maximumExtent, math.sqrt(axis.X ^ 2 + axis.Y ^ 2 + axis.Z ^ 2))
            end
            if #shape.boxAxes ~= 3 then return end
        else
            if not Grid.IsFinite(worldShape.radius) or worldShape.radius <= 0 then return end
            shape.radius = worldShape.radius / state.scale
            maximumExtent = math.max(maximumExtent, worldShape.radius)
            if worldShape.halfAxis then
                shape.halfAxis = Runtime.LocalizeAxis(transform, worldShape.halfAxis, state.scale)
                if not shape.halfAxis then return end
            end
        end
        shapes[#shapes + 1] = shape
    end
    return shapes, maximumExtent
end

function Runtime.Subtract(state, worldShapes, hitPoint, hitNormal, swing, vertexDamage, profile)
    if not UGCGameSystem.IsServer() then return false, "server_only" end
    local shapes, worldRadius = Runtime.LocalizeShapes(state, worldShapes)
    if not shapes then return false,"invalid_brush_shapes" end
    profile = state.bEnableSdfTiming and (profile or Runtime.NewTiming(state.actor, "authority", state.timingOptions)) or nil
    if profile then
        profile.swing = swing
        if profile.bOverall then profile.queuedAt = profile.clock() end
    end
    local operation = {shapes=shapes,swing=swing,profile=profile}
    if state.vertexMaxHealth then
        operation.vertexMaxHealth = state.vertexMaxHealth
        operation.vertexDamage = Grid.PositiveInt(vertexDamage) or defaultVertexDamage
    end
    if hitPoint and hitNormal then
        operation.hitEffect = {x=hitPoint.X, y=hitPoint.Y, z=hitPoint.Z, nx=hitNormal.X, ny=hitNormal.Y, nz=hitNormal.Z,
            bInterior=not Runtime.IsOuterSurfaceHit(state, hitPoint, hitNormal)}
    end
    state.acceptedHitCount = (state.acceptedHitCount or #state.edits) + 1
    operation.hitId = state.acceptedHitCount
    state.pendingHits = state.pendingHits or {}
    operation.protection = state.protectedRegions
    if state.actor.bEnableClientPrediction ~= false then
        state.pendingHits[operation.hitId] = Runtime.EncodeEdit(operation)
    end
    return state.actor:QueuePreparedSdfHit(operation, worldRadius)
end

-- 仅供服务端记录本次权威操作，命中序号包含没有变化的结果。
function Runtime.FinalizeHitField(state, operation, edit)
    if not state.bIsServer or not operation.hitId then return end
    local cutSeq = 0
    if edit.changedSamples > 0 or edit.damagedSamples > 0 then
        state.cutCount = (state.cutCount or 0) + 1
        cutSeq = state.cutCount
    end
    operation.confirmedRecord = tostring(cutSeq) .. "|" .. Runtime.EncodeEdit(operation)
    if operation.profile then
        operation.profile.firstSeq, operation.profile.lastSeq = operation.hitId, operation.hitId
    end
    if operation.hitEffect and (edit.changedSamples > 0 or edit.damagedSamples > 0) then
        state.actor:BroadcastSdfDigEffect(operation.hitEffect, edit.changedSamples == 0)
    end
end

-- 仅供服务端按序保留结果，正式快照同时补齐提前批次中缺失的命中。
function Runtime.CommitHit(state, operation)
    if not state.bIsServer or not operation.hitId then return end
    assert(operation.hitId == #state.edits + 1, "SDF hit commit out of order")
    state.edits[operation.hitId] = operation.confirmedRecord
    state.pendingHits[operation.hitId] = nil
end

function Runtime.RunPreparedHit(state, operation, worldRadius)
    if not UGCGameSystem.IsServer() then return end
    local profile = operation.profile
    if profile and profile.bOverall then
        profile.queuedAt = profile.clock()
        if profile.bSchedule and profile.hitQueuedAt then
            profile.hitDequeuedAt = profile.queuedAt
        end
    end
    if state.schedule then
        Runtime.EnqueueWork(state, {operation}, worldRadius, nil, profile)
        return
    end
    if profile then profile.firstWorkAt = profile.queuedAt end
    local samples, chunks, triangles = Runtime.Apply(state, operation)
    Runtime.FlushGeometry(state, profile)
    Runtime.CommitHit(state, operation)
    if profile then
        if profile.bSchedule then
            Runtime.CountWorkFrame(profile, profile.firstWorkAt)
            ugcprint(string.format("[SdfTerrain] cut samples=%d chunks=%d triangles=%d radius_cm=%.3f",
                samples, chunks, triangles, worldRadius))
        end
        Runtime.ReportTiming(state, profile, 1)
    end
    return true
end

-- Shapes in the same record form one cut and share its sequence, even when they overlap.
function Runtime.DecodeEdit(record)
    -- 新记录尾部带权威接触点和法线，已变换的笔刷形状直接用于复算。
    local brush, contact = string.match(record, "^([^@]+)@(.+)$")
    record = brush or record
    local body, health = string.match(record, "^([^~]+)~(.+)$")
    local vertexDamage, vertexMaxHealth
    if health then
        local damage, maxHealth = string.match(health, "^(%d+),(%d+)$")
        vertexDamage = Grid.PositiveInt(tonumber(damage))
        vertexMaxHealth = Grid.PositiveInt(tonumber(maxHealth))
        if not vertexDamage or not vertexMaxHealth then error("invalid SDF terrain vertex health") end
    end
    local geometry, bounds = string.match(body or record, "^([^!]+)!(.+)$")
    local shapes = {}
    for encoded in string.gmatch(geometry or body or record, "[^/]+") do
        local values = {}
        for value in string.gmatch(encoded, "[^,]+") do
            local number = tonumber(value)
            if not Grid.IsFinite(number) then error("invalid SDF terrain edit") end
            values[#values + 1] = number
        end
        local count = #values
        if count ~= 4 and count ~= 7 and count ~= 13 then error("invalid SDF terrain edit") end
        local shape = {center={X=values[1], Y=values[2], Z=values[3]}}
        if count == 13 then
            shape.boxAxes = {
                {X=values[5], Y=values[6], Z=values[7]},
                {X=values[8], Y=values[9], Z=values[10]},
                {X=values[11], Y=values[12], Z=values[13]},
            }
        else
            if values[4] <= 0 then error("invalid SDF terrain brush radius") end
            shape.radius = values[4]
            if count == 7 then shape.halfAxis = {X=values[5], Y=values[6], Z=values[7]} end
        end
        shapes[#shapes + 1] = shape
    end
    if #shapes == 0 then error("invalid SDF terrain edit") end
    local protection = {}
    if bounds then
        for encoded in string.gmatch(bounds, "[^/]+") do
            local box = {}
            for value in string.gmatch(encoded, "[^,]+") do
                local coordinate = tonumber(value)
                if not Grid.IsFinite(coordinate) or coordinate < 0 or coordinate % 1 ~= 0 then
                    error("invalid SDF terrain protection box")
                end
                box[#box + 1] = coordinate
            end
            if #box ~= 6 or box[1] > box[4] or box[2] > box[5] or box[3] > box[6] then
                error("invalid SDF terrain protection box")
            end
            protection[#protection + 1] = box
        end
    end
    return {shapes=shapes, protection=protection, vertexDamage=vertexDamage, vertexMaxHealth=vertexMaxHealth,
        contact=contact}
end

-- 仅供本模块使用，已排队的预测也计入接收序号，避免正式快照重复排队。
function Runtime.GetReceivedEditCount(state)
    return state.schedule and state.schedule.received or state.applied
end

-- 仅供本模块使用。
function Runtime.ReplayEdits(state, edits, total, source, receipt, restoredChunks)
    if #edits == 0 and not restoredChunks then return end
    local first = total - #edits + 1
    for index, operation in ipairs(edits) do operation.hitId = first + index - 1 end
    local schedule = state.schedule
    local profile
    if state.bEnableSdfTiming then
        profile = state.immediateTiming or Runtime.NewTiming(state.actor, source, state.timingOptions)
        if not profile.firstSeq then
            profile.firstSeq = total - #edits + 1
        elseif profile.source ~= source then
            profile.source = "mixed"
        end
        profile.lastSeq = total
        if profile.bOverall then
            local now = profile.clock()
            if not profile.queuedAt then
                profile.queuedAt = now
                profile.receivedAt = receipt and receipt.time or now
            end
        end
    end
    if schedule then
        Runtime.EnqueueWork(state, edits, nil, total, profile)
        if restoredChunks then Runtime.AppendDirty(restoredChunks, schedule.jobs[schedule.last].dirty,
            schedule.jobs[schedule.last].seen, schedule.jobs[schedule.last].rows) end
        schedule.received = total
        return
    end
    if profile then
        if profile.bOverall then profile.firstWorkAt = profile.firstWorkAt or profile.clock() end
        state.immediateTiming = profile
    end

    -- 一批重放只构建受影响区块的最终表面。
    local ops = profile and profile.operations or Runtime
    local dirty, seen, changedRows = {}, {}, {}
    if restoredChunks then Runtime.AppendDirty(restoredChunks, dirty, seen, changedRows) end
    for _, operation in ipairs(edits) do
        local edit = ops.ApplyGridEdit(state, operation, profile)
        Runtime.AppendDirty(edit, dirty, seen, changedRows)
    end
    for _, chunk in ipairs(dirty) do
        ops.BuildPendingChunk(state, chunk, changedRows, profile)
    end
    state.applied = total
end

-- 撤回与权威结果不一致的预测，再重建已经受其影响或尚未提交的区块。
function Runtime.RestorePredictions(state, first)
    local dirty, seen, wounds = {}, {}, {}
    local function remember(chunk)
        if state.cracks then Runtime.InvalidateCracks(state, chunk) end
        local key = chunk.key
        if seen[key] then return end
        -- 只回滚血量时保留已细分的表面，否则区域大面会丢失中间格点上的旧裂纹。
        if chunk.bVisualOnly then
            wounds[key] = {chunk[1],chunk[2],chunk[3],key=key,bVisualOnly=true}
            return
        end
        wounds[key] = nil
        seen[key] = true
        dirty[#dirty + 1] = {chunk[1],chunk[2],chunk[3],key=key,bWasEdited=true}
        state.surfaceCache[key] = nil
        if state.pendingInitialWounds then state.pendingInitialWounds[key] = nil end
    end

    local fieldApplied = state.fieldApplied or state.applied
    for index = fieldApplied, first, -1 do
        local prediction = state.predictions[index]
        local edit = prediction and prediction.edit
        if edit then
            Grid.UndoEdit(state.grid, edit)
            for _, chunk in ipairs(edit.chunks) do remember(chunk) end
            for _, chunk in pairs(edit.woundChunks or {}) do remember(chunk) end
        end
    end
    fieldApplied = math.min(fieldApplied, first - 1)
    state.fieldApplied, state.applied = fieldApplied, math.min(state.applied, fieldApplied)

    local schedule = state.schedule
    if schedule then
        for index = schedule.first, schedule.last do
            for _, chunk in ipairs(schedule.jobs[index].dirty) do remember(chunk) end
        end
        schedule.jobs, schedule.first, schedule.last, schedule.received = {}, 1, 0, fieldApplied
    end
    for _, chunk in pairs(state.pendingChunks) do remember(chunk) end
    state.pendingChunks, state.pendingGeometry, state.immediateTiming = {}, {}, nil
    for index in pairs(state.predictions) do
        if index > fieldApplied then state.predictions[index] = nil end
    end
    state.receivedPendingEdit = nil
    if #dirty > 0 or next(wounds) then
        return {chunks=dirty,changedRows={},woundChunks=wounds}
    end
end

-- 只缓存页内容，地形回放由常规更新处理。
function Runtime.BufferSnapshot(state, packet)
    if type(packet) ~= "string" or #packet > syncPacketLimit then return end
    local head, first, body = string.match(packet, "^D|(%d+)|(%d+)|(.*)$")
    local confirmed = state.confirmedHitCount or 0
    state.authorityInbox = state.authorityInbox or {}
    if head then
        head, first = tonumber(head), tonumber(first)
        state.authorityHead = math.max(state.authorityHead or 0, head)
        for record in string.gmatch(body, "[^;]+") do
            if first > head then break end
            if first > confirmed then state.authorityInbox[first] = record end
            first = first + 1
        end
        return
    end

    local index, offset, size, piece
    head, index, offset, size, piece = string.match(packet, "^P|(%d+)|(%d+)|(%d+)|(%d+)|(.+)$")
    if not head then return end
    head, index, offset, size = tonumber(head), tonumber(index), tonumber(offset), tonumber(size)
    if index ~= confirmed + 1 or index > head or offset + #piece > size then return end
    state.authorityHead = math.max(state.authorityHead or 0, head)
    local fragment = state.historyFragment
    if offset == 0 and (not fragment or fragment.index ~= index or fragment.size ~= size) then
        fragment = {index=index,size=size,offset=0,parts={}}
        state.historyFragment = fragment
    end
    if not fragment or fragment.index ~= index or fragment.size ~= size or fragment.offset ~= offset then return end
    fragment.parts[#fragment.parts + 1] = piece
    fragment.offset = offset + #piece
    if fragment.offset == size then
        state.authorityInbox[index] = table.concat(fragment.parts)
        state.historyFragment = nil
    end
end

-- 仅供体素客户端请求下一个缺失确认。
function Runtime.GetHistoryGap(state)
    local index = (state.confirmedHitCount or 0) + 1
    if index > (state.authorityHead or 0) or state.authorityInbox[index] then return end
    local fragment = state.historyFragment
    return index, fragment and fragment.index == index and fragment.offset or 0
end

function Runtime.ApplySnapshot(state, snapshot)
    local confirmed = state.confirmedHitCount or 0
    local bNewPacket = snapshot and snapshot ~= state.snapshot
    if not bNewPacket and not (state.authorityInbox and state.authorityInbox[confirmed + 1]) then return end
    if bNewPacket then
        Runtime.BufferSnapshot(state, snapshot)
        state.snapshot = snapshot
    end
    local inbox = state.authorityInbox
    if not inbox then return end
    local total = confirmed
    while inbox[total + 1] do total = total + 1 end
    if total == confirmed then return end
    if state.historyFragment and state.historyFragment.index <= total then state.historyFragment = nil end

    local records = state.confirmedRecords or {}
    state.confirmedRecords = records
    for index = confirmed + 1, total do
        local record = inbox[index]
        records[index] = string.match(record, "^%d+|(.+)$") or record
        inbox[index] = nil
    end
    local restoredChunks
    for index = confirmed + 1, total do
        local prediction = state.predictions and state.predictions[index]
        if prediction then
            if prediction.record ~= records[index] then
                restoredChunks = Runtime.RestorePredictions(state, index)
                Runtime.LogSync(state.actor, "client_prediction_corrected", index, total)
                break
            end
            prediction.bConfirmed, prediction.edit = true, nil
            state.predictions[index] = nil
        end
    end
    local received = Runtime.GetReceivedEditCount(state)
    local edits = {}
    for index = received + 1, total do edits[#edits + 1] = Runtime.DecodeEdit(records[index]) end
    for index = confirmed + 1, math.min(total, state.fieldApplied or state.applied) do records[index] = nil end
    state.confirmedHitCount = total
    local receipt = state.snapshotReceipt
    Runtime.ReplayEdits(state, edits, total, "snapshot", receipt and receipt.payload == snapshot and receipt,
        restoredChunks)
    if state.bEnableSdfTiming and state.timingOptions.bSync and receipt and receipt.payload == snapshot and total <= received then
        Runtime.LogSync(state.actor, "client_snapshot_already_queued", receipt.firstSeq, total)
    end
end

function Runtime.ApplyPendingEdit(state, pending)
    if not pending or pending == state.receivedPendingEdit then return end
    local index, records = string.match(pending, "^(%d+)|(.+)$")
    index = tonumber(index)
    if not index then error("invalid pending SDF terrain edit") end

    local received = Runtime.GetReceivedEditCount(state)
    -- 正式快照补齐前序命中后，再处理重复携带的提前操作。
    if index > received + 1 then return end
    local edits = {}
    state.predictions = state.predictions or {}
    for record in string.gmatch(records, "[^;]+") do
        if index > received then
            local operation = Runtime.DecodeEdit(record)
            local prediction = {record=record}
            operation.prediction = prediction
            state.predictions[index] = prediction
            edits[#edits + 1] = operation
        end
        index = index + 1
    end
    local receipt = state.pendingReceipt
    Runtime.ReplayEdits(state, edits, index - 1, "early",
        receipt and receipt.payload == pending and receipt)
    state.receivedPendingEdit = pending
end

-- Reuse the configured gameplay brush class for startup calibration.
function Runtime.GetBrushClass(state)
    local class = state.brushClass or state.actor.BrushClass
    if not UE.IsValid(class) then
        class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(brushPath))
    end
    state.brushClass = class
    return class
end

function Runtime.GetBrush(state)
    if UE.IsValid(state.brush) then return state.brush end
    local actor = state.actor
    local class = Runtime.GetBrushClass(state)
    if not UE.IsValid(class) then return nil end
    state.brush = UGCActorComponentUtility.SpawnActor(actor, class, actor:K2_GetActorLocation(),
        {Roll=0, Pitch=0, Yaw=0}, {X=1, Y=1, Z=1}, actor)
    return state.brush
end

function Runtime.IsValidShovelContact(point, normal)
    return Grid.IsFiniteVector(point) and Grid.IsFiniteVector(normal)
        and (normal.X ~= 0 or normal.Y ~= 0 or normal.Z ~= 0)
end

local function GetTerrainClass()
    if not UE.IsValid(terrainClass) then
        terrainClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(terrainPath))
    end
    return terrainClass
end

function Runtime.GetTerrains()
    if not UGCGameSystem.IsServer() then return end
    local Class = GetTerrainClass()
    if UE.IsValid(Class) then
        return UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), Class)
    end
end

-- 挥击的阻挡对象是地形本身，交给地形核对本次命中的区块组件。
function Runtime.TryShovelDig(attacker, shovel, terrain, hit, swing, shovelLevel, profile)
    if not UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(terrain) then return false,"invalid_hit_actor" end
    -- 普通地面没有蓝图脚本，直接读取其自定义方法会触发 LuaExtend_GetProp。
    local Class = GetTerrainClass()
    if not UE.IsValid(Class) or not UGCObjectUtility.IsA(terrain, Class) then
        return false,"hit_other_actor"
    end
    if profile then profile.bHit = terrain.bEnableSdfTiming == true and terrain.bMonitorSdfHit ~= false end
    return terrain:QueueSdfShovelHit(attacker, shovel, hit.Component, hit.ImpactPoint, hit.ImpactNormal,
        swing, shovelLevel, profile)
end

-- 保留原组件和保护区域，丢弃旧命中、预测和调度队列，只重交已改变的网格与碰撞。
function Runtime.Reset(old)
    Passage.Destroy(old.passage)
    Runtime.CancelCracks(old)
    Runtime.SetTimingEnabled(old, false)
    local state = Runtime.Create(old.actor)
    state.targets, state.collisionComponents = old.targets, old.collisionComponents
    state.protectedRegions, state.brush = old.protectedRegions, old.brush
    state.meshBinding, state.materials = old.meshBinding, old.materials
    if old.bReady then
        state.bReady, state.nextInitial = true, old.nextInitial
        if state.schedule and old.schedule then
            state.schedule.frameEstimateSeconds = old.schedule.frameEstimateSeconds
            state.schedule.extractEstimateSeconds = old.schedule.extractEstimateSeconds
            state.schedule.submitEstimateSeconds = old.schedule.submitEstimateSeconds
        end
    end
    for _, chunk in pairs(old.changedChunks) do
        Runtime.Submit(state, chunk, Surface.BuildChunk(state.grid, chunk))
    end
    return state
end

function Runtime.Destroy(state)
    if not state then return end
    Passage.Destroy(state.passage)
    Runtime.CancelCracks(state)
    Runtime.SetTimingEnabled(state, false)
    for _, target in pairs(state.targets) do
        if target.render and UE.IsValid(target.render.crackComponent) then
            target.render.crackComponent:K2_DestroyComponent(target.render.crackComponent)
            target.render.crackComponent = nil
        end
        if target.render and UE.IsValid(target.render.component) then
            target.render.component:K2_DestroyComponent(target.render.component)
            target.render.component = nil
        end
        if UE.IsValid(target.component) then target.component:K2_DestroyComponent(target.component) end
        target.component = nil
    end
    state.targets, state.collisionComponents = {}, {}
    if UE.IsValid(state.brush) then state.brush:K2_DestroyActor() end
end

return Runtime
