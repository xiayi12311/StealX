local Grid = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainGrid")
local Surface = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainSurface")
local Mesh = UGCGameSystem.UGCRequire("Script.Common.VoxelMineMesh")
local Runtime = {}

local chunkPath = "Asset/Blueprint/Ground/BP_VoxelChunk_Mesh.BP_VoxelChunk_Mesh_C"
local brushPath = "Asset/Blueprint/Voxel/BP_SdfBrush.BP_SdfBrush_C"
local chunksPerTick = 12
local defaultMaterialPath = "/Engine/EngineMaterials/WorldGridMaterial.WorldGridMaterial"
local texturedMaterialPath = "/Engine/EngineMaterials/EmissiveTexturedMaterial.EmissiveTexturedMaterial"
local defaultTextureTileCells = 10
local faceTexture = {
    [0] = "InteriorTexture",
    "SurfaceMinXTexture", "SurfaceMaxXTexture", "SurfaceMinYTexture",
    "SurfaceMaxYTexture", "SurfaceBottomTexture", "SurfaceTopTexture",
}

local modeTime, modeFrames = 1, 2
local defaultBrushRadiusCm = 35
local frameEstimateStepMs = 2.5

local function createSchedule(actor)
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
    return (actor.SurfaceMinX == true and 1 or 0) + (actor.SurfaceMaxX == true and 2 or 0)
        + (actor.SurfaceMinY == true and 4 or 0) + (actor.SurfaceMaxY == true and 8 or 0)
        + (actor.SurfaceBottom == true and 16 or 0) + (actor.SurfaceTop ~= false and 32 or 0)
end

function Runtime.Create(actor)
    local scale = actor:GetActorScale3D()
    assert(scale.X > 0 and math.abs(scale.X - scale.Y) < 1e-4 and math.abs(scale.X - scale.Z) < 1e-4,
        "SDF terrain requires a positive uniform scale")
    local chunkClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(chunkPath))
    local componentClass = UGCObjectUtility.FindClass("ProceduralMeshComponent")
    assert(UE.IsValid(chunkClass) and UE.IsValid(componentClass), "SDF terrain mesh classes unavailable")
    local grid = Grid.Create(actor.CellsX, actor.CellsY, actor.CellsZ, actor.CellSizeCm, Runtime.GetSurfaceMask(actor))
    local renders = not UGCGameSystem.IsServer()
    local brushRadiusOverride = actor.BrushRadiusOverrideCm
    if not Grid.IsFinite(brushRadiusOverride) or brushRadiusOverride <= 0 then brushRadiusOverride = nil end
    local textureTile
    if renders then
        local cells = actor.TextureTileCells
        if not Grid.IsFinite(cells) or cells < 1 then cells = defaultTextureTileCells end
        cells = Grid.Clamp(math.floor(cells), 1, 256)
        local x, y, z = Grid.Position(grid, grid.solidMin[1], grid.solidMin[2], grid.solidMin[3])
        textureTile = {cells=cells, inverseSize=1 / (grid.spacing * cells), x=x, y=y, z=z}
    end
    return {actor=actor, grid=grid, chunkClass=chunkClass, componentClass=componentClass,
        targets={}, chunkActors={}, initial=Grid.InitialSurfaceChunks(grid), nextInitial=1,
        scale=scale.X, edits={}, applied=0, pendingGeometry={}, pendingChunks={}, surfaceCache={},
        materials={}, renders=renders, textureTile=textureTile, schedule=createSchedule(actor),
        brushRadiusOverride=brushRadiusOverride}
end

local function getSectionMaterial(state, section)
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

local function projectionAxis(geometry, triangle, face)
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

local function projectTexture(tile, point, axis)
    local x, y, z = point.X-tile.x, point.Y-tile.y, point.Z-tile.z
    local scale = tile.inverseSize
    if axis == 1 then return {X=y*scale, Y=z*scale} end
    if axis == 2 then return {X=x*scale, Y=z*scale} end
    return {X=x*scale, Y=y*scale}
end

local function submitRenderedSections(state, target, geometry)
    local sections = {}
    local faces = geometry.faces
    for i = 1, #geometry.indices, 3 do
        local face = faces[geometry.indices[i] + 1]
        local section = sections[face]
        if not section then
            section = Mesh.NewGeometry()
            section.vertexMaps = {}
            sections[face] = section
        end
        local axis = projectionAxis(geometry, i, face)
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
                section.uv[index + 1] = projectTexture(state.textureTile, point, axis)
            end
            section.indices[#section.indices + 1] = index
        end
    end

    local active = target.sections
    for face = 0, 6 do
        local section = sections[face]
        if section then
            Mesh.Submit(target, section, face)
            if not active[face] then
                target.component:SetMaterial(face, getSectionMaterial(state, face))
            end
            active[face] = true
        elseif active[face] then
            target.component:ClearMeshSection(face)
            active[face] = nil
        end
    end
end

function Runtime.Submit(state, chunk, geometry)
    local target = state.targets[chunk.key]
    if not target then
        if #geometry.indices == 0 then return end
        local root = state.actor
        local actor = UGCActorComponentUtility.SpawnActor(root, state.chunkClass, root:K2_GetActorLocation(),
            root:K2_GetActorRotation(), root:GetActorScale3D(), root)
        assert(UE.IsValid(actor), "could not spawn SDF terrain chunk")
        local components = UGCActorComponentUtility.GetComponentsByClass(actor, state.componentClass) or {}
        local component = components[1]
        if not UE.IsValid(component) then
            actor:K2_DestroyActor()
            error("SDF terrain chunk needs a ProceduralMeshComponent")
        end
        component:SetReceivesDecals(false)
        target = {actor=actor, component=component, meshBinding=state.meshBinding, sections={}}
        state.targets[chunk.key] = target
        state.chunkActors[UGCObjectUtility.GetObjectName(actor)] = true
    end
    if state.renders then
        submitRenderedSections(state, target, geometry)
    else
        Mesh.Submit(target, geometry)
    end
    state.meshBinding = target.meshBinding
end

local function submitPendingChunk(state, chunk)
    local key = chunk.key
    Runtime.Submit(state, chunk, state.pendingGeometry[key])
    state.pendingChunks[key], state.pendingGeometry[key] = nil, nil
end

function Runtime.FlushGeometry(state)
    for _, chunk in pairs(state.pendingChunks) do submitPendingChunk(state, chunk) end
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

function Runtime.BuildPendingChunk(state, chunk, changedRows)
    local cache = state.surfaceCache
    if not cache then
        cache = {}
        state.surfaceCache = cache
    end
    local geometry = Surface.UpdateChunk(state.grid, chunk, changedRows, cache)
    state.pendingChunks[chunk.key] = chunk
    state.pendingGeometry[chunk.key] = geometry
    return #geometry.indices / 3
end

function Runtime.Apply(state, center, radius)
    local edit = Grid.SubtractSphere(state.grid, center, radius)
    local triangleCount = 0
    for _, chunk in ipairs(edit.chunks) do
        triangleCount = triangleCount + Runtime.BuildPendingChunk(state, chunk, edit.changedRows)
    end
    return edit.changedSamples, #edit.chunks, triangleCount
end

local function appendDirty(edit, dirty, seen, changedRows)
    for _, row in ipairs(edit.changedRows) do
        changedRows[#changedRows + 1] = row
    end
    for _, chunk in ipairs(edit.chunks) do
        if not seen[chunk.key] then
            seen[chunk.key] = true
            dirty[#dirty + 1] = chunk
        end
    end
end

local function recordEdit(state, center, radius)
    state.edits[#state.edits + 1] = string.format("%.17g,%.17g,%.17g,%.17g", center.X, center.Y, center.Z, radius)
end

local function enqueueWork(state, operations, worldRadius, snapshotCount)
    local schedule = state.schedule
    schedule.last = schedule.last + 1
    schedule.jobs[schedule.last] = {
        operations=operations, worldRadius=worldRadius, snapshotCount=snapshotCount,
        nextOperation=1, nextTask=1, dirty={}, seen={}, rows={},
        samples=0, triangles=0, frames=0, slices=0, estimatedTaskSeconds=0,
    }
end

function Runtime.HasScheduledWork(state)
    return state.schedule ~= nil and state.schedule.first <= state.schedule.last
end

-- Wall clock used by the scheduler on both the server and client.
function Runtime.WorkClock(state)
    local schedule = state.schedule
    local clock = schedule.clock
    if not clock then
        clock = GameplayStatics or UE.UGameplayStatics or UE.GameplayStatics
        if not clock then
            clock = UGCObjectUtility.GetClassDefaultObject(UGCObjectUtility.FindClass("GameplayStatics"))
        end
        schedule.clock = clock
    end
    local seconds, fraction = clock.GetAccurateRealTime(state.actor, 0, 0)
    return seconds + fraction
end

-- Sample a representative cut on a disposable grid when initial terrain is ready.
function Runtime.CalibrateFrameSchedule(state)
    local schedule, grid = state.schedule, state.grid
    local radiusCm = state.brushRadiusOverride
    if not radiusCm then
        radiusCm = defaultBrushRadiusCm
        local brushClass = Runtime.GetBrushClass(state)
        if brushClass and UE.IsValid(brushClass) then
            local bFoundRadius, radius = pcall(function()
                local default = UGCObjectUtility.GetClassDefaultObject(brushClass)
                local sphere = default and UE.IsValid(default) and default.BrushSphere
                if sphere and UE.IsValid(sphere) then return sphere:GetUnscaledSphereRadius() end
            end)
            if bFoundRadius and Grid.IsFinite(radius) and radius > 0 then radiusCm = radius end
        end
    end
    local scratch = Grid.Create(grid.solid[1], grid.solid[2], grid.solid[3], grid.spacing,
        Runtime.GetSurfaceMask(state.actor))
    local coords = {}
    for axis = 1, 3 do
        coords[axis] = scratch.solidMin[axis] + math.floor(scratch.solid[axis] / 2)
    end
    for face = 6, 1, -1 do
        if scratch.exposed[face] then
            local axis = math.ceil(face / 2)
            coords[axis] = face % 2 == 0 and scratch.solidMax[axis] or scratch.solidMin[axis]
            break
        end
    end
    local x, y, z = Grid.Position(scratch, coords[1], coords[2], coords[3])
    local start = Runtime.WorkClock(state)
    local edit = Grid.SubtractSphere(scratch, {X=x, Y=y, Z=z}, radiusCm / state.scale)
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
    print(string.format("[SdfTerrain] frame calibration frames=%d radius_cm=%.3f chunks=%d estimated_total_ms=%.3f estimated_frame_ms=%.3f",
        schedule.frameCount, radiusCm, #edit.chunks, totalSeconds * 1000, sliceMs))
end

local function completeWork(state, job)
    local schedule = state.schedule
    if job.snapshotCount then
        state.applied = job.snapshotCount
    else
        if job.samples > 0 then
            local operation = job.operations[1]
            recordEdit(state, operation.center, operation.radius)
        end
        print(string.format("[SdfTerrain] cut samples=%d chunks=%d triangles=%d radius_cm=%.3f work_frames=%d mode=%d",
            job.samples, #job.dirty, job.triangles, job.worldRadius, job.frames, schedule.mode))
    end
    schedule.jobs[schedule.first] = nil
    schedule.first = schedule.first + 1
    if schedule.first > schedule.last then schedule.first, schedule.last = 1, 0 end
end

function Runtime.AdvanceScheduledWork(state)
    local schedule = state.schedule
    local job = schedule.jobs[schedule.first]
    if not job then return end

    job.frames = job.frames + 1
    local deadline
    if schedule.mode == modeTime then deadline = Runtime.WorkClock(state) + schedule.budgetSeconds end
    local worked = false
    while job.nextOperation <= #job.operations do
        if worked and (not deadline or Runtime.WorkClock(state) >= deadline) then return end
        local operation = job.operations[job.nextOperation]
        local edit = Grid.SubtractSphere(state.grid, operation.center, operation.radius)
        job.samples = job.samples + edit.changedSamples
        appendDirty(edit, job.dirty, job.seen, job.rows)
        job.nextOperation = job.nextOperation + 1
        worked = true
    end

    local chunkCount = #job.dirty
    if chunkCount == 0 then completeWork(state, job); return end
    local taskCount = 2 * chunkCount
    local lastTask, estimateLimit = taskCount, math.huge
    if schedule.mode == modeFrames then
        job.slices = job.slices + 1
        if job.slices < schedule.frameCount then
            local jobEstimate = chunkCount * (schedule.extractEstimateSeconds + schedule.submitEstimateSeconds)
            estimateLimit = job.slices * math.max(schedule.frameEstimateSeconds, jobEstimate / schedule.frameCount)
            -- Keep the final collision and mesh submission on the target work frame.
            lastTask = taskCount - 1
        end
    end
    -- Extract all touched chunks before submitting any of them.
    while job.nextTask <= lastTask do
        if deadline and worked and Runtime.WorkClock(state) >= deadline then return end
        local index = job.nextTask
        if schedule.mode == modeFrames then
            local taskSeconds = index <= chunkCount and schedule.extractEstimateSeconds or schedule.submitEstimateSeconds
            local nextEstimate = job.estimatedTaskSeconds + taskSeconds
            if nextEstimate > estimateLimit then return end
            job.estimatedTaskSeconds = nextEstimate
        end
        if index <= chunkCount then
            job.triangles = job.triangles + Runtime.BuildPendingChunk(state, job.dirty[index], job.rows)
        else
            submitPendingChunk(state, job.dirty[index - chunkCount])
        end
        job.nextTask = index + 1
        worked = true
    end
    if job.nextTask > taskCount then completeWork(state, job) end
end

function Runtime.Subtract(state, worldPoint, worldRadius)
    if not worldPoint or not Grid.IsFinite(worldPoint.X) or not Grid.IsFinite(worldPoint.Y)
        or not Grid.IsFinite(worldPoint.Z) or not Grid.IsFinite(worldRadius) or worldRadius <= 0 then return false end
    local center, radius = Runtime.ToLocal(state, worldPoint), worldRadius / state.scale
    if state.schedule then
        enqueueWork(state, {{center=center, radius=radius}}, worldRadius)
        return true
    end
    local samples, chunks, triangles = Runtime.Apply(state, center, radius)
    if samples > 0 then recordEdit(state, center, radius) end
    Runtime.FlushGeometry(state)
    print(string.format("[SdfTerrain] cut samples=%d chunks=%d triangles=%d radius_cm=%.3f", samples, chunks,
        triangles, worldRadius))
    return true
end

function Runtime.ApplySnapshot(state, snapshot)
    if not snapshot or snapshot == state.snapshot then return end

    local schedule = state.schedule
    local received = schedule and schedule.received or state.applied
    local total, edits = 0, {}
    for text in string.gmatch(snapshot, "[^;]+") do
        total = total + 1
        if total > received then
            local x, y, z, radius = string.match(text, "^([^,]+),([^,]+),([^,]+),([^,]+)$")
            local center = {X=tonumber(x), Y=tonumber(y), Z=tonumber(z)}
            local value = tonumber(radius)
            if not Grid.IsFinite(center.X) or not Grid.IsFinite(center.Y) or not Grid.IsFinite(center.Z)
                or not Grid.IsFinite(value) or value <= 0 then error("invalid SDF terrain snapshot") end
            edits[#edits + 1] = {center=center, radius=value}
        end
    end

    if schedule then
        if #edits > 0 then
            enqueueWork(state, edits, nil, total)
            schedule.received = total
        end
        state.snapshot = snapshot
        return
    end

    -- A replay batch only needs each affected chunk's final surface.
    local dirty, seen, changedRows = {}, {}, {}
    for _, operation in ipairs(edits) do
        local edit = Grid.SubtractSphere(state.grid, operation.center, operation.radius)
        appendDirty(edit, dirty, seen, changedRows)
    end
    for _, chunk in ipairs(dirty) do
        Runtime.BuildPendingChunk(state, chunk, changedRows)
    end
    if #edits > 0 then state.applied = total end
    state.snapshot = snapshot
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
    if state.brushRadiusOverride and UE.IsValid(state.brush) then
        local sphere = state.brush.SdfBrushShape or state.brush.BrushSphere
        if sphere and UE.IsValid(sphere) then sphere:SetSphereRadius(state.brushRadiusOverride, false) end
    end
    return state.brush
end

local function resolveHitObject(reference)
    if not reference then return nil end
    local ok, object = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr, reference)
    if ok and object and UE.IsValid(object) then return object end
end

function Runtime.ResolveHitActor(hit)
    if not hit then return nil end
    local actor = resolveHitObject(hit.Actor)
    if actor then return actor end
    local component = resolveHitObject(hit.Component)
    if not component then return nil end
    local owner = UGCObjectUtility.GetObjectOuter(component)
    if owner and UE.IsValid(owner) then return owner end
end

function Runtime.IsChunkActor(state, actor)
    return actor and UE.IsValid(actor) and state.chunkActors[UGCObjectUtility.GetObjectName(actor)] == true
end

function Runtime.TryBullet(hit)
    if not hit or hit.bOutRange == true then return false end
    local actor = Runtime.ResolveHitActor(hit)
    if not actor then return false end
    local terrain = UGCActorComponentUtility.GetOwner(actor)
    if not terrain or not UE.IsValid(terrain) or not terrain.QueueSdfTerrainBullet then return false end
    return terrain:QueueSdfTerrainBullet(actor, hit)
end

function Runtime.Destroy(state)
    if not state then return end
    for _, target in pairs(state.targets) do
        if UE.IsValid(target.actor) then target.actor:K2_DestroyActor() end
    end
    if UE.IsValid(state.brush) then state.brush:K2_DestroyActor() end
end

return Runtime
