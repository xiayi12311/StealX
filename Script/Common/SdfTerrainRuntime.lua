local Grid = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainGrid")
local Surface = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainSurface")
local Mesh = UGCGameSystem.UGCRequire("Script.Common.VoxelMineMesh")
local Runtime = {}

local chunkPath = "Asset/Blueprint/Voxel/BP_VoxelChunk_Mesh.BP_VoxelChunk_Mesh_C"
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

local surfaceFields = {
    "SurfaceMinX", "SurfaceMaxX", "SurfaceMinY", "SurfaceMaxY", "SurfaceBottom", "SurfaceTop",
}

local modeTime, modeFrames = 1, 2
local defaultBrushRadiusCm = 70
local frameEstimateStepMs = 2.5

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
    local grid = Grid.Create(actor.CellsX, actor.CellsY, actor.CellsZ, actor.CellSizeCm, Runtime.GetSurfaceMask(actor))
    local bIsServer = UGCGameSystem.IsServer()
    local bRenderMeshes = not bIsServer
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
    return {actor=actor, grid=grid, chunkClass=chunkClass, componentClass=componentClass,
        targets={}, chunkActors={}, initial=Grid.InitialSurfaceChunks(grid), nextInitial=1,
        bIsServer=bIsServer, ropeProtection={}, collisionDirty={},
        scale=scale.X, edits={}, applied=0, pendingGeometry={}, pendingChunks={}, surfaceCache={},
        materials={}, bRenderMeshes=bRenderMeshes, textureTile=textureTile, schedule=Runtime.CreateSchedule(actor),
        brushRadiusMultiplier=brushRadiusMultiplier}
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
function Runtime.SubmitRenderedSections(state, target, geometry)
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
        local axis = Runtime.ProjectionAxis(geometry, i, face)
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

    local active = target.sections
    for face = 0, 6 do
        local section = sections[face]
        if section then
            Mesh.Submit(target, section, face)
            if not active[face] then
                target.component:SetMaterial(face, Runtime.GetSectionMaterial(state, face))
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
    if state.bRenderMeshes then
        Runtime.SubmitRenderedSections(state, target, geometry)
    else
        Mesh.Submit(target, geometry)
    end
    state.meshBinding = target.meshBinding
end

-- 仅供本模块使用
function Runtime.SubmitPendingChunk(state, chunk)
    local key = chunk.key
    Runtime.Submit(state, chunk, state.pendingGeometry[key])
    state.pendingChunks[key], state.pendingGeometry[key], state.collisionDirty[key] = nil, nil, nil
end

function Runtime.FlushGeometry(state)
    for _, chunk in pairs(state.pendingChunks) do Runtime.SubmitPendingChunk(state, chunk) end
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

-- Capture protection when the authority changes the SDF. Replay uses the captured boxes.
function Runtime.ApplyGridEdit(state, operation)
    local protection = operation.protection
    if state.bIsServer then protection = state.ropeProtection end
    local edit = Grid.SubtractBrush(state.grid, operation.shapes, protection)
    if state.bIsServer then
        operation.protection = {}
        for box in pairs(edit.protected) do
            operation.protection[#operation.protection + 1] = box
        end
        for _, chunk in ipairs(edit.chunks) do state.collisionDirty[chunk.key] = true end
        if operation.swing then
            local result = edit.changedSamples > 0 and "samples_changed"
                or (edit.protectedWrites > 0 and "protected" or "no_sample_change")
            print(string.format("[SdfMelee] swing=%s result=%s samples=%d protected_writes=%d",
                operation.swing,result,edit.changedSamples,edit.protectedWrites))
        end
    end
    return edit
end

function Runtime.Apply(state, operation)
    local edit = Runtime.ApplyGridEdit(state, operation)
    if operation.hitEffect and edit.changedSamples > 0 then state.actor:BroadcastSdfDigEffect(operation.hitEffect) end
    local triangleCount = 0
    for _, chunk in ipairs(edit.chunks) do
        triangleCount = triangleCount + Runtime.BuildPendingChunk(state, chunk, edit.changedRows)
    end
    return edit.changedSamples, #edit.chunks, triangleCount
end

-- 仅供本模块使用
function Runtime.AppendDirty(edit, dirty, seen, changedRows)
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
    for _, box in ipairs(operation.protection or {}) do boxes[#boxes + 1] = table.concat(box, ",") end
    table.sort(boxes)
    local geometry = table.concat(records, "/")
    if #boxes == 0 then return geometry end
    return geometry .. "!" .. table.concat(boxes, "/")
end

-- 仅供本模块使用
function Runtime.EnqueueWork(state, operations, worldRadius, snapshotCount)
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

-- The log prefix provides the local clock; the synchronized world clock is an estimate across endpoints.
function Runtime.LogSync(actor, event, firstIndex, lastIndex)
    local gameState = UGCGameSystem.GetGameState()
    local serverWorldMs = UE.IsValid(gameState) and gameState:GetServerWorldTimeSeconds() * 1000 or -1
    print(string.format("[SdfTiming] terrain=%s event=%s seq=%d first_seq=%d server_world_ms=%.3f",
        UGCObjectUtility.GetObjectName(actor), event, lastIndex, firstIndex, serverWorldMs))
end

-- Sample a representative cut on a disposable grid when initial terrain is ready.
function Runtime.CalibrateFrameSchedule(state)
    local schedule, grid = state.schedule, state.grid
    local radiusCm = defaultBrushRadiusCm * state.brushRadiusMultiplier
    local scratch = Grid.Create(grid.solid[1], grid.solid[2], grid.solid[3], grid.spacing,
        Runtime.GetSurfaceMask(state.actor))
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
    print(string.format("[SdfTerrain] frame calibration frames=%d radius_cm=%.3f chunks=%d estimated_total_ms=%.3f estimated_frame_ms=%.3f",
        schedule.frameCount, radiusCm, #edit.chunks, totalSeconds * 1000, sliceMs))
end

-- 仅供本模块使用
function Runtime.CompleteWork(state, job)
    local schedule = state.schedule
    if job.snapshotCount then
        local firstIndex = state.applied + 1
        state.applied = job.snapshotCount
        Runtime.LogSync(state.actor, "client_rebuild_complete", firstIndex, job.snapshotCount)
    else
        if job.editRecord then
            state.edits[#state.edits + 1] = job.editRecord
            state.pendingEdit = nil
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
    local bWorked = false
    while job.nextOperation <= #job.operations do
        if bWorked and (not deadline or Runtime.WorkClock(state) >= deadline) then return end
        local operation = job.operations[job.nextOperation]
        local edit = Runtime.ApplyGridEdit(state, operation)
        job.samples = job.samples + edit.changedSamples
        if not job.snapshotCount and edit.changedSamples > 0 then
            -- 命中已改变权威 SDF，客户端可以先重建，区块提交完成后再写入正式快照。
            job.editRecord = Runtime.EncodeEdit(operation)
            state.pendingEdit = tostring(#state.edits + 1) .. "|" .. job.editRecord
            if operation.hitEffect then state.actor:BroadcastSdfDigEffect(operation.hitEffect) end
        end
        Runtime.AppendDirty(edit, job.dirty, job.seen, job.rows)
        job.nextOperation = job.nextOperation + 1
        bWorked = true
    end

    local chunkCount = #job.dirty
    if chunkCount == 0 then Runtime.CompleteWork(state, job); return end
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
        if deadline and bWorked and Runtime.WorkClock(state) >= deadline then return end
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
            Runtime.SubmitPendingChunk(state, job.dirty[index - chunkCount])
        end
        job.nextTask = index + 1
        bWorked = true
    end
    if job.nextTask > taskCount then Runtime.CompleteWork(state, job) end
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

function Runtime.Subtract(state, worldShapes, hitPoint, hitNormal, swing)
    if not UGCGameSystem.IsServer() then return false, "server_only" end
    local shapes, worldRadius = Runtime.LocalizeShapes(state, worldShapes)
    if not shapes then return false,"invalid_brush_shapes" end
    local operation = {shapes=shapes,swing=swing}
    if hitPoint and hitNormal then
        operation.hitEffect = {x=hitPoint.X, y=hitPoint.Y, z=hitPoint.Z, nx=hitNormal.X, ny=hitNormal.Y, nz=hitNormal.Z,
            bInterior=not Runtime.IsOuterSurfaceHit(state, hitPoint, hitNormal)}
    end
    if state.schedule then
        Runtime.EnqueueWork(state, {operation}, worldRadius)
        return true
    end
    local samples, chunks, triangles = Runtime.Apply(state, operation)
    Runtime.FlushGeometry(state)
    if samples > 0 then state.edits[#state.edits + 1] = Runtime.EncodeEdit(operation) end
    print(string.format("[SdfTerrain] cut samples=%d chunks=%d triangles=%d radius_cm=%.3f", samples, chunks,
        triangles, worldRadius))
    return true
end

-- Shapes in the same record form one cut and share its sequence, even when they overlap.
function Runtime.DecodeEdit(record)
    local geometry, bounds = string.match(record, "^([^!]+)!(.+)$")
    local shapes = {}
    for encoded in string.gmatch(geometry or record, "[^/]+") do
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
    return {shapes=shapes, protection=protection}
end

-- 仅供本模块使用，已排队的预测也计入接收序号，避免正式快照重复排队。
function Runtime.GetReceivedEditCount(state)
    return state.schedule and state.schedule.received or state.applied
end

-- 仅供本模块使用。
function Runtime.ReplayEdits(state, edits, total)
    if #edits == 0 then return end
    local schedule = state.schedule
    if schedule then
        Runtime.EnqueueWork(state, edits, nil, total)
        schedule.received = total
        return
    end

    -- 一批重放只构建受影响区块的最终表面。
    local dirty, seen, changedRows = {}, {}, {}
    for _, operation in ipairs(edits) do
        local edit = Runtime.ApplyGridEdit(state, operation)
        Runtime.AppendDirty(edit, dirty, seen, changedRows)
    end
    for _, chunk in ipairs(dirty) do
        Runtime.BuildPendingChunk(state, chunk, changedRows)
    end
    state.applied = total
end

function Runtime.ApplySnapshot(state, snapshot)
    if not snapshot or snapshot == state.snapshot then return end

    local received = Runtime.GetReceivedEditCount(state)
    local total, edits = 0, {}
    for record in string.gmatch(snapshot, "[^;]+") do
        total = total + 1
        if total > received then
            edits[#edits + 1] = Runtime.DecodeEdit(record)
        end
    end
    Runtime.ReplayEdits(state, edits, total)
    state.snapshot = snapshot
end

function Runtime.ApplyPendingEdit(state, pending)
    if not pending or pending == state.receivedPendingEdit then return end
    local index, record = string.match(pending, "^(%d+)|(.+)$")
    index = tonumber(index)
    if not index then error("invalid pending SDF terrain edit") end

    local nextIndex = Runtime.GetReceivedEditCount(state) + 1
    -- 正式快照补齐前序切削后，再处理这条提前通知。
    if index > nextIndex then return end
    if index == nextIndex then
        Runtime.ReplayEdits(state, {Runtime.DecodeEdit(record)}, index)
    end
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
function Runtime.TryShovelDig(attacker, shovel, chunkActor, point, normal, swing)
    if not UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(chunkActor) then return false,"invalid_hit_actor" end
    local terrain = UGCActorComponentUtility.GetOwner(chunkActor)
    if not UE.IsValid(terrain) or not terrain.QueueSdfShovelHit then return false,"hit_other_actor" end
    return terrain:QueueSdfShovelHit(attacker, shovel, chunkActor, point, normal, swing)
end

function Runtime.Destroy(state)
    if not state then return end
    for _, target in pairs(state.targets) do
        if UE.IsValid(target.actor) then target.actor:K2_DestroyActor() end
    end
    if UE.IsValid(state.brush) then state.brush:K2_DestroyActor() end
end

return Runtime
