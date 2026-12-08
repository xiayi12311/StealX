---@class BP_SdfTerrain_C:AActor
---@field RopeTriggerBox UBoxComponent
---@field LandingSearchBox UBoxComponent
---@field SdfFacePreviewTop UStaticMeshComponent
---@field SdfFacePreviewBottom UStaticMeshComponent
---@field SdfFacePreviewMaxY UStaticMeshComponent
---@field SdfFacePreviewMinY UStaticMeshComponent
---@field SdfFacePreviewMaxX UStaticMeshComponent
---@field SdfFacePreviewMinX UStaticMeshComponent
---@field EdgeZ4 UStaticMeshComponent
---@field EdgeZ3 UStaticMeshComponent
---@field EdgeZ2 UStaticMeshComponent
---@field EdgeZ1 UStaticMeshComponent
---@field EdgeY4 UStaticMeshComponent
---@field EdgeY3 UStaticMeshComponent
---@field EdgeY2 UStaticMeshComponent
---@field EdgeY1 UStaticMeshComponent
---@field EdgeX4 UStaticMeshComponent
---@field EdgeX3 UStaticMeshComponent
---@field EdgeX2 UStaticMeshComponent
---@field EdgeX1 UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field CellSizeCm float
---@field CellsX int32
---@field CellsY int32
---@field CellsZ int32
---@field EdgeColor FLinearColor
---@field TextureTileCells int32
---@field bDisableHitQueue bool
---@field SdfOptimizationMode int32
---@field SdfWorkBudgetMs float
---@field SdfWorkFrameCount int32
---@field bSurfaceMaxX bool
---@field bSurfaceMinX bool
---@field bSurfaceMinY bool
---@field bSurfaceMaxY bool
---@field bSurfaceTop bool
---@field bSurfaceBottom bool
---@field SurfaceMaxXTexture UTexture2D
---@field SurfaceMinXTexture UTexture2D
---@field SurfaceMinYTexture UTexture2D
---@field SurfaceMaxYTexture UTexture2D
---@field SurfaceTopTexture UTexture2D
---@field SurfaceBottomTexture UTexture2D
---@field InteriorTexture UTexture2D
---@field BrushClass UClass
---@field BrushRadiusMultiplier float
---@field SurfaceDigEffects ULuaArrayHelper<UParticleSystem>
---@field InteriorDigEffects ULuaArrayHelper<UParticleSystem>
---@field bEnableClientPrediction bool
---@field AllowedShovelClasses ULuaArrayHelper<UClass>
---@field bEnableReturnRope bool
---@field ProtectionCells int32
---@field InteractionRadiusCm float
---@field InteractionHeightCm float
---@field ReturnRopeClass UClass
--Edit Below--
local BP_SdfTerrain = {}

local Runtime = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainRuntime")
local Rope = UGCGameSystem.UGCRequire("Script.Common.SdfRope")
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
    self:BindSdfRopeTrigger()
    self.SdfTimer, self.SdfTimerDelegate = UGCGameSystem.SetTimer(self, function() self:UpdateSdfTerrain() end, 0.05, true)
end

-- 服务端启用本实例的绳索触发盒。触发范围使用关卡里的组件设置。
function BP_SdfTerrain:BindSdfRopeTrigger()
    if not UGCGameSystem.IsServer() then return end
    local box = self.RopeTriggerBox
    if not self.bEnableReturnRope or not UE.IsValid(box) then return end
    box.OnComponentBeginOverlap:Add(self.OnSdfPawnEntered,self)
    -- ECollisionEnabled::QueryOnly
    box:SetCollisionEnabled(1)
end

-- 处理绳索触发盒内角色的入场事件。
function BP_SdfTerrain:OnSdfPawnEntered(box, pawn, otherComponent, bodyIndex, bFromSweep, hit)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(pawn) or otherComponent ~= pawn.CapsuleComponent then return end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn)
    if not UE.IsValid(controller) then return end
    -- 返程上升期间不再生成新绳，避免覆盖正在使用的绳子。
    if controller.SdfRopeArrival or controller.SdfRopeRise then return end
    local owner = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn))
    if not owner or owner <= 0 then return end

    local velocity, position = pawn:GetVelocity(), pawn:K2_GetActorLocation()
    if velocity.Z >= -1 then return end
    local transform, extent = box:K2_GetComponentToWorld(), box:GetUnscaledBoxExtent()
    local contact = bFromSweep and hit and hit.ImpactPoint
    if not contact or math.abs(contact.Z-position.Z) > otherComponent:GetScaledCapsuleHalfHeight()+5 then
        contact = position
    end
    local _, top = Rope.BoxZRange(transform,extent,contact.X,contact.Y,contact.Z)
    if not top then
        contact = position
        _, top = Rope.BoxZRange(transform,extent,contact.X,contact.Y,contact.Z)
    end
    if not top then return end
    local feet = position.Z-otherComponent:GetScaledCapsuleHalfHeight()
    if feet < top-math.max(10,math.abs(velocity.Z)*0.12) or feet > top+10 then return end
    local ropeContact = Vector.New(contact.X,contact.Y,top)
    -- 触发点落在已有绳的触发盒内就直接复用，绳索保留到区域刷新才销毁。
    if Rope.FindReusable(self,ropeContact,transform,extent) then
        print(string.format("[SdfRopeSpawn] player=%d result=reused",owner))
        return
    end
    local bCreated, reason = Rope.Create(self,pawn,ropeContact,transform,extent)
    print(string.format("[SdfRopeSpawn] player=%d result=%s",owner,bCreated and "created" or (reason or "rejected")))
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

function BP_SdfTerrain:SubtractBrush(shapes, hitPoint, hitNormal, swing)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return false end
    local state = self.SdfRuntime
    if not state then return false end
    local bAccepted, result = Runtime.Subtract(state, shapes, hitPoint, hitNormal, swing)
    if bAccepted and state.schedule then self:WakeSdfWork(state) end
    return bAccepted, result
end

-- 取得笔刷并应用一次已确认的地形命中。
function BP_SdfTerrain:ApplySdfTerrainHit(point, normal, swing)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return false end
    local state = self.SdfRuntime
    local brush = Runtime.GetBrush(state)
    if UE.IsValid(brush) and brush.ApplyToTerrain then
        return brush:ApplyToTerrain(self, point, normal, state.brushRadiusMultiplier, swing)
    end
    if not state.bBrushReported then
        print("[SdfTerrain] BP_SdfBrush is missing or not bound to its Lua script")
        state.bBrushReported = true
    end
    return false,"brush_unavailable"
end

function BP_SdfTerrain:ScheduleSdfHit(queue)
    self.SdfHitTimer, self.SdfHitTimerDelegate = UGCGameSystem.SetTimer(self, function()
        self:ProcessSdfHit(queue)
    end, hitQueueInterval, false)
end

-- 取出队首命中并安排后续命中处理。
function BP_SdfTerrain:ProcessSdfHit(queue)
    if not UGCGameSystem.IsServer() then return end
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
    local bAccepted, result = self:ApplySdfTerrainHit(Vector.New(hit.X, hit.Y, hit.Z), hit.normal, hit.swing)
    if not bAccepted and hit.swing then
        print(string.format("[SdfMelee] swing=%s result=%s",hit.swing,result or "queued_hit_rejected"))
    end
end

function BP_SdfTerrain:QueueSdfShovelHit(attacker, shovel, chunkActor, point, normal, swing)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return false end
    if not self.SdfRuntime or not Runtime.IsChunkActor(self.SdfRuntime, chunkActor) then return false,"hit_other_actor" end
    local shovelClasses = self.AllowedShovelClasses
    if not shovelClasses or not UE.IsValid(attacker) or not UE.IsValid(shovel) then return false end

    if UGCWeaponManagerSystem.GetCurrentWeapon(attacker) ~= shovel then return false end
    local shovelClass = UGCObjectUtility.GetObjectClass(shovel)
    if not UE.IsValid(shovelClass) then return false end

    -- A shovel must match an explicitly listed weapon Blueprint class.
    local bRegistered = false
    for index = 1, shovelClasses:Num() do
        if shovelClasses:Get(index) == shovelClass then
            bRegistered = true
            break
        end
    end
    if not bRegistered then return false,"weapon_unregistered" end
    if not Runtime.IsValidShovelContact(point, normal) then return false,"invalid_contact" end

    local queue = self.SdfHitQueue
    if self.bDisableHitQueue and not queue then
        return self:ApplySdfTerrainHit(point, normal, swing)
    end
    if not queue then
        queue = {first=1, last=0}
        self.SdfHitQueue = queue
    end
    queue.last = queue.last + 1
    queue[queue.last] = {
        X=point.X, Y=point.Y, Z=point.Z,
        normal={X=normal.X, Y=normal.Y, Z=normal.Z}, swing=swing,
    }
    if not self.SdfHitTimer then self:ScheduleSdfHit(queue) end
    return true,"queued"
end

function BP_SdfTerrain:ReceiveEndPlay()
    if self.SdfTimer then UGCGameSystem.ClearTimer(self, self.SdfTimer) end
    if self.SdfHitTimer then UGCGameSystem.ClearTimer(self, self.SdfHitTimer) end
    if self.SdfWorkTimer then UGCGameSystem.ClearTimer(self, self.SdfWorkTimer) end
    self.SdfTimer, self.SdfTimerDelegate = nil, nil
    self.SdfHitTimer, self.SdfHitTimerDelegate, self.SdfHitQueue = nil, nil, nil
    self.SdfWorkTimer, self.SdfWorkTimerDelegate = nil, nil
    local box = self.RopeTriggerBox
    if UGCGameSystem.IsServer() and self.bEnableReturnRope and UE.IsValid(box) then
        box.OnComponentBeginOverlap:Remove(self.OnSdfPawnEntered,self)
    end
    Rope.DestroyAttached(self)
    Runtime.Destroy(self.SdfRuntime)
    self.SdfRuntime = nil
    local parent = BP_SdfTerrain.SuperClass
    if parent and parent.ReceiveEndPlay then parent.ReceiveEndPlay(self) end
end

return BP_SdfTerrain
