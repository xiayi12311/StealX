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

function SdfShovelSwing:SdfStartSwing()
    if not UGCGameSystem.IsServer() then return end
    self.SdfSwingShovel = nil
    local attacker = self:GetOwnerActor()
    if not UE.IsValid(attacker) then return end
    local shovel = UGCWeaponManagerSystem.GetCurrentWeapon(attacker)
    if UE.IsValid(shovel) then
        self.SdfSwingShovel = UGCObjectUtility.MakeWeakObjectPtr(shovel)
    end
end

-- 仅供本技能记录服务端挥击判定。
function SdfShovelSwing.ReportDig(swing,result,actor)
    local name = UE.IsValid(actor) and UGCObjectUtility.GetObjectName(actor) or "-"
    print(string.format("[SdfMelee] swing=%s result=%s hit=%s",swing,result,name))
end

function SdfShovelSwing:SdfDigImpact()
    if not UGCGameSystem.IsServer() then return end
    local shovelReference = self.SdfSwingShovel
    self.SdfSwingShovel = nil
    local attacker = self:GetOwnerActor()
    if not UE.IsValid(attacker) then return end
    self.SdfDigSequence = (self.SdfDigSequence or 0)+1
    local swing = string.format("%s:%d",UGCObjectUtility.GetObjectName(attacker),self.SdfDigSequence)
    if not shovelReference then return SdfShovelSwing.ReportDig(swing,"no_weapon_at_swing_start") end

    local shovel = UGCObjectUtility.GetObjectFromWeakObjectPtr(shovelReference)
    if not UE.IsValid(shovel) or UGCWeaponManagerSystem.GetCurrentWeapon(attacker) ~= shovel then
        return SdfShovelSwing.ReportDig(swing,"weapon_changed")
    end

    local reach = self.DigReachCm or 170
    local radius = self.DigSweepRadiusCm or 20
    if reach <= 0 or radius <= 0 then return SdfShovelSwing.ReportDig(swing,"invalid_sweep_size") end

    local origin = attacker:K2_GetActorLocation()
    local rotation = attacker:GetControlRotation()
    local aim = UGCMathUtility.GetForwardVector(rotation)
    local ignoredActors = {attacker, shovel}
    local endpoint = Vector.New(origin.X + aim.X * reach, origin.Y + aim.Y * reach, origin.Z + aim.Z * reach)
    local bHit, hit = UGCSceneQueryUtility.QueryBySphereSingle(
        attacker, origin, endpoint, ESceneQueryType.PlayerHand, radius, ignoredActors, true)
    if not bHit and aim.Z > -0.8 then
        -- A level swing can pass above the ground. Try the downward stroke within the same reach.
        local forward = UGCMathUtility.GetForwardVector(Rotator.New(0, rotation.Yaw, 0))
        endpoint = Vector.New(origin.X + forward.X * reach * 0.6, origin.Y + forward.Y * reach * 0.6,
            origin.Z - reach * 0.8)
        bHit, hit = UGCSceneQueryUtility.QueryBySphereSingle(
            attacker, origin, endpoint, ESceneQueryType.PlayerHand, radius, ignoredActors, true)
    end
    if not bHit or not hit then return SdfShovelSwing.ReportDig(swing,"sweep_miss") end
    if hit.bStartPenetrating then return SdfShovelSwing.ReportDig(swing,"sweep_start_penetrating") end
    if not hit.bBlockingHit then return SdfShovelSwing.ReportDig(swing,"sweep_not_blocking") end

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

    local bAccepted, result = Runtime.TryShovelDig(attacker,shovel,hitActor,hit.ImpactPoint,hit.ImpactNormal,swing)
    SdfShovelSwing.ReportDig(swing,result or (bAccepted and "accepted" or "rejected"),hitActor)
end

return SdfShovelSwing
