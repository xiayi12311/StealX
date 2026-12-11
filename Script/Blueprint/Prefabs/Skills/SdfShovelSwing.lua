---@class SdfShovelSwing_C:PESkillTemplate_Base_C
--Edit Below--
local SdfShovelSwing = {}

local Runtime = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainRuntime")

function SdfShovelSwing:GroundAttack_Entry()
    local swing = math.random(0, 2)
    if swing == 0 then
        self:JumpToState("AttackLeft")
    elseif swing == 1 then
        self:JumpToState("AttackRight")
    else
        self:JumpToState("AttackMid")
    end
end

function SdfShovelSwing:OnApply_BP(character)
    local parent = SdfShovelSwing.SuperClass
    if parent and parent.OnApply_BP then parent.OnApply_BP(self, character) end
    if not UGCGameSystem.IsServer() or not UE.IsValid(character) then return end

    local weapon = UGCWeaponManagerSystem.GetCurrentWeapon(character)
    if UE.IsValid(weapon) then self:SyncWeaponAbilityLevel(weapon) end
end

-- 装备、生效顺序和手持升级都从当前武器刷新 Ability Level。
function SdfShovelSwing:SyncWeaponAbilityLevel(weapon)
    if not UGCGameSystem.IsServer() then return end
    local abilityLevel = Runtime.ResolveWeaponAbilityLevel(weapon, self.MaxSkillLevel)
    if self.SkillLevel ~= abilityLevel then self:SetSkillLevel(abilityLevel) end
    return abilityLevel
end

function SdfShovelSwing:SdfStartSwing()
    if not UGCGameSystem.IsServer() then return end
    self.SdfSwingShovel, self.SdfSwingStartedAt = nil, nil
    local attacker = self:GetOwnerActor()
    if not UE.IsValid(attacker) then return end
    if Runtime.HasMonitoredTerrain() then self.SdfSwingStartedAt = Runtime.TimingNow(attacker) end
    local shovel = UGCWeaponManagerSystem.GetCurrentWeapon(attacker)
    if UE.IsValid(shovel) then
        self:SyncWeaponAbilityLevel(shovel)
        self.SdfSwingShovel = UGCObjectUtility.MakeWeakObjectPtr(shovel)
    end
end

-- 仅供本技能记录服务端挥击判定。
function SdfShovelSwing.ReportDig(swing,result,actor,profile)
    if profile and profile.bHit == false then return end
    local name = UE.IsValid(actor) and UGCObjectUtility.GetObjectName(actor) or "-"
    local phases = profile and profile.values or {}
    print(string.format("[SdfMelee] swing=%s result=%s hit=%s windup_ms=%.3f sweep_ms=%.3f sweep_count=%d",
        swing, result, name, phases.windup and phases.windup * 1000 or -1,
        phases.sweep and phases.sweep * 1000 or -1, profile and profile.sweepCount or 0))
end

function SdfShovelSwing:SdfDigImpact()
    if not UGCGameSystem.IsServer() then return end
    local shovelReference, swingStartedAt = self.SdfSwingShovel, self.SdfSwingStartedAt
    self.SdfSwingShovel, self.SdfSwingStartedAt = nil, nil
    local attacker = self:GetOwnerActor()
    if not UE.IsValid(attacker) then return end
    local profile
    if Runtime.HasMonitoredTerrain() then
        profile = Runtime.NewTiming(attacker, "authority")
        if swingStartedAt then profile.values.windup = profile.clock() - swingStartedAt end
    end
    self.SdfDigSequence = (self.SdfDigSequence or 0)+1
    local swing = string.format("%s:%d",UGCObjectUtility.GetObjectName(attacker),self.SdfDigSequence)
    if not shovelReference then return SdfShovelSwing.ReportDig(swing,"no_weapon_at_swing_start",nil,profile) end

    local shovel = UGCObjectUtility.GetObjectFromWeakObjectPtr(shovelReference)
    if not UE.IsValid(shovel) or UGCWeaponManagerSystem.GetCurrentWeapon(attacker) ~= shovel then
        return SdfShovelSwing.ReportDig(swing,"weapon_changed",nil,profile)
    end

    local reach = self.DigReachCm or 170
    local radius = self.DigSweepRadiusCm or 20
    if reach <= 0 or radius <= 0 then return SdfShovelSwing.ReportDig(swing,"invalid_sweep_size",nil,profile) end

    local origin = attacker:K2_GetActorLocation()
    local rotation = attacker:GetControlRotation()
    local aim = UGCMathUtility.GetForwardVector(rotation)
    local ignoredActors = {attacker, shovel}
    -- 体积只挡移动不挡查询，挖掘扫掠必须排除它，否则命中体积会被判成非地形。
    local gameState = UGCGameSystem.GetGameState()
    local volume = UE.IsValid(gameState) and gameState:GetSpecialBlockingVolume() or nil
    if volume then ignoredActors[#ignoredActors+1] = volume end
    local endpoint = Vector.New(origin.X + aim.X * reach, origin.Y + aim.Y * reach, origin.Z + aim.Z * reach)
    local sweepStart = profile and profile.clock()
    local bHit, hit = UGCSceneQueryUtility.QueryBySphereSingle(
        attacker, origin, endpoint, ESceneQueryType.PlayerHand, radius, ignoredActors, true)
    if profile then
        profile.values.sweep = profile.clock() - sweepStart
        profile.sweepCount = 1
    end
    if not bHit and aim.Z > -0.8 then
        -- A level swing can pass above the ground. Try the downward stroke within the same reach.
        local forward = UGCMathUtility.GetForwardVector(Rotator.New(0, rotation.Yaw, 0))
        endpoint = Vector.New(origin.X + forward.X * reach * 0.6, origin.Y + forward.Y * reach * 0.6,
            origin.Z - reach * 0.8)
        sweepStart = profile and profile.clock()
        bHit, hit = UGCSceneQueryUtility.QueryBySphereSingle(
            attacker, origin, endpoint, ESceneQueryType.PlayerHand, radius, ignoredActors, true)
        if profile then
            profile.values.sweep = profile.values.sweep + profile.clock() - sweepStart
            profile.sweepCount = 2
        end
    end
    if not bHit or not hit then return SdfShovelSwing.ReportDig(swing,"sweep_miss",nil,profile) end
    if hit.bStartPenetrating then return SdfShovelSwing.ReportDig(swing,"sweep_start_penetrating",nil,profile) end
    if not hit.bBlockingHit then return SdfShovelSwing.ReportDig(swing,"sweep_not_blocking",nil,profile) end

    local hitActor = hit.Actor
    if hitActor then
        local bResolved, actor = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr, hitActor)
        if bResolved then hitActor = actor end
    end
    if not UE.IsValid(hitActor) and hit.Component then
        local bResolved, component = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr, hit.Component)
        if not bResolved then component = hit.Component end
        if UE.IsValid(component) then hitActor = UGCObjectUtility.GetObjectOuter(component) end
    end

    local abilityLevel = self:SyncWeaponAbilityLevel(shovel)
    local digSettings = Runtime.ResolveWeaponDigSettings(shovel, abilityLevel)
    local bAccepted, result = Runtime.TryShovelDig(
        attacker, shovel, hitActor, hit.ImpactPoint, hit.ImpactNormal, swing, digSettings, profile)
    SdfShovelSwing.ReportDig(swing,result or (bAccepted and "accepted" or "rejected"),hitActor,profile)
end

return SdfShovelSwing
