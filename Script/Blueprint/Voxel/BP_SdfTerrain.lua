---@class BP_SdfTerrain_C:AActor
---@field SdfTiledPreview UProceduralMeshComponent
---@field DigEdgeZ4 UStaticMeshComponent
---@field DigEdgeZ3 UStaticMeshComponent
---@field DigEdgeZ2 UStaticMeshComponent
---@field DigEdgeZ1 UStaticMeshComponent
---@field DigEdgeY4 UStaticMeshComponent
---@field DigEdgeY3 UStaticMeshComponent
---@field DigEdgeY2 UStaticMeshComponent
---@field DigEdgeY1 UStaticMeshComponent
---@field DigEdgeX4 UStaticMeshComponent
---@field DigEdgeX3 UStaticMeshComponent
---@field DigEdgeX2 UStaticMeshComponent
---@field DigEdgeX1 UStaticMeshComponent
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
---@field SurfaceMaxXTexture UTexture2D
---@field SurfaceMinXTexture UTexture2D
---@field SurfaceMinYTexture UTexture2D
---@field SurfaceMaxYTexture UTexture2D
---@field SurfaceTopTexture UTexture2D
---@field SurfaceBottomTexture UTexture2D
---@field InteriorTexture UTexture2D
---@field SurfaceMinXMaterial UMaterialInterface
---@field SurfaceMaxXMaterial UMaterialInterface
---@field SurfaceMinYMaterial UMaterialInterface
---@field SurfaceMaxYMaterial UMaterialInterface
---@field SurfaceBottomMaterial UMaterialInterface
---@field SurfaceTopMaterial UMaterialInterface
---@field InteriorMaterial UMaterialInterface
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
---@field bEnableVertexHealth bool
---@field VertexMaxHealth int32
---@field WoundedTexture UTexture2D
---@field bEnableSdfTiming bool
---@field bEnableSdfInterpolation bool
---@field bEnableSdfCollisionUnion bool
---@field bMonitorSdfHit bool
---@field bMonitorSdfSchedule bool
---@field bMonitorSdfSurface bool
---@field bMonitorSdfZeroFallback bool
---@field bMonitorSdfFixed bool
---@field bMonitorSdfSubmission bool
---@field bMonitorSdfSync bool
---@field GuardianArrowArea BP_Area_Base_C
---@field GuardianArrowFieldName FString
---@field GuardianArrowComponentClass UClass
---@field AreaDigEffects ULuaArrayHelper<UParticleSystem>
---@field AreaDigEffectOffset FVector
---@field DamageOnlyDigEffects ULuaArrayHelper<UParticleSystem>
---@field bEnableDigRegion bool
---@field DigRegionCellsX int32
---@field DigRegionCellsY int32
---@field DigRegionCellsZ int32
---@field DigRegionOffsetX int32
---@field DigRegionOffsetY int32
---@field DigRegionOffsetZ int32
---@field DigRegionEdgeColor FLinearColor
---@field WoundedMaterial UMaterialInterface
--Edit Below--
local BP_SdfTerrain = {}

local Grid = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainGrid")
local Passage = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainPassage")
local Query = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainQuery")
local Runtime = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainRuntime")
local AreaBase = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
local Rope = UGCGameSystem.UGCRequire("Script.Common.Rope.SdfRope")
-- Region 边框网格半宽 132.5825 cm，粒子初始 XY 倍率 7。Z 沿用原关卡标记的基础高度。
local regionWidthCm = 2 * 132.582535 * 7
local regionHeightScale = 0.52
local hitQueueInterval = 0.01
local workFrameInterval = 0.001
local historyRequestInterval = 0.25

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
    self:StartSdfDigAreaEffects()
    self:BindSdfEntryTrigger()
    self.SdfTimer, self.SdfTimerDelegate = UGCGameSystem.SetTimer(self, function() self:UpdateSdfTerrain() end, 0.05, true)
end

-- 仅供本蓝图绑定服务端的体素入场触发盒。
function BP_SdfTerrain:BindSdfEntryTrigger()
    if not UGCGameSystem.IsServer() then return end
    local box = self.RopeTriggerBox
    if not UE.IsValid(box) then return end
    Rope.RegisterEntryBox(self,box)
    box.OnComponentBeginOverlap:Add(self.OnSdfPawnEntered,self)
    self.bSdfEntryTriggerBound = true
    -- ECollisionEnabled::QueryOnly
    box:SetCollisionEnabled(1)
end

-- 仅供触发盒重叠委托使用。
function BP_SdfTerrain:OnSdfPawnEntered(box, pawn, otherComponent, bodyIndex, bFromSweep, hit)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(pawn) or otherComponent ~= pawn.CapsuleComponent then return end
    self:HandleSdfEntry(pawn,box,bFromSweep,hit)
end

-- 仅供服务端的实际重叠和中心轨迹补判共用。同一轮进盒只广播一次，脚底判定没通过仍可补查。
function BP_SdfTerrain:HandleSdfEntry(pawn,box,bFromSweep,hit,fallback)
    if not UGCGameSystem.IsServer() or not UE.IsValid(box) or not UE.IsValid(pawn) then return end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn)
    if not UE.IsValid(controller) or controller:IsGameplayPawnDead(pawn) then return end
    local climbing = pawn.YXRopeClimbingComponent
    if UE.IsValid(climbing) and climbing:IsUsingRope() then return end
    local owner = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn))
    if not owner or owner <= 0 then return end
    local gameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(gameState) then return end
    local now = UGCGameSystem.GetTimeSeconds(self)
    self.SdfRopeEntries = self.SdfRopeEntries or {}
    local entry = self.SdfRopeEntries[owner]
    if not entry or entry.pawn ~= pawn or now >= entry.expires then
        entry = {owner=owner,pawn=pawn,expires=now+2}
        self.SdfRopeEntries[owner] = entry
        gameState:GetVoxelPawnEnteredTrigger():Broadcast(owner,pawn,self)
    end
    if self.bEnableReturnRope then
        Rope.OnTerrainEntry(self,entry,box,bFromSweep,hit,fallback)
    end
end

-- 快照、预测和补页独立到达，重置后只接受同一代的挖掘记录。
local function PackEdit(terrain, packet)
    if not packet or not terrain.SdfGeneration then return packet end
    return "R" .. terrain.SdfGeneration .. "|" .. packet
end

local function UnpackEdit(packet)
    if not packet or packet == "" then return 0, nil end
    local generation, body = string.match(packet, "^R(%d+)|(.*)$")
    if not generation then return 0, packet end
    return tonumber(generation), body ~= "" and body or nil
end

local function ClearSdfWork(self)
    if self.SdfHitTimer then UGCGameSystem.ClearTimer(self, self.SdfHitTimer) end
    if self.SdfWorkTimer then UGCGameSystem.ClearTimer(self, self.SdfWorkTimer) end
    if self.SdfPassageTimer then UGCGameSystem.ClearTimer(self, self.SdfPassageTimer) end
    self.SdfPassageTimer, self.SdfPassageDelegate = nil, nil
    if self.SdfCrackTimer then UGCGameSystem.ClearTimer(self, self.SdfCrackTimer) end
    self.SdfCrackTimer, self.SdfCrackTimerDelegate = nil, nil
    self.SdfHitTimer, self.SdfHitTimerDelegate, self.SdfHitQueue = nil, nil, nil
    self.SdfWorkTimer, self.SdfWorkTimerDelegate = nil, nil
end

function BP_SdfTerrain:ResetSdfState(generation)
    ClearSdfWork(self)
    self.SdfRopeEntries = nil
    self.SdfRuntime = Runtime.Reset(self.SdfRuntime)
    self.SdfGeneration, self.SdfLoggedSnapshotIndex = generation, 0
end

function BP_SdfTerrain:ResetAtNight()
    if not UGCGameSystem.IsServer() then return end
    local state = self.SdfRuntime
    if not state or state.acceptedHitCount == 0 then return end
    self:ResetSdfState((self.SdfGeneration or 0) + 1)
    self.SdfEditSnapshot = PackEdit(self, "")
    self.SdfPendingEdit = self.SdfEditSnapshot
    UnrealNetwork.RepLazyProperty(self, "SdfEditSnapshot")
    UnrealNetwork.RepLazyProperty(self, "SdfPendingEdit")
    self:ForceNetUpdate()
end

function BP_SdfTerrain:GetReplicatedProperties()
    return {"SdfEditSnapshot", "Lazy"}, {"SdfPendingEdit", "Lazy"}
end

function BP_SdfTerrain:OnRep_SdfEditSnapshot()
    local generation, snapshot = UnpackEdit(self.SdfEditSnapshot)
    self.SnapshotGeneration, self.PendingSdfSnapshot = generation, snapshot
    if not Runtime.IsSyncTimingEnabled(self) or not snapshot or snapshot == "" then return end

    local receivedAt = Runtime.TimingNow(self)
    local lastIndex, firstIndex = string.match(snapshot, "^D|(%d+)|(%d+)|")
    if not lastIndex then return end
    lastIndex = tonumber(lastIndex)
    firstIndex = math.max(tonumber(firstIndex), (self.SdfLoggedSnapshotIndex or 0) + 1)
    if lastIndex < firstIndex then return end
    self.SdfLoggedSnapshotIndex = lastIndex
    local state = self.SdfRuntime
    if state then state.snapshotReceipt = {payload=snapshot, time=receivedAt, firstSeq=firstIndex} end
    Runtime.LogSync(self, "client_snapshot_receive", firstIndex, lastIndex)
end

function BP_SdfTerrain:OnRep_SdfPendingEdit()
    local generation, pending = UnpackEdit(self.SdfPendingEdit)
    self.PendingGeneration, self.PendingSdfEdit = generation, pending
    if not Runtime.IsSyncTimingEnabled(self) or not pending then return end

    local first, records = string.match(pending, "^(%d+)|(.+)$")
    if not first then return end
    first = tonumber(first)
    local last = first - 1
    for _ in string.gmatch(records, "[^;]+") do last = last + 1 end
    local state = self.SdfRuntime
    if state then state.pendingReceipt = {payload=pending, time=Runtime.TimingNow(self)} end
    Runtime.LogSync(self, "client_early_receive", first, last)
end

function BP_SdfTerrain:PublishSdfChanges(state)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return end
    local bChanged = false
    local earlyFirst, earlyLast
    local latest = state.acceptedHitCount
    if self.bEnableClientPrediction ~= false and latest > (state.publishedEarly or 0) and state.pendingHits[latest] then
        local packet
        packet, earlyFirst = Runtime.BuildSyncTail(state.pendingHits, latest, true)
        state.publishedEarly = latest
        if packet then
            self.SdfPendingEdit = PackEdit(self, packet)
            earlyLast = latest
            UnrealNetwork.RepLazyProperty(self, "SdfPendingEdit")
            bChanged = true
        end
    end
    local lastIndex = #state.edits
    local firstIndex
    if (state.published or 0) ~= lastIndex then
        local packet
        packet, firstIndex = Runtime.BuildSyncTail(state.edits, lastIndex, false)
        self.SdfEditSnapshot = PackEdit(self, packet)
        UnrealNetwork.RepLazyProperty(self, "SdfEditSnapshot")
        state.published = lastIndex
        bChanged = true
    end
    if bChanged then self:ForceNetUpdate() end
    if earlyFirst then Runtime.LogSync(self, "server_early_publish", earlyFirst, earlyLast) end
    if firstIndex and Runtime.IsSyncTimingEnabled(self) then
        Runtime.LogSync(self, "server_snapshot_send", math.min(firstIndex,lastIndex), lastIndex)
        ugcprint(string.format("[SdfSyncWindow] head=%d first=%d bytes=%d",lastIndex,firstIndex,#self.SdfEditSnapshot))
    end
end

function BP_SdfTerrain:GetSdfHistoryPage(first, offset)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() or not self.SdfRuntime then return end
    local packet = Runtime.BuildHistoryPage(self.SdfRuntime, first, offset)
    if packet and Runtime.IsSyncTimingEnabled(self) then
        ugcprint(string.format("[SdfSyncPage] event=server_send first=%d offset=%d bytes=%d", first, offset, #packet))
    end
    return PackEdit(self, packet)
end

function BP_SdfTerrain:ReceiveSdfHistoryPage(packet)
    if UGCGameSystem.IsServer() then return end
    local generation, body = UnpackEdit(packet)
    if self.SdfRuntime and generation == (self.SdfGeneration or 0) then
        Runtime.BufferSnapshot(self.SdfRuntime, body)
    end
end

-- 缺号时只请求权威前缀的下一页，重连会从当前客户端尚未确认的序号开始。
function BP_SdfTerrain:RequestSdfHistory(state)
    if UGCGameSystem.IsServer() then return end
    local index, offset = Runtime.GetHistoryGap(state)
    if not index then return end
    local now = UGCGameSystem.GetTimeSeconds(self)
    if now < (state.nextHistoryRequestAt or 0) then return end
    local controller = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(controller) then return end
    state.nextHistoryRequestAt = now + historyRequestInterval
    if Runtime.IsSyncTimingEnabled(self) then
        ugcprint(string.format("[SdfSyncPage] event=client_request first=%d offset=%d", index, offset))
    end
    UnrealNetwork.CallUnrealRPC(controller, controller, "RPC_RequestSdfHistory", self, index, offset)
end

function BP_SdfTerrain:UpdateSdfTerrain()
    local bIsServer = UGCGameSystem.IsServer()
    if not bIsServer then
        if not self.SnapshotGeneration then
            self.SnapshotGeneration, self.PendingSdfSnapshot = UnpackEdit(self.SdfEditSnapshot)
        end
        if not self.PendingGeneration then
            self.PendingGeneration, self.PendingSdfEdit = UnpackEdit(self.SdfPendingEdit)
        end
        local generation = math.max(self.SnapshotGeneration, self.PendingGeneration or 0)
        if generation > (self.SdfGeneration or 0) then self:ResetSdfState(generation) end
    end
    local state = self.SdfRuntime
    if not state.bReady then Runtime.BuildInitial(state) end
    -- If a one-shot timer could not be created, keep processing on the terrain update.
    if self.SdfHitQueue and not self.SdfHitTimer then self:ProcessSdfHit(self.SdfHitQueue) end
    local previousApplied = state.applied
    if not bIsServer then
        local generation = self.SdfGeneration or 0
        Runtime.ApplySnapshot(state, self.SnapshotGeneration == generation and self.PendingSdfSnapshot or nil)
        if self.bEnableClientPrediction ~= false and self.PendingGeneration == generation then
            Runtime.ApplyPendingEdit(state, self.PendingSdfEdit)
        end
        self:RequestSdfHistory(state)
    end
    if state.schedule then
        self:WakeSdfWork(state)
    else
        Runtime.FlushGeometry(state)
        if not bIsServer and state.applied > previousApplied then
            Runtime.LogSync(self, "client_rebuild_complete", previousApplied + 1, state.applied)
        end
    end
    if state.cracks then self:WakeSdfCracks(state) end
    if bIsServer then
        self:PublishSdfChanges(state)
        if self.SdfRopeEntries then Rope.UpdateEntries(self) end
        if state.passage and state.passage.bPending then self:WakeSdfPassage(state) end
    end
end

-- 仅供专服使用。与渲染和碰撞队列分开，判定前未算完的部分由查询接口补齐。
function BP_SdfTerrain:WakeSdfPassage(state)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfPassageTimer or not state.passage.bPending then return end
    self.SdfPassageTimer, self.SdfPassageDelegate = UGCGameSystem.SetTimer(self, function()
        if self.SdfRuntime ~= state then return end
        self.SdfPassageTimer, self.SdfPassageDelegate = nil, nil
        Passage.Advance(state.passage)
        self:WakeSdfPassage(state)
    end, workFrameInterval, false)
end

-- 独立单次定时器，不在卡帧后补跑多份预算。队列排空时不再读钟或轮询。
function BP_SdfTerrain:WakeSdfCracks(state)
    if self.SdfCrackTimer or not Runtime.HasCrackWork(state) then return end
    self.SdfCrackTimer, self.SdfCrackTimerDelegate = UGCGameSystem.SetTimer(self, function()
        if self.SdfRuntime ~= state then return end
        self.SdfCrackTimer, self.SdfCrackTimerDelegate = nil, nil
        Runtime.AdvanceCracks(state)
        self:WakeSdfCracks(state)
    end, workFrameInterval, false)
end

function BP_SdfTerrain:WakeSdfWork(state)
    if self.SdfWorkTimer or not state.bReady or not Runtime.HasScheduledWork(state) then return end
    local schedule = state.schedule
    local profile = schedule.jobs[schedule.first].profile
    -- Re-arm a positive one-shot after each slice, so the timer manager cannot catch up by running several slices together.
    self.SdfWorkTimer, self.SdfWorkTimerDelegate = UGCGameSystem.SetTimer(self, function()
        if self.SdfRuntime ~= state then return end
        self.SdfWorkTimer, self.SdfWorkTimerDelegate = nil, nil
        Runtime.AdvanceScheduledWork(state)
        self:PublishSdfChanges(state)
        self:WakeSdfWork(state)
        if state.cracks then self:WakeSdfCracks(state) end
    end, workFrameInterval, false)
    if profile and profile.bSchedule then
        local counts = profile.counts
        counts.timerArms = (counts.timerArms or 0) + 1
    end
end

function BP_SdfTerrain:BroadcastSdfDigEffect(effect, bDamageOnly)
    if not UGCGameSystem.IsServer() then return end
    if bDamageOnly then
        local effects = self.DamageOnlyDigEffects
        if not effects or effects:Num() == 0 then return end
    end
    local gameState = UGCGameSystem.GetGameState()
    local rpc = UE.IsValid(gameState) and gameState.YX_RPCComponent
    if not rpc or not UE.IsValid(rpc) then return end
    rpc:MulticastUnreliable(self, "RPC_PlaySdfDigEffects", effect.x, effect.y, effect.z,
        effect.nx, effect.ny, effect.nz, effect.bInterior, bDamageOnly)
end

-- S2C：播放专服确认的挖掘或纯扣血特效。
function BP_SdfTerrain:RPC_PlaySdfDigEffects(x, y, z, nx, ny, nz, bInterior, bDamageOnly)
    if UGCGameSystem.IsServer() then return end
    local effects
    if bDamageOnly then
        effects = self.DamageOnlyDigEffects
    elseif bInterior then
        effects = self.InteriorDigEffects
    else
        effects = self.SurfaceDigEffects
    end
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

-- 仅供本蓝图使用。每个客户端按实际可挖范围生成一份循环标记。
function BP_SdfTerrain:StartSdfDigAreaEffects()
    if UGCGameSystem.IsServer() then return end
    if not self.bShowDigRegionEffect or UE.IsValid(self.SdfDigAreaEmitter) then return end
    local state = self.SdfRuntime
    local lo, hi = Grid.GetDigBounds(state.grid)
    if not lo or not UE.IsValid(self.DigRegionTemplate) then return end

    local center = Vector.New((lo[1]+hi[1])/2, (lo[2]+hi[2])/2, hi[3]+3)
    local position = UGCMathUtility.TransformLocation(self:GetTransform(), center)
    local height = self.DigRegionEffectHeightMultiplier
    if not Grid.IsFinite(height) or height <= 0 then height = 1 end
    local scale = Vector.New((hi[1]-lo[1])*state.scale/regionWidthCm,
        (hi[2]-lo[2])*state.scale/regionWidthCm, regionHeightScale*height*state.scale)
    self.SdfDigAreaEmitter = UGCGameSystem.SpawnEmitterAtLocation(self, self.DigRegionTemplate,
        position, self:K2_GetActorRotation(), scale, false)
end

function BP_SdfTerrain:SubtractSphere(worldPoint, radius, hitPoint, hitNormal)
    return self:SubtractBrush({{center=worldPoint, radius=radius}}, hitPoint, hitNormal)
end

function BP_SdfTerrain:SubtractBrush(shapes, hitPoint, hitNormal, swing, vertexDamage, profile)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return false end
    local state = self.SdfRuntime
    if not state then return false end
    -- 区域外只发瞬时表面特效，不占用命中序号。直接传入形状时以首个中心为准。
    local point = hitPoint or (shapes and shapes[1] and shapes[1].center)
    if not Runtime.IsDigPointAllowed(state, point) then
        if Runtime.IsValidShovelContact(point, hitNormal) then
            self:BroadcastSdfDigEffect({x=point.X, y=point.Y, z=point.Z,
                nx=hitNormal.X, ny=hitNormal.Y, nz=hitNormal.Z, bInterior=false}, false)
        end
        return false, "outside_dig_region"
    end
    return Runtime.Subtract(state, shapes, hitPoint, hitNormal, swing, vertexDamage, profile)
end

-- 取得笔刷并应用一次已确认的地形命中。
function BP_SdfTerrain:ApplySdfTerrainHit(point, normal, swing, vertexDamage, brushMultiplier, profile)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return false end
    local state = self.SdfRuntime
    local brush = Runtime.GetBrush(state)
    if UE.IsValid(brush) and brush.ApplyToTerrain then
        local multiplier = brushMultiplier or state.brushRadiusMultiplier
        return brush:ApplyToTerrain(self, point, normal, multiplier, swing, vertexDamage, profile)
    end
    if not state.bBrushReported then
        ugcprint("[SdfTerrain] BP_SdfBrush is missing or not bound to its Lua script")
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
    local state = self.SdfRuntime
    Runtime.RunPreparedHit(state, hit.operation, hit.worldRadius)
    self:PublishSdfChanges(state)
    self:WakeSdfWork(state)
end

-- 确认命中后先发布，再按配置让权威 SDF 工作入队。
function BP_SdfTerrain:QueuePreparedSdfHit(operation, worldRadius)
    if not UGCGameSystem.IsServer() then return false end
    local state = self.SdfRuntime
    self:PublishSdfChanges(state)
    local queue = self.SdfHitQueue
    local profile = operation.profile
    if profile and profile.bSchedule then profile.hitWaitStartedAt = profile.clock() end
    if not queue and (self.bDisableHitQueue or not operation.swing) then
        Runtime.RunPreparedHit(state, operation, worldRadius)
        self:PublishSdfChanges(state)
        self:WakeSdfWork(state)
        return true
    end
    if not queue then
        queue = {first=1, last=0}
        self.SdfHitQueue = queue
    end
    queue.last = queue.last + 1
    queue[queue.last] = {operation=operation, worldRadius=worldRadius}
    if not self.SdfHitTimer then self:ScheduleSdfHit(queue) end
    return true, "queued"
end

-- 仅供本蓝图使用。按地形归属取土壤配置，隔着区域边界挥铲也使用同一块土的血量。
function BP_SdfTerrain:ResolveSdfSoil(state)
    if not UGCGameSystem.IsServer() or state.soilAreaID then return end
    -- 首次有效命中入队时已记录满血和范围。即使使用实例回退值，同一代地形也不能再换基准。
    if (state.acceptedHitCount or 0) > 0 then return end
    local lo, hi = Grid.GetDigBounds(state.grid)
    if not lo then return end
    local center = Vector.New((lo[1]+hi[1])/2, (lo[2]+hi[2])/2, hi[3])
    local area = AreaBase:GetFieldAreaAt(UGCMathUtility.TransformLocation(self:GetTransform(), center))
    local row = area and area:GetAreaRow()
    -- 首次有效命中前仍可重查，区域外仅播放特效的命中不锁定回退值。
    if not row then return end
    if state.vertexMaxHealth then
        -- 仅 PIE 测试地块可指定实例血量，范围仍取区域表。
        local bUseInstanceHealth = UGCGameSystem.IsDebug() and UGCGameSystem.GetPlatformInfo() == "PIE"
            and self:ActorHasTag("SdfUseInstanceHealthPIE")
        if not bUseInstanceHealth then
            state.vertexMaxHealth = Grid.PositiveInt(row.SoilHealth) or state.vertexMaxHealth
        end
    end
    local brush = row.SoilBrushMultiplier
    if Grid.IsFinite(brush) and brush > 0 then state.brushRadiusMultiplier = brush end
    state.soilAreaID = area:GetAreaID()
end

function BP_SdfTerrain:QueueSdfShovelHit(attacker, shovel, hitComponent, point, normal, swing, shovelLevel, profile)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return false end
    if not Query.IsChunkHit(self, hitComponent) then return false,"hit_other_actor" end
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

    -- 队列只保存本次参数，装备和属性的后续变化留给下一次命中。
    local state = self.SdfRuntime
    if not state then return false, "terrain_unavailable" end
    local power, reach = Runtime.ResolveStrengthDigSettings(attacker)
    if not power then return false, "strength_unavailable" end
    self:ResolveSdfSoil(state)
    local shovelSettings = Runtime.ResolveShovelDigSettings(shovelLevel or Runtime.ResolveShovelLevel(attacker))
    -- 同步协议记录整数血量，只在所有倍率乘完后取整。
    local vertexDamage
    if state.vertexMaxHealth then
        local damage = math.floor(power * shovelSettings.strengthMultiplier + 0.5)
        vertexDamage = math.min(state.vertexMaxHealth, math.max(1, damage))
    end
    -- 三项倍率合成后才保底，土壤可以缩小高力量玩家的笔刷。
    local brushMultiplier = math.max(1, state.brushRadiusMultiplier * shovelSettings.brushMultiplier * reach)
    profile = state.bEnableSdfTiming and Runtime.NewTiming(self, "authority", state.timingOptions, profile) or nil
    if profile then
        profile.swing = swing
        if profile.bOverall then profile.hitQueuedAt = profile.clock() end
    end
    return self:ApplySdfTerrainHit(point, normal, swing, vertexDamage, brushMultiplier, profile)
end

function BP_SdfTerrain:ReceiveEndPlay()
    local emitter = self.SdfDigAreaEmitter
    if UE.IsValid(emitter) then emitter:K2_DestroyComponent(emitter) end
    self.SdfDigAreaEmitter = nil
    if self.SdfTimer then UGCGameSystem.ClearTimer(self, self.SdfTimer) end
    self.SdfTimer, self.SdfTimerDelegate = nil, nil
    ClearSdfWork(self)
    local box = self.RopeTriggerBox
    if UGCGameSystem.IsServer() and self.bSdfEntryTriggerBound and UE.IsValid(box) then
        box.OnComponentBeginOverlap:Remove(self.OnSdfPawnEntered,self)
    end
    Rope.DestroyAttached(self)
    Runtime.Destroy(self.SdfRuntime)
    self.SdfRuntime = nil
    local parent = BP_SdfTerrain.SuperClass
    if parent and parent.ReceiveEndPlay then parent.ReceiveEndPlay(self) end
end

return BP_SdfTerrain
