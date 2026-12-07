---@type BP_SdfTerrain_C
--Edit Below--
local BP_SdfTerrain = {}

local Runtime = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainRuntime")
local hitQueueInterval = 0.01
local workFrameInterval = 0.001

function BP_SdfTerrain:ReceiveBeginPlay()
    local parent = BP_SdfTerrain.SuperClass
    if parent and parent.ReceiveBeginPlay then parent.ReceiveBeginPlay(self) end
    for _, axis in ipairs({"X", "Y", "Z"}) do
        for index = 1, 4 do
            local edge = self["Edge" .. axis .. index]
            if edge and UE.IsValid(edge) then
                edge:SetHiddenInGame(true, false)
            end
        end
    end
    self.SdfRuntime = Runtime.Create(self)
    self.SdfTimer, self.SdfTimerDelegate = UGCGameSystem.SetTimer(self, function() self:UpdateSdfTerrain() end, 0.05, true)
end

function BP_SdfTerrain:GetReplicatedProperties()
    return {"SdfEditSnapshot", "Lazy"}, {"SdfPendingEdit", "Lazy"}
end

function BP_SdfTerrain:OnRep_SdfEditSnapshot()
    local snapshot = self.SdfEditSnapshot
    self.PendingSdfSnapshot = snapshot
    if not snapshot or snapshot == "" then return end

    local lastIndex = 0
    for _ in string.gmatch(snapshot, "[^;]+") do lastIndex = lastIndex + 1 end
    local firstIndex = (self.SdfLoggedSnapshotIndex or 0) + 1
    if lastIndex < firstIndex then return end
    self.SdfLoggedSnapshotIndex = lastIndex
    Runtime.LogSync(self, "client_snapshot_receive", firstIndex, lastIndex)
end

function BP_SdfTerrain:OnRep_SdfPendingEdit()
    local pending = self.SdfPendingEdit
    self.PendingSdfEdit = pending
    local index = pending and tonumber(string.match(pending, "^(%d+)|"))
    if index then Runtime.LogSync(self, "client_early_receive", index, index) end
end

function BP_SdfTerrain:PublishSdfChanges(state)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return end
    local bChanged = false
    if self.bEnableClientPrediction ~= false and state.pendingEdit and self.SdfPendingEdit ~= state.pendingEdit then
        self.SdfPendingEdit = state.pendingEdit
        UnrealNetwork.RepLazyProperty(self, "SdfPendingEdit")
        bChanged = true
    end
    local lastIndex = #state.edits
    local firstIndex = (state.published or 0) + 1
    if state.published ~= lastIndex then
        self.SdfEditSnapshot = table.concat(state.edits, ";")
        UnrealNetwork.RepLazyProperty(self, "SdfEditSnapshot")
        state.published = lastIndex
        bChanged = true
    end
    if bChanged then self:ForceNetUpdate() end
    if lastIndex >= firstIndex then Runtime.LogSync(self, "server_snapshot_send", firstIndex, lastIndex) end
end

function BP_SdfTerrain:UpdateSdfTerrain()
    local bIsServer = UGCGameSystem.IsServer()
    local state = self.SdfRuntime
    if not state.bReady then Runtime.BuildInitial(state) end
    -- If a one-shot timer could not be created, keep processing on the terrain update.
    if self.SdfHitQueue and not self.SdfHitTimer then self:ProcessSdfHit(self.SdfHitQueue) end
    local previousApplied = state.applied
    if not bIsServer then
        Runtime.ApplySnapshot(state, self.PendingSdfSnapshot or self.SdfEditSnapshot)
        if self.bEnableClientPrediction ~= false then
            Runtime.ApplyPendingEdit(state, self.PendingSdfEdit or self.SdfPendingEdit)
        end
    end
    if state.schedule then
        self:WakeSdfWork(state)
    else
        Runtime.FlushGeometry(state)
        if not bIsServer and state.applied > previousApplied then
            Runtime.LogSync(self, "client_rebuild_complete", previousApplied + 1, state.applied)
        end
    end
    if bIsServer then self:PublishSdfChanges(state) end
end

function BP_SdfTerrain:WakeSdfWork(state)
    if self.SdfWorkTimer or not state.bReady or not Runtime.HasScheduledWork(state) then return end
    -- Re-arm a positive one-shot after each slice, so the timer manager cannot catch up by running several slices together.
    self.SdfWorkTimer, self.SdfWorkTimerDelegate = UGCGameSystem.SetTimer(self, function()
        if self.SdfRuntime ~= state then return end
        self.SdfWorkTimer, self.SdfWorkTimerDelegate = nil, nil
        Runtime.AdvanceScheduledWork(state)
        self:PublishSdfChanges(state)
        self:WakeSdfWork(state)
    end, workFrameInterval, false)
end

function BP_SdfTerrain:BroadcastSdfDigEffect(effect)
    if not UGCGameSystem.IsServer() then return end
    local gameState = UGCGameSystem.GetGameState()
    local rpc = UE.IsValid(gameState) and gameState.YX_RPCComponent
    if not rpc or not UE.IsValid(rpc) then return end
    rpc:MulticastUnreliable(self, "RPC_PlaySdfDigEffects", effect.x, effect.y, effect.z,
        effect.nx, effect.ny, effect.nz, effect.bInterior)
end

-- S2C: play the particles for one confirmed excavation.
function BP_SdfTerrain:RPC_PlaySdfDigEffects(x, y, z, nx, ny, nz, bInterior)
    if UGCGameSystem.IsServer() then return end
    local effects
    if bInterior then effects = self.InteriorDigEffects else effects = self.SurfaceDigEffects end
    if not effects then return end
    local location = Vector.New(x, y, z)
    local surfaceRotation = UGCMathUtility.MakeRotFromZ(Vector.New(nx, ny, nz))
    local scale = Vector.New(1, 1, 1)
    for index = 1, effects:Num() do
        local particle = effects:Get(index)
        if UE.IsValid(particle) then
            local spin = UGCMathUtility.MakeRotator(0, 0, math.random() * 360)
            local rotation = UGCMathUtility.ComposeRotators(spin, surfaceRotation)
            UGCGameSystem.SpawnEmitterAtLocation(self, particle, location, rotation, scale, true)
        end
    end
end

function BP_SdfTerrain:SubtractSphere(worldPoint, radius, hitPoint, hitNormal)
    return self:SubtractBrush({{center=worldPoint, radius=radius}}, hitPoint, hitNormal)
end

function BP_SdfTerrain:SubtractBrush(shapes, hitPoint, hitNormal)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return false end
    local state = self.SdfRuntime
    if not state then return false end
    local bAccepted = Runtime.Subtract(state, shapes, hitPoint, hitNormal)
    if bAccepted and state.schedule then self:WakeSdfWork(state) end
    return bAccepted
end

function BP_SdfTerrain:ApplySdfTerrainHit(point, normal)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return end
    local state = self.SdfRuntime
    local brush = Runtime.GetBrush(state)
    if UE.IsValid(brush) and brush.ApplyToTerrain then
        brush:ApplyToTerrain(self, point, normal, state.brushRadiusMultiplier)
    elseif not state.bBrushReported then
        print("[SdfTerrain] BP_SdfBrush is missing or not bound to its Lua script")
        state.bBrushReported = true
    end
end

function BP_SdfTerrain:ScheduleSdfHit(queue)
    self.SdfHitTimer, self.SdfHitTimerDelegate = UGCGameSystem.SetTimer(self, function()
        self:ProcessSdfHit(queue)
    end, hitQueueInterval, false)
end

function BP_SdfTerrain:ProcessSdfHit(queue)
    if not self.SdfRuntime or self.SdfHitQueue ~= queue then return end
    self.SdfHitTimer, self.SdfHitTimerDelegate = nil, nil
    local index = queue.first
    local hit = queue[index]
    queue[index] = nil
    if index == queue.last then
        self.SdfHitQueue = nil
    else
        queue.first = index + 1
        self:ScheduleSdfHit(queue)
    end
    self:ApplySdfTerrainHit(Vector.New(hit.X, hit.Y, hit.Z), hit.normal)
end

function BP_SdfTerrain:QueueSdfTerrainBullet(chunkActor, hit)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return false end
    if not self.SdfRuntime or not Runtime.IsChunkActor(self.SdfRuntime, chunkActor) then return false end
    if hit.bIsFirstImpact == false or hit.bOutRange == true then return true end
    local point = hit.ImpactPoint
    if not point then return true end
    local normal = hit.ImpactNormal

    local queue = self.SdfHitQueue
    if self.bDisableHitQueue and not queue then
        self:ApplySdfTerrainHit(point, normal)
        return true
    end
    if not queue then
        queue = {first=1, last=0}
        self.SdfHitQueue = queue
    end
    queue.last = queue.last + 1
    queue[queue.last] = {
        X=point.X, Y=point.Y, Z=point.Z,
        normal=normal and {X=normal.X, Y=normal.Y, Z=normal.Z},
    }
    if not self.SdfHitTimer then self:ScheduleSdfHit(queue) end
    return true
end

function BP_SdfTerrain:ReceiveEndPlay()
    if self.SdfTimer then UGCGameSystem.ClearTimer(self, self.SdfTimer) end
    if self.SdfHitTimer then UGCGameSystem.ClearTimer(self, self.SdfHitTimer) end
    if self.SdfWorkTimer then UGCGameSystem.ClearTimer(self, self.SdfWorkTimer) end
    self.SdfTimer, self.SdfTimerDelegate = nil, nil
    self.SdfHitTimer, self.SdfHitTimerDelegate, self.SdfHitQueue = nil, nil, nil
    self.SdfWorkTimer, self.SdfWorkTimerDelegate = nil, nil
    Runtime.Destroy(self.SdfRuntime)
    self.SdfRuntime = nil
    local parent = BP_SdfTerrain.SuperClass
    if parent and parent.ReceiveEndPlay then parent.ReceiveEndPlay(self) end
end

return BP_SdfTerrain
