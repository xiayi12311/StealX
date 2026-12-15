local Grid = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainGrid")
local Surface = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainSurface")
local Mesh = UGCGameSystem.UGCRequire("Script.Common.VoxelMineMesh")
local StrengthValue = UGCGameSystem.UGCRequire("Script.Blueprint.YXBlueprint.RunningMachine.StrengthValue")
local Runtime = {}

local chunkPath = "Asset/Blueprint/Voxel/BP_VoxelChunk_Mesh.BP_VoxelChunk_Mesh_C"
local brushPath = "Asset/Blueprint/Voxel/BP_SdfBrush.BP_SdfBrush_C"
local chunksPerTick = 12
local defaultMaterialPath = "/Engine/EngineMaterials/WorldGridMaterial.WorldGridMaterial"
local texturedMaterialPath = "/Engine/EngineMaterials/EmissiveTexturedMaterial.EmissiveTexturedMaterial"
local defaultTextureTileCells = 10
local woundSection = 7
local timingClockLibrary
local monitoredServerTerrains = 0
local lastConfiguredAbilityLevel = 5
local faceTexture = {
    [woundSection] = "WoundedTexture",
    [0] = "InteriorTexture",
    "SurfaceMinXTexture", "SurfaceMaxXTexture", "SurfaceMinYTexture",
    "SurfaceMaxYTexture", "SurfaceBottomTexture", "SurfaceTopTexture",
}

local surfaceFields = {
    "SurfaceMinX", "SurfaceMaxX", "SurfaceMinY", "SurfaceMaxY", "SurfaceBottom", "SurfaceTop",
}

local modeTime, modeFrames = 1, 2
local defaultBrushRadiusCm = 70
local frameEstimateStepMs = 2.5
local defaultVertexDamage = 1

-- 临时测试档位，按最低力量从高到低排列。
local strengthDigTiers = {
    {minimum = "20", damageMultiplier = 3, brushMultiplier = 1.5},
    {minimum = "10", damageMultiplier = 2, brushMultiplier = 1.25},
    {minimum = "0", damageMultiplier = 1, brushMultiplier = 1},
}
local syncPacketLimit = 800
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

function Runtime.Create(actor)
    local scale = actor:GetActorScale3D()
    assert(scale.X > 0 and math.abs(scale.X - scale.Y) < 1e-4 and math.abs(scale.X - scale.Z) < 1e-4,
        "SDF terrain requires a positive uniform scale")
    local chunkClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(chunkPath))
    local componentClass = UGCObjectUtility.FindClass("ProceduralMeshComponent")
    assert(UE.IsValid(chunkClass) and UE.IsValid(componentClass), "SDF terrain mesh classes unavailable")
    local grid = Grid.Create(actor.CellsX, actor.CellsY, actor.CellsZ, actor.CellSizeCm,
        Runtime.GetSurfaceMask(actor), actor.bEnableSdfInterpolation)
    if actor.bEnableDigRegion == true then
        grid.digRegion = Grid.CreateDigRegion(grid, actor.DigRegionCellsX, actor.DigRegionCellsY, actor.DigRegionCellsZ,
            actor.DigRegionOffsetX, actor.DigRegionOffsetY, actor.DigRegionOffsetZ)
    end
    local bIsServer = UGCGameSystem.IsServer()
    local bRenderMeshes = not bIsServer
    local bVertexHealthEnabled = actor.bEnableVertexHealth == true
    local bDrawWounds = bRenderMeshes and bVertexHealthEnabled and UE.IsValid(actor.WoundedTexture)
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
    local state = {actor=actor, grid=grid, chunkClass=chunkClass, componentClass=componentClass, bEnableSdfTiming=false,
        targets={}, chunkActors={}, initial=Grid.InitialSurfaceChunks(grid), nextInitial=1,
        bIsServer=bIsServer, bUnifiedCollision=actor.bEnableSdfCollisionUnion ~= false,
        ropeProtection={}, collisionDirty={},
        scale=scale.X, edits={}, applied=0, fieldApplied=0, pendingGeometry={}, pendingChunks={}, surfaceCache={},
        pendingHits={}, acceptedHitCount=0, cutCount=0, confirmedHitCount=0, predictions={},
        confirmedRecords={}, authorityInbox={}, authorityHead=0,
        vertexMaxHealth=vertexMaxHealth, bDrawWounds=bDrawWounds, pendingInitialWounds=bDrawWounds and {},
        materials={}, bRenderMeshes=bRenderMeshes, textureTile=textureTile, schedule=Runtime.CreateSchedule(actor),
        brushRadiusMultiplier=brushRadiusMultiplier}
    state.timingOptions = {
        bHit=actor.bMonitorSdfHit ~= false,
        bSchedule=actor.bMonitorSdfSchedule ~= false,
        bSurface=actor.bMonitorSdfSurface ~= false,
        bZeroFallback=actor.bMonitorSdfZeroFallback == true,
        bFixed=actor.bMonitorSdfFixed == true,
        bSubmission=actor.bMonitorSdfSubmission ~= false,
        bSync=actor.bMonitorSdfSync ~= false,
    }
    local options = state.timingOptions
    Runtime.SetTimingEnabled(state, actor.bEnableSdfTiming == true and
        (options.bHit or options.bSchedule or options.bSurface or options.bZeroFallback
        or options.bFixed or options.bSubmission or options.bSync))
    return state
end

-- 仅供本模块使用
function Runtime.GetSectionMaterial(state, section)
    local texture = state.actor[faceTexture[section]]
    if not UE.IsValid(texture) then
        if not UE.IsValid(state.defaultMaterial) then
            state.defaultMaterial = UE.LoadObject(defaultMaterialPath)
        end
        return state.defaultMaterial
    end

    local material = state.materials[section]
    if not UE.IsValid(material) then
        if not UE.IsValid(state.textureMaterial) then
            state.textureMaterial = UE.LoadObject(texturedMaterialPath)
        end
        material = KismetMaterialLibrary.CreateDynamicMaterialInstance(state.actor, state.textureMaterial)
        assert(UE.IsValid(material), "SDF terrain texture material unavailable")
        material:SetTextureParameterValue("Texture", texture)
        state.materials[section] = material
    end
    return material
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

-- 仅供本模块使用
function Runtime.SubmitRenderedSections(state, target, geometry, profile)
    local startedAt = profile and profile.clock()
    local sections = {}
    local faces, indices = geometry.faces, geometry.indices
    local health = state.bDrawWounds and target.bDisableCollision and state.grid.vertexHealth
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
        local section = sections[sectionIndex]
        if not section then
            section = Mesh.NewGeometry()
            section.vertexMaps = {}
            sections[sectionIndex] = section
        end
        local axis = geometry.projectionAxes and geometry.projectionAxes[i] or Runtime.ProjectionAxis(geometry, i, face)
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
                section.vertices[index + 1] = point
                section.normals[index + 1] = geometry.normals[vertex]
                section.uv[index + 1] = Runtime.ProjectTexture(state.textureTile, point, axis)
            end
            section.indices[#section.indices + 1] = index
        end
    end

    if profile then
        local seconds = profile.clock() - startedAt
        profile.values.render_section_prep = (profile.values.render_section_prep or 0) + seconds
        local chunk = profile.currentMeshChunk
        if chunk then chunk.renderPrepare = (chunk.renderPrepare or 0) + seconds end
    end
    local active = target.sections
    for face = 0, woundSection do
        local section = sections[face]
        if section then
            Mesh.Submit(target, section, face, profile)
            if not active[face] then
                target.component:SetMaterial(face, Runtime.GetSectionMaterial(state, face))
            end
            active[face] = true
        elseif active[face] then
            Mesh.ClearSection(target.component, face, not target.bDisableCollision, profile)
            active[face] = nil
        end
    end
end

-- 只细分首次受伤的平面显示网格，碰撞仍用原几何。
function Runtime.SubmitWoundGeometry(state, chunk, render, profile)
    if render.bNeedsGrid then
        local base, last = Grid.ChunkBounds(state.grid, chunk)
        render.geometry = Surface.BuildInitialChunk(state.grid, base, last, true)
        render.bNeedsGrid = false
    end
    Runtime.SubmitRenderedSections(state, render, render.geometry, profile)
end

-- 仅供本模块将完整边界提交成一个碰撞网格，按位置合并材质或法线分开的顶点。
function Runtime.SubmitCollision(target, geometry, profile)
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
    Mesh.Submit(target, collision, nil, profile)
end

function Runtime.Submit(state, chunk, geometry, profile)
    local target = state.targets[chunk.key]
    if not target then
        if #geometry.indices == 0 then return end
        local root = state.actor
        local actor = UGCActorComponentUtility.SpawnActor(root, state.chunkClass, root:K2_GetActorLocation(),
            root:K2_GetActorRotation(), root:GetActorScale3D(), root)
        assert(UE.IsValid(actor), "could not spawn SDF terrain chunk")
        local component = actor.ChunkMesh
        local renderComponent = state.bRenderMeshes and (state.bUnifiedCollision or state.bDrawWounds) and actor.WoundRenderMesh
        if not UE.IsValid(component) then
            local components = UGCActorComponentUtility.GetComponentsByClass(actor, state.componentClass) or {}
            for _, candidate in ipairs(components) do
                if UGCObjectUtility.GetObjectName(candidate) == "ChunkMesh" then
                    component = candidate
                    break
                end
            end
        end
        if not UE.IsValid(component) then
            actor:K2_DestroyActor()
            error("SDF terrain chunk needs a ProceduralMeshComponent")
        end
        component:SetReceivesDecals(false)
        target = {actor=actor, component=component, meshBinding=state.meshBinding, sections={}}
        if renderComponent and UE.IsValid(renderComponent) then
            renderComponent:SetCollisionEnabled(0)
            renderComponent:SetReceivesDecals(false)
            component:SetVisibility(false, false, false)
            target.render = {component=renderComponent, meshBinding=state.meshBinding, sections={}, bDisableCollision=true}
        end
        state.targets[chunk.key] = target
        state.chunkActors[UGCObjectUtility.GetObjectName(actor)] = true
    end
    if target.render then
        if state.bUnifiedCollision then
            Runtime.SubmitCollision(target, geometry, profile)
        else
            Mesh.Submit(target, geometry, nil, profile)
        end
        if state.bDrawWounds then
            target.render.geometry = geometry
            target.render.bNeedsGrid = not state.grid.edited[chunk.key]
        end
        if state.pendingInitialWounds and state.pendingInitialWounds[chunk.key] then
            Runtime.SubmitWoundGeometry(state, chunk, target.render, profile)
        else
            Runtime.SubmitRenderedSections(state, target.render, geometry, profile)
        end
    elseif state.bRenderMeshes then
        Runtime.SubmitRenderedSections(state, target, geometry, profile)
    elseif state.bUnifiedCollision then
        Runtime.SubmitCollision(target, geometry, profile)
    else
        Mesh.Submit(target, geometry, nil, profile)
    end
    if state.pendingInitialWounds then state.pendingInitialWounds[chunk.key] = nil end
    state.meshBinding = target.meshBinding
end

-- 仅供本模块使用
function Runtime.SubmitPendingChunk(state, chunk, profile)
    profile = profile and profile.bSubmission and profile
    local startedAt = profile and profile.clock()
    local key = chunk.key
    if profile then profile.currentMeshChunk = {key=key, sections={}} end
    if chunk.bVisualOnly then
        local target = state.targets[key]
        local render = target and target.render
        if render then Runtime.SubmitWoundGeometry(state, chunk, render, profile) end
    else
        Runtime.Submit(state, chunk, state.pendingGeometry[key], profile)
    end
    state.pendingChunks[key], state.pendingGeometry[key], state.collisionDirty[key] = nil, nil, nil
    if profile then
        local detail, elapsed = profile.currentMeshChunk, profile.clock() - startedAt
        profile.currentMeshChunk = nil
        detail.total = elapsed
        profile.meshChunks[#profile.meshChunks + 1] = detail
        profile.values.submission = (profile.values.submission or 0) + elapsed
        profile.chunks = profile.chunks + 1
    end
end

function Runtime.FlushGeometry(state, profile)
    local immediate = state.immediateTiming
    profile = profile or immediate
    for _, chunk in pairs(state.pendingChunks) do Runtime.SubmitPendingChunk(state, chunk, profile) end
    if immediate then
        if immediate.bSchedule then Runtime.CountWorkFrame(immediate, immediate.firstWorkAt) end
        Runtime.ReportTiming(state, immediate, 1)
        state.immediateTiming = nil
    end
end

function Runtime.BuildInitial(state)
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

-- 仅供本模块使用。构建待提交的区块几何或残血表面。
function Runtime.BuildPendingChunk(state, chunk, changedRows, profile, job)
    profile = profile and profile.bSurface and profile
    if chunk.bVisualOnly then
        if not state.pendingChunks[chunk.key] then
            if state.targets[chunk.key] then
                state.pendingChunks[chunk.key] = chunk
            elseif state.pendingInitialWounds then
                state.pendingInitialWounds[chunk.key] = true
            end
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

function Runtime.ResolveWeaponAbilityLevel(weapon, maxAbilityLevel)
    local abilityLevel = Grid.PositiveInt(weapon.SdfDigAbilityLevel) or 1
    local maxLevel = Grid.PositiveInt(maxAbilityLevel)
    return maxLevel and math.min(abilityLevel, maxLevel) or abilityLevel
end

-- 仅供本模块读取配置行，缺档时沿用最近的较低有效等级。
function Runtime.ReadAbilityLevelValue(dataTable, rowName, abilityLevel, validate)
    if not UE.IsValid(dataTable) then return end
    local row = UGCGameSystem.GetDataTableDataByRowName(dataTable, rowName)
    if not row then return end
    for level = abilityLevel, 1, -1 do
        local value = validate(row["Lv" .. level])
        if value then return value end
    end
end

-- 仅供本模块校验表中的额外笔刷放大倍率。
function Runtime.ValidBrushMultiplier(value)
    if Grid.IsFinite(value) and value >= 1 then return value end
end

function Runtime.ResolveWeaponDigSettings(weapon, abilityLevel)
    if not UGCGameSystem.IsServer() then return end
    abilityLevel = math.min(Grid.PositiveInt(abilityLevel) or 1, lastConfiguredAbilityLevel)
    local rowName = weapon.SdfDigConfigRow
    local damage, multiplier
    if type(rowName) == "string" and rowName ~= "" then
        damage = Runtime.ReadAbilityLevelValue(weapon.SdfVoxelDamageTable, rowName, abilityLevel, Grid.PositiveInt)
        multiplier = Runtime.ReadAbilityLevelValue(weapon.SdfBrushMultiplierTable, rowName, abilityLevel, Runtime.ValidBrushMultiplier)
    end

    return {vertexDamage=damage or defaultVertexDamage, brushMultiplier=multiplier or 1}
end

function Runtime.ResolveStrengthDigSettings(attacker)
    if not UGCGameSystem.IsServer() then return end

    local playerState = UGCGameSystem.GetPlayerStateByPlayerPawn(attacker)
    if UE.IsValid(playerState) and playerState.bStrengthLoaded then
        for _, settings in ipairs(strengthDigTiers) do
            if StrengthValue.IsAtLeast(playerState.PlayerStrength, settings.minimum) then return settings end
        end
    end
    return strengthDigTiers[#strengthDigTiers]
end

-- 记录权威端本次使用的保护范围，供客户端按相同条件回放。
function Runtime.ApplyGridEdit(state, operation, profile)
    local protection = operation.protection
    if state.bIsServer then protection = state.ropeProtection end
    local startedAt = profile and profile.bHit and profile.clock()
    local prediction = operation.prediction
    local edit = Grid.SubtractBrush(state.grid, operation.shapes, protection,
        operation.vertexDamage, operation.vertexMaxHealth, state.bDrawWounds, prediction and not prediction.bConfirmed,
        profile and profile.bSurface)
    if prediction and not prediction.bConfirmed then prediction.edit = edit end
    if not state.bIsServer and operation.hitId then
        state.fieldApplied = operation.hitId
        if state.confirmedRecords then state.confirmedRecords[operation.hitId] = nil end
    end
    if startedAt then
        profile.values.sdf = (profile.values.sdf or 0) + profile.clock() - startedAt
        profile.samples = profile.samples + edit.changedSamples
        profile.damaged = profile.damaged + edit.damagedSamples
        profile.protected = profile.protected + edit.protectedWrites
    end
    if profile and profile.bSurface then
        local counts = profile.counts
        counts.classChangedSamples = (counts.classChangedSamples or 0) + edit.classChangedSamples
    end
    if state.bIsServer then
        -- 导出实际执行这一刻的保护范围，供客户端比较预测与权威操作。
        operation.protection = protection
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
    local edit = Runtime.ApplyGridEdit(state, operation, profile)
    Runtime.FinalizeHitField(state, operation, edit)
    local triangleCount = 0
    for _, chunk in ipairs(edit.chunks) do
        triangleCount = triangleCount + Runtime.BuildPendingChunk(state, chunk, edit.changedRows, profile)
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
            if not seen[key] then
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
    if state.bIsServer and state.timingOptions.bHit then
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
    profile.bHit = options.bHit
    profile.bSchedule = options.bSchedule
    profile.bSurface = options.bSurface or options.bZeroFallback or options.bFixed
    profile.bSubmission = options.bSubmission
    profile.bSync = options.bSync
    profile.bOverall = options.bHit or options.bSchedule or options.bSubmission or options.bSync
    if options.bFixed then profile.fixedSamples = {} end
    if options.bZeroFallback then profile.zeroSamples = {total={}, edges={}, remainder={}, masks={}} end
    if options.bSubmission then profile.meshChunks = {} end
    if not options.bHit then profile.values.windup, profile.values.sweep = nil, nil end
    return profile
end

function Runtime.IsSyncTimingEnabled(actor)
    return actor.bEnableSdfTiming == true and actor.bMonitorSdfSync ~= false
end

-- 仅供本模块使用。累加当前工作帧耗时并更新最长工作帧。
function Runtime.CountWorkFrame(profile, startedAt)
    profile.lastWorkAt = profile.clock()
    local seconds = profile.lastWorkAt - startedAt
    profile.work = profile.work + seconds
    profile.peak = math.max(profile.peak, seconds)
end

-- 仅供本模块汇总当前切削的抽样耗时。
function Runtime.FormatSurfaceCellTiming(name, samples)
    local count = #samples
    if count == 0 then return name .. "_samples=0" end
    local total = 0
    for _, seconds in ipairs(samples) do total = total + seconds end
    table.sort(samples)
    local p95 = samples[math.ceil(count * 0.95)]
    return string.format("%s_samples=%d %s_mean_us=%.3f %s_p95_us=%.3f",
        name, count, name, total * 1000000 / count, name, p95 * 1000000)
end

-- 仅供本模块输出网格段耗时。创建记录依次包含段、用途、操作、原生耗时、参数准备耗时、三角数和顶点数。
function Runtime.ReportMeshSections(terrainName, side, profile)
    for _, chunk in ipairs(profile.meshChunks) do
        local sections = {}
        for _, section in ipairs(chunk.sections) do
            local kind = section.bCollision and "collision" or "visual"
            if section.clear then
                sections[#sections + 1] = string.format("%d/%s/clear/%.3f", section.index, kind, section.clear * 1000)
            else
                sections[#sections + 1] = string.format("%d/%s/create/%.3f/%.3f/%d/%d", section.index, kind,
                    section.create * 1000, section.prepare * 1000, section.triangles, section.vertices)
            end
        end
        ugcprint(string.format("[SdfMeshSections] terrain=%s side=%s seq=%d chunk=%d total_ms=%.3f render_prepare_ms=%.3f sections=%s",
            terrainName, side, profile.lastSeq or 0, chunk.key, chunk.total * 1000,
            (chunk.renderPrepare or 0) * 1000, table.concat(sections, ",")))
    end
end

-- 仅供本模块汇总，不把计时数据写入切削同步记录。
function Runtime.ReportTiming(state, profile, frames)
    if profile.bSurface then Runtime.ReportSurfaceTiming(state, profile) end
    if profile.bSubmission then Runtime.ReportMeshSections(UGCObjectUtility.GetObjectName(state.actor),
        state.bIsServer and "server" or "client", profile) end
    if not profile.bOverall then return end
    local finishedAt = profile.lastWorkAt or profile.clock()
    local values = profile.values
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
    if profile.bSurface then
        values.extract = (values.extract_cache_prep or 0) + (values.extract_cells or 0) + (values.extract_assembly or 0)
    end
    values.total = finishedAt - (profile.hitQueuedAt or profile.receivedAt or profile.queuedAt or finishedAt)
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

-- 仅供本模块使用，汇总整次切削的表面计数和单格抽样。
function Runtime.ReportSurfaceTiming(state, profile)
    local terrainName = UGCObjectUtility.GetObjectName(state.actor)
    local side = state.bIsServer and "server" or "client"
    local counts, phases = profile.counts, profile.values
    local lastSeq = profile.lastSeq or 0
    ugcprint(string.format(
        "[SdfSurfaceTiming] terrain=%s side=%s source=%s seq=%d fixed_cells=%d mixed_cells=%d zero_cells=%d zero_fallback_cells=%d zero_endpoint_vertices=%d zero_thickness_candidates=%d zero_thickness_rejected=%d alternating_cells=%d alternating_faces=%d mask_cache_hits=%d fixed_reused_cells=%d isolated_zero_cells=%d zero_template_cells=%d candidate_cells=%d rebuilt_triangles=%d class_changed_samples=%d flat_plane_cells=%d seeded_top_cells=%d seeded_bottom_cells=%d extract_cache_prep_ms=%.3f extract_cells_ms=%.3f extract_assembly_ms=%.3f",
        terrainName, side, profile.source, lastSeq,
        counts.fixedCells or 0, counts.mixedCells or 0, counts.zeroCells or 0, counts.zeroFallbackCells or 0,
        counts.zeroEndpointVertices or 0, counts.zeroThicknessCandidates or 0, counts.zeroThicknessRejected or 0,
        counts.alternatingCells or 0, counts.alternatingFaces or 0, counts.maskCacheHits or 0,
        counts.reusedFixedCells or 0, counts.isolatedZeroCells or 0, counts.zeroTemplateCells or 0,
        profile.visitedCells or 0, profile.rebuiltTriangles or 0, counts.classChangedSamples or 0, counts.flatPlaneCells or 0, counts.seededTopCells or 0, counts.seededBottomCells or 0,
        (phases.extract_cache_prep or 0) * 1000, (phases.extract_cells or 0) * 1000, (phases.extract_assembly or 0) * 1000))
    local zero = profile.zeroSamples
    if zero then
        ugcprint(string.format("[SdfZeroFallbackTiming] terrain=%s side=%s source=%s first_seq=%d seq=%d edge_hits=%d edge_misses=%d gradient_recomputes=%d %s %s %s",
            terrainName, side, profile.source, profile.firstSeq or 0, lastSeq,
            counts.zeroEdgeHits or 0, counts.zeroEdgeMisses or 0, counts.zeroGradientRecomputes or 0,
            Runtime.FormatSurfaceCellTiming("zero_fallback", zero.total),
            Runtime.FormatSurfaceCellTiming("edge_and_gradient", zero.edges),
            Runtime.FormatSurfaceCellTiming("checks_and_triangles", zero.remainder)))
        Runtime.ReportZeroMasks(terrainName,side,lastSeq,zero.masks)
    end
    if profile.fixedSamples then
        ugcprint(string.format("[SdfFixedTemplateTiming] terrain=%s side=%s source=%s first_seq=%d seq=%d vertex_hits=%d new_vertices=%d triangles=%d %s",
            terrainName, side, profile.source, profile.firstSeq or 0, lastSeq,
            counts.fixedVertexHits or 0, counts.fixedNewVertices or 0, counts.fixedTriangles or 0,
            Runtime.FormatSurfaceCellTiming("fixed", profile.fixedSamples)))
    end
end

-- 仅供本模块使用，按掩码输出次数和累计抽样耗时。
function Runtime.ReportZeroMasks(terrainName, side, seq, masks)
    local keys = {}
    for key in pairs(masks) do keys[#keys+1] = key end
    table.sort(keys)
    for first=1,#keys,24 do
        local values = {}
        for index=first,math.min(first+23,#keys) do
            local key = keys[index]
            local row = masks[key]
            values[#values+1] = string.format("%04X:%d:%d:%.3f",key,row.cells,row.samples,row.seconds*1000)
        end
        ugcprint(string.format("[SdfZeroMaskTiming] terrain=%s side=%s seq=%d masks_key_cells_samples_ms=%s",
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
    local schedule = state.schedule
    job.frames = job.frames + 1
    local bFrameMode = schedule.mode == modeFrames
    local budget = bFrameMode and schedule.frameEstimateSeconds or schedule.budgetSeconds
    local deadline = startedAt + (job.rebuildBudget or budget)
    local bWorked = false
    while job.nextOperation <= #job.operations do
        if bWorked and Runtime.WorkClock(state) >= deadline then return deadline end
        local operation = job.operations[job.nextOperation]
        local edit = Runtime.ApplyGridEdit(state, operation, profile)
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
            local triangles = Runtime.BuildPendingChunk(state, job.dirty[index], job.rows, profile, job)
            if triangles then
                job.triangles = job.triangles + triangles
                job.nextTask = index + 1
            end
        else
            Runtime.SubmitPendingChunk(state, job.dirty[index - chunkCount], profile)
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
    if profile and profile.bHit then
        profile.values.brush_prep = profile.queuedAt - (profile.hitQueuedAt or profile.queuedAt)
    end
    state.acceptedHitCount = (state.acceptedHitCount or #state.edits) + 1
    operation.hitId = state.acceptedHitCount
    state.pendingHits = state.pendingHits or {}
    operation.protection = state.ropeProtection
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
function Runtime.ReplayEdits(state, edits, total, source, receipt, decodeStartedAt, restoredChunks)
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
                profile.receivedAt = receipt and receipt.time or decodeStartedAt or now
            end
            if decodeStartedAt then profile.values.decode = (profile.values.decode or 0) + now - decodeStartedAt end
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
    local dirty, seen, changedRows = {}, {}, {}
    if restoredChunks then Runtime.AppendDirty(restoredChunks, dirty, seen, changedRows) end
    for _, operation in ipairs(edits) do
        local edit = Runtime.ApplyGridEdit(state, operation, profile)
        Runtime.AppendDirty(edit, dirty, seen, changedRows)
    end
    for _, chunk in ipairs(dirty) do
        Runtime.BuildPendingChunk(state, chunk, changedRows, profile)
    end
    state.applied = total
end

-- 撤回与权威结果不一致的预测，再重建已经受其影响或尚未提交的区块。
function Runtime.RestorePredictions(state, first)
    local dirty, seen = {}, {}
    local function remember(chunk)
        local key = chunk.key
        if seen[key] then return end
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
    if #dirty > 0 then return {chunks=dirty,changedRows={}} end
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
    local startedAt = state.bEnableSdfTiming and state.timingOptions.bSync and Runtime.TimingNow(state.actor)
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
        startedAt, restoredChunks)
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
    local startedAt = state.bEnableSdfTiming and state.timingOptions.bSync and Runtime.TimingNow(state.actor)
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
        receipt and receipt.payload == pending and receipt, startedAt)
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

function Runtime.IsChunkActor(state, actor)
    return actor and UE.IsValid(actor) and state.chunkActors[UGCObjectUtility.GetObjectName(actor)] == true
end

function Runtime.IsValidShovelContact(point, normal)
    return Grid.IsFiniteVector(point) and Grid.IsFiniteVector(normal)
        and (normal.X ~= 0 or normal.Y ~= 0 or normal.Z ~= 0)
end

-- Called by a shovel skill after its server-side sweep reports a blocking hit.
function Runtime.TryShovelDig(attacker, shovel, chunkActor, point, normal, swing, digSettings, profile)
    if not UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(chunkActor) then return false,"invalid_hit_actor" end
    local terrain = UGCActorComponentUtility.GetOwner(chunkActor)
    if not UE.IsValid(terrain) or not terrain.QueueSdfShovelHit then return false,"hit_other_actor" end
    if profile then profile.bHit = terrain.bEnableSdfTiming == true and terrain.bMonitorSdfHit ~= false end
    return terrain:QueueSdfShovelHit(attacker, shovel, chunkActor, point, normal, swing, digSettings, profile)
end

function Runtime.Destroy(state)
    if not state then return end
    Runtime.SetTimingEnabled(state, false)
    for _, target in pairs(state.targets) do
        if UE.IsValid(target.actor) then target.actor:K2_DestroyActor() end
    end
    if UE.IsValid(state.brush) then state.brush:K2_DestroyActor() end
end

return Runtime
