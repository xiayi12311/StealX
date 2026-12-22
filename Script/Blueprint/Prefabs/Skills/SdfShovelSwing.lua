---@class SdfShovelSwing_C:PESkillTemplate_Base_C
--Edit Below--
local SdfShovelSwing = {}

local Runtime = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainRuntime")

local playerCooldown, hitWindow, sampleInterval = 1.2, 0.35, 0.05
local coneCos = math.sqrt(0.5) -- 半角 45 度，距离沿用铲子有效距离。
local swingStates = {"AttackLeft", "AttackRight", "AttackMid"}

function SdfShovelSwing:GroundAttack_Entry()
    -- 首击由引擎直接激活，在进入任一挥击动画前结束被禁止的技能。
    local attacker = self:GetOwnerActor()
    if not UE.IsValid(attacker) or attacker:IsShovelSwingBlocked() then
        self:CancelSkill()
        return
    end
    self:JumpToState(swingStates[math.random(1, #swingStates)])
end

function SdfShovelSwing:OnApply_BP(character)
    local parent = SdfShovelSwing.SuperClass
    if parent and parent.OnApply_BP then parent.OnApply_BP(self, character) end
    if not UGCGameSystem.IsServer() or not UE.IsValid(character) then return end

    self:SyncShovelLevel(character)
end

-- 仅供本技能使用。技能只接收自身支持的等级，挖掘查表始终使用完整的玩家等级。
function SdfShovelSwing:SyncShovelLevel(attacker)
    if not UGCGameSystem.IsServer() then return end
    local level = Runtime.ResolveShovelLevel(attacker)
    local maxLevel = self.MaxSkillLevel
    local abilityLevel = maxLevel and maxLevel > 0 and math.min(level, maxLevel) or level
    if self.SkillLevel ~= abilityLevel then self:SetSkillLevel(abilityLevel) end
    return level
end

function SdfShovelSwing:SdfStartSwing()
    if not UGCGameSystem.IsServer() then return end
    self.SdfSwingShovel, self.SdfSwingStartedAt = nil, nil
    local attacker = self:GetOwnerActor()
    if not UE.IsValid(attacker) then return end
    if attacker:IsShovelSwingBlocked() then return end
    self.SwingInterruptSerial = attacker.ShovelInterruptSerial
    if Runtime.HasMonitoredTerrain() then self.SdfSwingStartedAt = Runtime.TimingNow(attacker) end
    local shovel = UGCWeaponManagerSystem.GetCurrentWeapon(attacker)
    if UE.IsValid(shovel) then
        self:SyncShovelLevel(attacker)
        -- 大厅起手的整次挥击只允许挖掘，走出边界也不补打玩家。
        self.bSwingFromLobby = attacker:HasLobbyProtection()
        self.SdfSwingShovel = UGCObjectUtility.MakeWeakObjectPtr(shovel)
    end
end

-- 仅供本技能记录服务端挥击判定。
function SdfShovelSwing.ReportDig(swing,result,actor,profile)
    if not profile or profile.bHit == false then return end
    local name = UE.IsValid(actor) and UGCObjectUtility.GetObjectName(actor) or "-"
    local phases = profile.values or {}
    ugcprint(string.format("[SdfMelee] swing=%s result=%s hit=%s windup_ms=%.3f sweep_count=%d",
        swing, result, name, phases.windup and phases.windup * 1000 or -1,
        profile.sweepCount or 0))
end

-- 仅供本技能使用。先取目标角色，命中其手持物时也按持有者处理。
function SdfShovelSwing.HitActor(hit)
    local actor = hit.Actor
    if actor then
        local bResolved, object = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr, actor)
        if bResolved then actor = object end
    end
    if not UE.IsValid(actor) and hit.Component then
        local bResolved, component = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr, hit.Component)
        if not bResolved then component = hit.Component end
        if UE.IsValid(component) then actor = UGCObjectUtility.GetObjectOuter(component) end
    end
    return actor
end

-- 仅供本技能使用。把相对坐标投影到半角 45°、半径 reach 的挥击范围内。
-- 沿准星和垂直于准星的两个分量相等时，点正好在锥面上。
function SdfShovelSwing.ProjectSwing(x, y, z, ax, ay, az, reach)
    local along = x*ax + y*ay + z*az
    local lengthSq = x*x + y*y + z*z
    local side = math.sqrt(math.max(0, lengthSq - along*along))
    if along >= side then
        if lengthSq <= reach*reach then return x, y, z end
        local scale = reach / math.sqrt(lengthSq)
        return x*scale, y*scale, z*scale
    end
    if along <= -side then return 0, 0, 0 end
    local edge = math.min((along + side)*0.5, reach*coneCos)
    local scale = edge / side
    local forward = edge - along*scale
    return x*scale + ax*forward, y*scale + ay*forward, z*scale + az*forward
end

-- 仅供本技能使用。射线只打到本次相交的位置，不穿墙，也不要求角色中心可见。
function SdfShovelSwing.CanSeeContact(attacker, target, origin, point, ignored)
    if not UGCGameSystem.IsServer() then return false end
    -- 仅把会阻挡角色的实体当作遮挡，展台和领地的重叠盒不截断射线。
    local hit = UGCObjectUtility.NewStruct("HitResult")
    if not UGCSceneQueryUtility.QueryByLineWithChannel(hit, attacker, origin, point, ignored,
        ECollisionChannel.ECC_Pawn) then return true end
    if hit.bStartPenetrating then return false end
    local obstacle = SdfShovelSwing.HitActor(hit)
    return obstacle == target or (UE.IsValid(obstacle) and obstacle:GetAttachParentActor() == target)
end

-- 仅供本技能使用。胶囊是沿中轴线段扫过的球，轴上任一点到挥击范围的距离不超过半径即相交。
function SdfShovelSwing.HitsCapsule(attacker, target, origin, aim, reach, ignored, capsule, dx, dy, dz)
    if not UGCGameSystem.IsServer() then return false end
    local radius, extent, ux, uy, uz = 0, 0, 0, 0, 1
    if UE.IsValid(capsule) then
        radius = capsule:GetScaledCapsuleRadius()
        extent = math.max(0, capsule:GetScaledCapsuleHalfHeight() - radius)
        local up = capsule:GetUpVector()
        ux, uy, uz = up.X, up.Y, up.Z
    end
    local ax, ay, az = aim.X, aim.Y, aim.Z
    local limit = reach + radius
    local closest = math.max(-extent, math.min(extent, -(dx*ux + dy*uy + dz*uz)))
    local cx, cy, cz = dx + closest*ux, dy + closest*uy, dz + closest*uz
    if cx*cx + cy*cy + cz*cz > limit*limit then return false end

    local function check(offset)
        local x, y, z = dx + offset*ux, dy + offset*uy, dz + offset*uz
        local px, py, pz = SdfShovelSwing.ProjectSwing(x, y, z, ax, ay, az, reach)
        local rx, ry, rz = x-px, y-py, z-pz
        if rx*rx + ry*ry + rz*rz <= radius*radius and px*px + py*py + pz*pz > 0 then
            return Vector.New(origin.X+px, origin.Y+py, origin.Z+pz)
        end
        return nil, rx*ux + ry*uy + rz*uz
    end

    -- 通常中心或端盖就能命中。斜向擦过柱身时，按距离平方的导数二分找最近点。
    local point, slope = check(0)
    if not point then
        if extent == 0 or slope == 0 then return false end
        local lo, hi = -extent, extent
        local offset = slope > 0 and lo or hi
        for _ = 1, 14 do
            point, slope = check(offset)
            if point then break end
            if slope > 0 then hi = offset elseif slope < 0 then lo = offset else return false end
            if lo == hi then return false end
            offset = (lo + hi)*0.5
        end
    end
    if not point or not target:CanReceiveShovelHit() then return false end
    if SdfShovelSwing.CanSeeContact(attacker, target, origin, point, ignored) then return true end
    -- 身体被挡时仍可命中露出的头脚，所有备选点也要通过范围和遮挡检测。
    if extent > 0 then
        for sign = -1, 1, 2 do
            local cap = check(sign*extent)
            if cap and (cap.X ~= point.X or cap.Y ~= point.Y or cap.Z ~= point.Z)
                and SdfShovelSwing.CanSeeContact(attacker, target, origin, cap, ignored) then return true end
        end
    end
    return false
end

-- 仅供本技能使用。保留原有按角色中心距离选择最近玩家的顺序。
function SdfShovelSwing.FindPlayer(attacker, origin, aim, reach, ignored)
    if not UGCGameSystem.IsServer() then return end
    local nearest, best = nil, math.huge
    for _, target in pairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        if target ~= attacker and UE.IsValid(target) and target.ReceiveShovelHit then
            local capsule = target.CapsuleComponent
            local pos = UE.IsValid(capsule) and capsule:K2_GetComponentLocation() or target:K2_GetActorLocation()
            local dx, dy, dz = pos.X-origin.X, pos.Y-origin.Y, pos.Z-origin.Z
            local distance = dx*dx + dy*dy + dz*dz
            if distance <= best and SdfShovelSwing.HitsCapsule(attacker, target, origin, aim, reach,
                ignored, capsule, dx, dy, dz) then
                nearest, best = target, distance
            end
        end
    end
    return nearest
end

-- 仅供本技能使用。攻击冷却归玩家所有，换铲子不会刷新，也不限制挖掘频率。
function SdfShovelSwing.TryHitPlayer(attacker, controller, origin, aim, reach, ignored)
    if not UGCGameSystem.IsServer() then return false end
    local now = UGCGameSystem.GetTimeSeconds(attacker)
    if now < (controller.NextShovelHitAt or 0) then return false end
    local target = SdfShovelSwing.FindPlayer(attacker, origin, aim, reach, ignored)
    if not UE.IsValid(target) or not target:ReceiveShovelHit(attacker) then return false end
    controller.NextShovelHitAt = now + playerCooldown
    if UGCGameSystem.IsDebug() then
        ugcprint(string.format("[OLA] type=event module=Shovel side=server event=hit attacker=%s target=%s",
            UGCGameSystem.GetPlayerKeyByPlayerPawn(attacker), UGCGameSystem.GetPlayerKeyByPlayerPawn(target)))
    end
    return true
end

-- 仅供本技能使用。首帧命中即结束，只有挥空才继续检查前方，不重复挖地。
function SdfShovelSwing:WatchMiss(attacker, controller, weapon, aim, reach)
    if not UGCGameSystem.IsServer() then return end
    local now = UGCGameSystem.GetTimeSeconds(attacker)
    if now < (controller.NextShovelHitAt or 0) then return end
    local deadline = now + hitWindow
    local swing = self.SdfDigSequence
    local interruption = attacker.ShovelInterruptSerial
    local timer
    timer = UGCTimerUtility.CreateLuaTimer(sampleInterval, function()
        local bActive = UE.IsValid(attacker) and UE.IsValid(controller) and UE.IsValid(self)
            and self.SdfDigSequence == swing and self.SdfSwingShovel == nil
            and attacker.ShovelInterruptSerial == interruption and not attacker:IsShovelSwingBlocked()
            and self:IsActivating()
            and self:GetOwnerActor() == attacker and UGCGameSystem.GetPlayerPawnByPlayerController(controller) == attacker
            and not controller:IsGameplayPawnDead(attacker) and UGCGameSystem.GetTimeSeconds(attacker) <= deadline
        local shovel = bActive and UGCObjectUtility.GetObjectFromWeakObjectPtr(weapon)
        local origin = bActive and attacker:K2_GetActorLocation()
        if not bActive or not UE.IsValid(shovel) or UGCWeaponManagerSystem.GetCurrentWeapon(attacker) ~= shovel
            or attacker:HasLobbyProtection(origin)
            or SdfShovelSwing.TryHitPlayer(attacker, controller, origin, aim,
                reach, SdfShovelSwing.IgnoredActors(attacker, shovel)) then
            UGCTimerUtility.RemoveLuaTimer(timer)
        end
    end, true, nil, sampleInterval, false, false)
end

-- 仅供本技能使用。移动阻挡体不参与玩家视线和挖掘查询。
function SdfShovelSwing.IgnoredActors(attacker, shovel)
    local ignored = {attacker, shovel}
    local gameState = UGCGameSystem.GetGameState()
    local volume = UE.IsValid(gameState) and gameState:GetSpecialBlockingVolume() or nil
    if volume then ignored[#ignored+1] = volume end
    return ignored
end

function SdfShovelSwing:SdfDigImpact()
    if not UGCGameSystem.IsServer() then return end
    local shovelReference, swingStartedAt = self.SdfSwingShovel, self.SdfSwingStartedAt
    self.SdfSwingShovel, self.SdfSwingStartedAt = nil, nil
    local attacker = self:GetOwnerActor()
    if not UE.IsValid(attacker) then return end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(attacker)
    if not UE.IsValid(controller) or UGCGameSystem.GetPlayerPawnByPlayerController(controller) ~= attacker
        or controller:IsGameplayPawnDead(attacker)
        or attacker:IsShovelSwingBlocked() or self.SwingInterruptSerial ~= attacker.ShovelInterruptSerial then return end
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
    local ignoredActors = SdfShovelSwing.IgnoredActors(attacker, shovel)
    local bAllowPvp = not self.bSwingFromLobby and not attacker:HasLobbyProtection(origin)
    if bAllowPvp and SdfShovelSwing.TryHitPlayer(attacker, controller, origin, aim, reach, ignoredActors) then return end
    local bContact, result, hitActor = self:TryTerrain(attacker, shovel, origin, rotation, aim, reach,
        radius, ignoredActors, swing, profile)
    SdfShovelSwing.ReportDig(swing, result, hitActor, profile)
    if bAllowPvp and not bContact then self:WatchMiss(attacker, controller, shovelReference, aim, reach) end
end

-- 仅供本技能使用。向下补扫只参与挖掘，不能从玩家背后补一次攻击。
function SdfShovelSwing:TryTerrain(attacker, shovel, origin, rotation, aim, reach, radius, ignoredActors, swing, profile)
    if not UGCGameSystem.IsServer() then return false end
    local endpoint = Vector.New(origin.X + aim.X * reach, origin.Y + aim.Y * reach, origin.Z + aim.Z * reach)
    local bHit, hit = UGCSceneQueryUtility.QueryBySphereSingle(
        attacker, origin, endpoint, ESceneQueryType.PlayerHand, radius, ignoredActors, true)
    if profile then
        profile.sweepCount = 1
    end
    if not bHit and aim.Z > -0.8 then
        -- A level swing can pass above the ground. Try the downward stroke within the same reach.
        local forward = UGCMathUtility.GetForwardVector(Rotator.New(0, rotation.Yaw, 0))
        endpoint = Vector.New(origin.X + forward.X * reach * 0.6, origin.Y + forward.Y * reach * 0.6,
            origin.Z - reach * 0.8)
        bHit, hit = UGCSceneQueryUtility.QueryBySphereSingle(
            attacker, origin, endpoint, ESceneQueryType.PlayerHand, radius, ignoredActors, true)
        if profile then
            profile.sweepCount = 2
        end
    end
    if not bHit or not hit then return false, "sweep_miss" end
    if hit.bStartPenetrating then return false, "sweep_start_penetrating" end
    if not hit.bBlockingHit then return false, "sweep_not_blocking" end
    local hitActor = SdfShovelSwing.HitActor(hit)
    local level = self:SyncShovelLevel(attacker)
    local bAccepted, result = Runtime.TryShovelDig(
        attacker, shovel, hitActor, hit, swing, level, profile)
    local bContact = bAccepted or (result ~= "hit_other_actor" and result ~= "invalid_hit_actor")
    return bContact, result or (bAccepted and "accepted" or "rejected"), hitActor
end

return SdfShovelSwing
