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
    return {"SdfEditSnapshot", "Lazy"}
end

function BP_SdfTerrain:OnRep_SdfEditSnapshot()
    self.PendingSdfSnapshot = self.SdfEditSnapshot
end

function BP_SdfTerrain:UpdateSdfTerrain()
    local state = self.SdfRuntime
    if not state.bReady then Runtime.BuildInitial(state) end
    -- If a one-shot timer could not be created, keep processing on the terrain update.
    if self.SdfHitQueue and not self.SdfHitTimer then self:ProcessSdfHit(self.SdfHitQueue) end
    if not self:HasAuthority() then Runtime.ApplySnapshot(state, self.PendingSdfSnapshot or self.SdfEditSnapshot) end
    if state.schedule then self:WakeSdfWork(state) else Runtime.FlushGeometry(state) end
    if self:HasAuthority() and state.published ~= #state.edits then
        self.SdfEditSnapshot = table.concat(state.edits, ";")
        UnrealNetwork.RepLazyProperty(self, "SdfEditSnapshot")
        self:ForceNetUpdate()
        state.published = #state.edits
    end
end

function BP_SdfTerrain:WakeSdfWork(state)
    if self.SdfWorkTimer or not state.bReady or not Runtime.HasScheduledWork(state) then return end
    -- Re-arm a positive one-shot after each slice, so the timer manager cannot catch up by running several slices together.
    self.SdfWorkTimer, self.SdfWorkTimerDelegate = UGCGameSystem.SetTimer(self, function()
        if self.SdfRuntime ~= state then return end
        self.SdfWorkTimer, self.SdfWorkTimerDelegate = nil, nil
        Runtime.AdvanceScheduledWork(state)
        self:WakeSdfWork(state)
    end, workFrameInterval, false)
end

function BP_SdfTerrain:SubtractSphere(worldPoint, radius)
    local state = self.SdfRuntime
    if not self:HasAuthority() or not state then return false end
    local accepted = Runtime.Subtract(state, worldPoint, radius)
    if accepted and state.schedule then self:WakeSdfWork(state) end
    return accepted
end

function BP_SdfTerrain:ApplySdfTerrainHit(point)
    local state = self.SdfRuntime
    local brush = Runtime.GetBrush(state)
    if UE.IsValid(brush) and brush.ApplyToTerrain then
        brush:ApplyToTerrain(self, point)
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
    local point = queue[index]
    queue[index] = nil
    if index == queue.last then
        self.SdfHitQueue = nil
    else
        queue.first = index + 1
        self:ScheduleSdfHit(queue)
    end
    self:ApplySdfTerrainHit(Vector.New(point.X, point.Y, point.Z))
end

function BP_SdfTerrain:QueueSdfTerrainBullet(chunkActor, hit)
    if not self:HasAuthority() or not self.SdfRuntime or not Runtime.IsChunkActor(self.SdfRuntime, chunkActor) then return false end
    if hit.bIsFirstImpact == false or hit.bOutRange == true then return true end
    local point = hit.ImpactPoint
    if not point then return true end

    local queue = self.SdfHitQueue
    if self.bDisableHitQueue and not queue then
        self:ApplySdfTerrainHit(point)
        return true
    end
    if not queue then
        queue = {first=1, last=0}
        self.SdfHitQueue = queue
    end
    queue.last = queue.last + 1
    queue[queue.last] = {X=point.X, Y=point.Y, Z=point.Z}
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
