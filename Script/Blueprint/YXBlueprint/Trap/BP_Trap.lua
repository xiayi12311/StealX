---@class BP_Trap_C:AActor
---@field EffectRoot USceneComponent
---@field TrapMesh UStaticMeshComponent
---@field TriggerCapsule UCapsuleComponent
---@field DefaultSceneRoot USceneComponent
---@field PlacementCooldown float
---@field ArmDelay float
---@field Lifetime float
---@field HoldSeconds float
---@field RecoverDistance float
---@field MaxPlaceDistance float
---@field FootprintRadius float
---@field TriggerRadius float
---@field TriggerHalfHeight float
---@field bAlwaysIgnoreOwner bool
---@field bRequireTreasure bool
---@field TrapModel UStaticMesh
---@field StandMontage UAnimMontage
---@field StandPlaceTime float
---@field StandRecoverTime float
---@field CrouchMontage UAnimMontage
---@field CrouchPlaceTime float
---@field CrouchRecoverTime float
---@field ProneMontage UAnimMontage
---@field PronePlaceTime float
---@field ProneRecoverTime float
---@field PlaceOnceFX ULuaArrayHelper<UParticleSystem>
---@field PlaceOnceSounds ULuaArrayHelper<UAkAudioEvent>
---@field PlaceLoopFX ULuaArrayHelper<UParticleSystem>
---@field PlaceLoopSounds ULuaArrayHelper<UAkAudioEvent>
---@field bWaitUntilArmed bool
---@field IdleOnceFX ULuaArrayHelper<UParticleSystem>
---@field IdleOnceSounds ULuaArrayHelper<UAkAudioEvent>
---@field IdleLoopFX ULuaArrayHelper<UParticleSystem>
---@field IdleLoopSounds ULuaArrayHelper<UAkAudioEvent>
---@field RecoverOnceFX ULuaArrayHelper<UParticleSystem>
---@field RecoverOnceSounds ULuaArrayHelper<UAkAudioEvent>
---@field RecoverLoopFX ULuaArrayHelper<UParticleSystem>
---@field RecoverLoopSounds ULuaArrayHelper<UAkAudioEvent>
---@field TriggerOnceFX ULuaArrayHelper<UParticleSystem>
---@field TriggerOnceSounds ULuaArrayHelper<UAkAudioEvent>
---@field TriggerLoopFX ULuaArrayHelper<UParticleSystem>
---@field TriggerLoopSounds ULuaArrayHelper<UAkAudioEvent>
---@field bReturnAfterHold bool
---@field TriggerIntervalSeconds float
--Edit Below--
local BP_Trap = { TrapSnapshot = "" }

function BP_Trap:GetReplicatedProperties()
    return "TrapSnapshot"
end

function BP_Trap:ReceiveBeginPlay()
    BP_Trap.SuperClass.ReceiveBeginPlay(self)
    self.TrapMesh:SetCollisionEnabled(0)
    self.TriggerCapsule:SetCollisionEnabled(0)
    if not UGCGameSystem.IsServer() then
        if UE.IsValid(self.TrapModel) then self.TrapMesh:SetStaticMesh(self.TrapModel) end
        self.bVisualReady = true
        self:OnRep_TrapSnapshot()
    end
end

function BP_Trap:IsAvailable()
    return self.Stage=="Placed" or self.Stage=="Armed"
end

-- 仅供本陷阱使用。阶段和起止时刻一起同步，晚进入视野时仅恢复还在持续的表现。
function BP_Trap:SetStage(stage,seconds)
    if not UGCGameSystem.IsServer() then return end
    self.Stage = stage
    local now = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    self.StageEnd = now + seconds
    local normal = self.GroundNormal
    self.TrapSnapshot = string.format("%s|%s|%.3f|%.3f|%.3f|%.6f|%.6f|%.6f",
        stage,self.OwnerKey,now,self.StageEnd,self.PlaceEnd,normal.X,normal.Y,normal.Z)
end

function BP_Trap:Deploy(source,pawn,placeRemaining,normal)
    if not UGCGameSystem.IsServer() then return end
    self.Source = source
    self.GroundNormal = normal
    self.OwnerKey = tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn))
    local now = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    self.PlaceEnd = now + placeRemaining
    self.Expires = now + math.max(0.1,self.Lifetime)
    self.NextFloorCheck = now + 1
    self:SetStage("Placed",math.max(0,self.ArmDelay))
    local box = self.TriggerCapsule
    local radius = math.max(1,self.TriggerRadius)
    local half = math.max(radius,self.TriggerHalfHeight)
    box:SetCapsuleSize(radius,half,false)
    box:K2_SetRelativeLocation(Vector.New(0,0,half),false,nil,true)
    box:SetCollisionResponseToAllChannels(0)
    box:SetCollisionResponseToChannel(2,1)
    box.OnComponentBeginOverlap:Add(self.OnEnter,self)
    box.OnComponentEndOverlap:Add(self.OnLeave,self)
    box:SetCollisionEnabled(1)
    self.bOwnerOutside = not box:IsOverlappingActor(pawn)
    self.Timer = UGCTimerUtility.CreateLuaTimer(0.1,function()
        if UE.IsValid(self) then self:UpdateTrap() end
    end,true)
end

function BP_Trap:OnEnter(component,pawn)
    if not UGCGameSystem.IsServer() then return end
    if self.Stage=="Armed" then self:CaptureNearest(pawn) end
end

function BP_Trap:OnLeave(component,pawn)
    if not UGCGameSystem.IsServer() then return end
    if not self.bOwnerOutside and UE.IsValid(pawn) and pawn.HasLobbyProtection
        and tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn))==self.OwnerKey
        and not self.TriggerCapsule:IsOverlappingActor(pawn) then self.bOwnerOutside=true end
end

-- 仅供本陷阱使用。原支撑面消失后不让夹子悬空，也不把玩家吸到下一层。
function BP_Trap:HasSupport()
    if not UGCGameSystem.IsServer() then return false end
    local p = self:K2_GetActorLocation()
    local hit = UGCObjectUtility.NewStruct("HitResult")
    local ignore = self.Source:TraceIgnore(self)
    for _,pawn in pairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        if UE.IsValid(pawn) then ignore[#ignore+1]=pawn end
    end
    return UGCSceneQueryUtility.QueryByLineWithChannel(hit,self,Vector.New(p.X,p.Y,p.Z+10),
        Vector.New(p.X,p.Y,p.Z-10),ignore,ECollisionChannel.ECC_Pawn)
        and hit.bBlockingHit and not hit.bStartPenetrating and hit.ImpactNormal.Z>=0.72
end

function BP_Trap:UpdateTrap()
    if not UGCGameSystem.IsServer() then return end
    local now = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    if self.Stage=="Releasing" then
        if now>=self.StageEnd then self:K2_DestroyActor() end
        return
    end
    if self.Stage=="Triggered" then
        if now>=self.StageEnd or not UE.IsValid(self.Target) or self.Target.TrapHolder~=self then
            self:ReleaseTarget()
            self:K2_DestroyActor()
        end
        return
    end

    if not self:IsAvailable() then return end
    if now>=self.Expires or not UE.IsValid(self.Source) then self:K2_DestroyActor() return end
    if now>=self.NextFloorCheck then
        self.NextFloorCheck=now+1
        if not self:HasSupport() then self:K2_DestroyActor() return end
    end
    if not self.bAlwaysIgnoreOwner and not self.bOwnerOutside then
        local owner=UGCGameSystem.GetPlayerPawnByPlayerController(self.Source:GetOwner())
        self.bOwnerOutside=not UE.IsValid(owner) or not self.TriggerCapsule:IsOverlappingActor(owner)
    end
    if self.Stage=="Placed" and now>=self.StageEnd then self:SetStage("Armed",self.Expires-now) end
    if self.Stage~="Armed" then return end
    self:CaptureNearest()
end

-- 仅供本陷阱使用。激活时也扫描静止目标，按其他玩家优先、距离、玩家编号依次尝试。
function BP_Trap:CaptureNearest(entering)
    if not UGCGameSystem.IsServer() then return end
    local candidates,center = {},self:K2_GetActorLocation()
    local function add(pawn)
        if not UE.IsValid(pawn) or not pawn.CanReceiveShovelHit then return end
        local key = tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn))
        local bOwner = self.OwnerKey==key
        if bOwner and (self.bAlwaysIgnoreOwner or not self.bOwnerOutside) then return end
        local p = pawn:K2_GetActorLocation()
        candidates[#candidates+1] = {pawn=pawn,key=key,bOwner=bOwner,
            distance=(p.X-center.X)^2+(p.Y-center.Y)^2+(p.Z-center.Z)^2}
    end
    -- BeginOverlap 可能早于引擎更新重叠列表。
    if entering then add(entering) end
    for _,pawn in pairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        if pawn~=entering and UE.IsValid(pawn) and self.TriggerCapsule:IsOverlappingActor(pawn) then add(pawn) end
    end
    table.sort(candidates,function(a,b)
        if a.bOwner~=b.bOwner then return not a.bOwner end
        if a.distance~=b.distance then return a.distance<b.distance end
        return a.key<b.key
    end)
    for _,candidate in ipairs(candidates) do
        self:TryCapture(candidate.pawn)
        if self.Stage~="Armed" then return end
    end
end

function BP_Trap:TryCapture(pawn)
    if not UGCGameSystem.IsServer() then return end
    if self.Stage~="Armed" or not UE.IsValid(pawn) or not pawn.CanReceiveShovelHit or not UE.IsValid(self.Source)
        or pawn:IsActionRestricted() or not pawn:CanReceiveShovelHit() then return end

    local pc = UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn)
    if not UE.IsValid(pc) then return end
    -- 同一受害者跨放置者、跨角色共用触发间隔，失败的捕获不占用间隔。
    local victim = pc.YXTrapComponent
    local now = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    if UE.IsValid(victim) and now < (victim.NextTrapTriggerAt or 0) then return end
    local bag = pc.YXOriginalTreasureComponent
    local held = UE.IsValid(bag) and bag:FindMyHeldOriginalTreasure()
    if self.bRequireTreasure and not UE.IsValid(held) then return end
    local ignore = self.Source:GroundIgnore(pawn,self)
    if UE.IsValid(held) then ignore[#ignore+1]=held end
    local p = self:K2_GetActorLocation()
    local destination = self.Source:Destination(pawn,p,ignore)
    if not destination or pawn:HasLobbyProtection(p) or not self:HasSupport() then return end
    -- 落点与遮挡通过后立即结算。先占用陷阱，避免脱绳或传送重入重叠回调。
    self.Target = pawn
    self:SetStage("Triggered",math.max(0.1,self.HoldSeconds))
    if UE.IsValid(victim) then
        victim.NextTrapTriggerAt = now + math.max(0,self.TriggerIntervalSeconds or 0)
    end
    if self.bReturnAfterHold ~= false then self.RefundAt = self.StageEnd end
    self.TriggerCapsule:SetCollisionEnabled(0)
    -- 返程绳逻辑关闭，保留旧代码。
    -- local rope = pawn.YXRopeClimbingComponent
    -- if UE.IsValid(rope) then rope:DetachForTrap() end
    pawn:BeginTrapHold(self,pc,destination)
    if UE.IsValid(bag) then bag:ForceDropOriginalTreasure(pawn,destination) end
    -- 延迟返还时由 ReceiveEndPlay 统一清账，期间仍占用放置者的一个名额。
    if not self.RefundAt and UE.IsValid(self.Source) then self.Source:ReturnTrap(self) end
end

function BP_Trap:Recover(source,duration)
    if not UGCGameSystem.IsServer() then return end
    if self.Source~=source or not self:IsAvailable() then return end
    self:SetStage("Releasing",duration)
    self.TriggerCapsule:SetCollisionEnabled(0)
    source:ReturnTrap(self)
end

function BP_Trap:ReleaseTarget()
    if not UGCGameSystem.IsServer() then return end
    local pawn = self.Target
    self.Target = nil
    if not UE.IsValid(pawn) then return end
    if pawn.TrapHolder==self then pawn:EndTrapHold() end
end

-- 仅供本陷阱使用。部分 OE 版本的循环音效没有单独的播放 ID。
function BP_Trap:PlayLoopSounds(phase,effects)
    if UGCGameSystem.IsServer() then return end
    effects.sounds,effects.bAttached = {},false
    local sounds = self[phase.."LoopSounds"]
    for i=1,sounds and sounds:Num() or 0 do
        local sound = sounds:Get(i)
        if UE.IsValid(sound) then
            local id = UGCSoundManagerSystem.PlaySoundWithLoop(sound,self)
            if id then effects.sounds[#effects.sounds+1]=id else effects.bAttached=true end
        end
    end
end

-- 仅供本陷阱使用。每个阶段独立持有循环资源，放置尾段和待机允许重叠。
function BP_Trap:ShowPhase(phase,bPlayOnce)
    if UGCGameSystem.IsServer() then return end
    self.Loops = self.Loops or {}
    if self.Loops[phase] then return end
    local effects = {particles={}}
    self.Loops[phase]=effects
    local p = self.EffectRoot:K2_GetComponentLocation()
    local rot = self.EffectRoot:K2_GetComponentRotation()
    local function play(kind,bLoop)
        local fx = self[phase..kind.."FX"]
        for i=1,fx and fx:Num() or 0 do
            local template=fx:Get(i)
            if UE.IsValid(template) then
                local emitter=UGCGameSystem.SpawnEmitterAtLocation(self,template,p,rot,Vector.New(1,1,1),not bLoop)
                if bLoop and UE.IsValid(emitter) then effects.particles[#effects.particles+1]=emitter end
            end
        end
        if bLoop then
            self:PlayLoopSounds(phase,effects)
        else
            local sounds = self[phase.."OnceSounds"]
            for i=1,sounds and sounds:Num() or 0 do
                local sound=sounds:Get(i)
                if UE.IsValid(sound) then UGCSoundManagerSystem.PlaySoundAtLocation(sound,p,rot) end
            end
        end
    end
    if bPlayOnce then play("Once",false) end
    play("Loop",true)
end

function BP_Trap:StopPhase(phase)
    if UGCGameSystem.IsServer() then return end
    local effects = self.Loops and self.Loops[phase]
    if not effects then return end
    self.Loops[phase]=nil
    for _,emitter in ipairs(effects.particles) do
        if UE.IsValid(emitter) then emitter:K2_DestroyComponent(emitter) end
    end
    if effects.bAttached then
        UGCSoundManagerSystem.StopSoundByActor(self)
        -- 放置结束时恢复被连带停止的待机声音，不重播一次性音效或粒子。
        if phase=="Place" and self:IsAvailable() and self.Loops.Idle then
            self:PlayLoopSounds("Idle",self.Loops.Idle)
        end
    else
        for _,id in ipairs(effects.sounds) do UGCSoundManagerSystem.StopSoundByID(id) end
    end
end

-- 仅供本陷阱使用。PC 可能晚于陷阱生成，重试到本地组件就绪。
function BP_Trap:RegisterLocal()
    if UGCGameSystem.IsServer() then return end
    if not self:IsAvailable() then
        if UE.IsValid(self.LocalSource) and self.LocalSource.Placed then self.LocalSource.Placed[self]=nil end
        return
    end
    local pc = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(pc) or not UE.IsValid(pc.YXTrapComponent) then
        if not self.RegisterTimer then
            self.RegisterTimer=UGCTimerUtility.CreateLuaTimer(0.25,function()
                if UE.IsValid(self) then self.RegisterTimer=nil self:RegisterLocal() end
            end,false)
        end
        return
    end
    if tostring(UGCGameSystem.GetPlayerKeyByPlayerController(pc))~=self.OwnerKey then return end
    local source=pc.YXTrapComponent
    self.LocalSource=source
    source.Placed=source.Placed or {}
    source.Placed[self]=true
end

-- 仅供本陷阱使用。用落点法线作局部 Z 轴，保留蓝图中模型和特效各自的旋转偏移。
function BP_Trap:AlignVisuals(normal)
    if UGCGameSystem.IsServer() then return end
    local basis = UGCMathUtility.MakeRotFromZX(normal,self:GetActorForwardVector())
    local inverseYaw = Rotator.New(0,-self:K2_GetActorRotation().Yaw,0)
    for _,part in ipairs({self.TrapMesh,self.EffectRoot}) do
        local offset = UGCMathUtility.ComposeRotators(part:K2_GetComponentRotation(),inverseYaw)
        part:K2_SetWorldRotation(UGCMathUtility.ComposeRotators(offset,basis),false,nil,true)
    end
end

function BP_Trap:OnRep_TrapSnapshot()
    if UGCGameSystem.IsServer() then return end
    if not self.bVisualReady or not self.TrapSnapshot or self.TrapSnapshot==self.Applied then return end
    local stage,key,start,finish,placeEnd,nx,ny,nz = string.match(self.TrapSnapshot,
        "^([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)$")
    if not stage then return end
    if not self.Applied then
        self:AlignVisuals(Vector.New(tonumber(nx),tonumber(ny),tonumber(nz)))
    end
    self.Applied,self.Stage,self.OwnerKey=self.TrapSnapshot,stage,key
    self:RegisterLocal()
    self.TrapMesh:SetVisibility(UE.IsValid(self.TrapModel) and stage~="Releasing",true)
    local now=UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    local bRecent=now-tonumber(start)<1
    if self:IsAvailable() then
        local remaining=tonumber(placeEnd)-now
        if remaining>0 and not self.PlaceTimer then
            self:ShowPhase("Place",true)
            self.PlaceTimer=UGCTimerUtility.CreateLuaTimer(remaining,function()
                if UE.IsValid(self) then self:StopPhase("Place") end
            end,false)
        end
        if not self.bWaitUntilArmed or stage=="Armed" then self:ShowPhase("Idle",bRecent) end
    else
        self:StopPhase("Place")
        self:StopPhase("Idle")
        local remaining=tonumber(finish)-now
        if remaining>0 then
            local phase=stage=="Releasing" and "Recover" or "Trigger"
            self:ShowPhase(phase,bRecent)
            self.EndTimer=UGCTimerUtility.CreateLuaTimer(remaining,function()
                if UE.IsValid(self) then self:StopPhase(phase) end
            end,false)
        end
    end
end

function BP_Trap:ReceiveEndPlay()
    if self.Timer then UGCTimerUtility.RemoveLuaTimer(self.Timer) end
    if UGCGameSystem.IsServer() then
        self:ReleaseTarget()
        if UE.IsValid(self.Source) then self.Source:ReturnTrap(self) end
        if UE.IsValid(self.TriggerCapsule) then
            self.TriggerCapsule.OnComponentBeginOverlap:Remove(self.OnEnter,self)
            self.TriggerCapsule.OnComponentEndOverlap:Remove(self.OnLeave,self)
        end
    else
        self.Stage="Ended"
        self:RegisterLocal()
        if self.PlaceTimer then UGCTimerUtility.RemoveLuaTimer(self.PlaceTimer) end
        if self.EndTimer then UGCTimerUtility.RemoveLuaTimer(self.EndTimer) end
        if self.RegisterTimer then UGCTimerUtility.RemoveLuaTimer(self.RegisterTimer) end
        for _,phase in ipairs({"Place","Idle","Recover","Trigger"}) do self:StopPhase(phase) end
    end
    BP_Trap.SuperClass.ReceiveEndPlay(self)
end

return BP_Trap
