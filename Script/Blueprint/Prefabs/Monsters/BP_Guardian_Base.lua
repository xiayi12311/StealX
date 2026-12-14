---@class BP_Guardian_Base_C:BP_GenericMonster_Base_C
---@field SleepParticleSystem UParticleSystemComponent
--Edit Below--
-- 区域门卫：由区域推目标，自己只认黑板（追击/回位/移动由行为树负责）
-- 框架不会自动继承父类 Lua 方法，必须显式 require + 元表
local Base = require("Script.Blueprint.Prefabs.Monsters.BP_GenericMonster_Base")
local Rope = UGCGameSystem.UGCRequire("Script.Common.SdfRope")
local BP_Guardian_Base = setmetatable({}, { __index = Base })
BP_Guardian_Base.__index = BP_Guardian_Base

-- 黑板键名（与 BB_GuardianBase 一致）
BP_Guardian_Base.BlackboardTargetKey = "Target"

-- 返程绳黑板键（需在 BB_GuardianBase 里建同名字段）
BP_Guardian_Base.BlackboardRopeKey = "RopeLocation"
BP_Guardian_Base.BlackboardRisingKey = "bRopeRising"
BP_Guardian_Base.RopeSearchRadius = 200
-- 爬绳时找绳的扩大范围：怪物可能在洞里离绳较远处追击，200cm 内没有绳时用这个范围。
BP_Guardian_Base.RopeChaseSearchRadius = 2000
-- 沿绳下降时停在洞底地面上方的高度余量（胶囊底离地面的距离）。
BP_Guardian_Base.ropeDescendExtraZ = 50
-- 下降前向下探测地面的参数：最多探到绳底以下这么多。
BP_Guardian_Base.ropeFloorProbeRange = 500
-- 探测不到地面而取消下降后，隔这么久才再尝试，避免每轮扫描反复重试。
BP_Guardian_Base.ropeDescendRetryCooldown = 10
-- 回位时找绳的范围：落点可能离绳有一段距离。
BP_Guardian_Base.RopeReturnSearchRadius = 2000
-- 自身比绳顶低这么多才算在洞里。
BP_Guardian_Base.RopeClimbDepth = 100
BP_Guardian_Base.ropeRiseSpeed = 300
-- 下降速度与上升一致。
BP_Guardian_Base.ropeDescendSpeed = 300
-- 落点额外抬高，避免胶囊卡进地形。
BP_Guardian_Base.ropeLandingExtraZ = 50
local ropeScanInterval = 0.2
-- 复制串：token,方向(1 上升 / -1 下降 / 0 无),startZ,targetZ,started(服务端世界时间),x,y
BP_Guardian_Base.RopeClimbData = ""

-- 回位点：服务端记初始位置并写进黑板 HomeLocation，行为树「回位待机」据此移动
BP_Guardian_Base.EnableBlackboardHome = true
BP_Guardian_Base.BlackboardHomeKey = "HomeLocation"

-- 回位开关：无目标且偏离初始点时置 true，行为树「回位待机」的条件读它
BP_Guardian_Base.BlackboardReturnHomeKey = "bReturnHome"
BP_Guardian_Base.ReturnHomeRadius = 50
-- 回位最长耗时：超时后恢复接受目标，避免走不到初始点时一直卡在回位。
BP_Guardian_Base.ReturnHomeTimeout = 30
-- 走到绳旁并下降到洞底的最长耗时：超时放弃回位，避免卡住。
BP_Guardian_Base.ReturnPhaseTimeout = 60

-- 调试打印开关
BP_Guardian_Base.DebugPrint = true

local function GuardianLog(Text)
    if BP_Guardian_Base.DebugPrint then
        ugcprint("[Guardian] " .. tostring(Text))
    end
end

local function RopeLog(Text)
    if BP_Guardian_Base.DebugPrint then
        ugcprint("[GuardianRope] " .. tostring(Text))
    end
end

function BP_Guardian_Base:ReceiveBeginPlay()
    BP_Guardian_Base.SuperClass.ReceiveBeginPlay(self)
    self:RefreshSpecialVolumeIgnore()

    if UGCGameSystem.IsServer() then
        self.SdfRopeTimer, self.SdfRopeTimerDelegate = UGCGameSystem.SetTimer(self, function()
            self:UpdateSdfRopeScan()
        end, ropeScanInterval, true)

        self.HomeLocation = UGCActorComponentUtility.GetActorLocation(self)

        local LocText = "nil"
        if self.HomeLocation ~= nil then
            LocText = string.format("(%.0f, %.0f, %.0f)",
                self.HomeLocation.X or 0, self.HomeLocation.Y or 0, self.HomeLocation.Z or 0)
        end
        GuardianLog("初始点记录 " .. LocText)

        self:WriteBlackboardHome()
    elseif self.RopeClimbData ~= "" then
        self:OnRep_RopeClimbData()
    end
end

-- 取行为树黑板（仅服务端），带缓存
function BP_Guardian_Base:GetBlackboard()
    local Cached = self.CachedBlackboard
    if Cached ~= nil and UGCObjectUtility.IsObjectValid(Cached) then
        return Cached
    end

    local Blackboard = UGCGenericCharacterSystem.GetBlackboard(self)
    if Blackboard == nil or not UGCObjectUtility.IsObjectValid(Blackboard) then
        return nil
    end

    self.CachedBlackboard = Blackboard
    return Blackboard
end

-- 把初始点写进黑板（EnableBlackboardHome 打开时才生效）
function BP_Guardian_Base:WriteBlackboardHome()
    if not BP_Guardian_Base.EnableBlackboardHome then
        return
    end
    if self.bHomeWritten or self.HomeLocation == nil then
        return
    end

    local Blackboard = self:GetBlackboard()
    if Blackboard == nil then
        return
    end

    Blackboard:SetValueAsVector(BP_Guardian_Base.BlackboardHomeKey, self.HomeLocation)
    self.bHomeWritten = true
end

-- 仅服务端：按"无目标且偏离初始点"开关回位标志；上升中与有目标时让给绳索/追击分支。
function BP_Guardian_Base:UpdateReturnHomeFlag()
    local Blackboard = self:GetBlackboard()
    if Blackboard == nil or self.HomeLocation == nil then
        return
    end

    local bNeed = false
    if self.SdfReturnRope or self.SdfRopeDescend then
        bNeed = true -- 回位绳阶段仍算回位中，不能让「待机脱战」提前脱战
    elseif not self.SdfRopeRise then
        local Target = Blackboard:GetValueAsObject(BP_Guardian_Base.BlackboardTargetKey)
        if not UGCObjectUtility.IsObjectValid(Target) then
            local Delta = UGCMathUtility.SubtractVector(self:K2_GetActorLocation(), self.HomeLocation)
            local Dist = Delta ~= nil and UGCMathUtility.VSize(Delta) or 0
            bNeed = Dist > (tonumber(BP_Guardian_Base.ReturnHomeRadius) or 50)
        end
    end

    -- 只在变化时写黑板
    if bNeed ~= self.bReturnHomeFlag then
        self.bReturnHomeFlag = bNeed
        Blackboard:SetValueAsBool(BP_Guardian_Base.BlackboardReturnHomeKey, bNeed)
    end
end

-- 写黑板 Target，行为树据此切"追击"分支
function BP_Guardian_Base:SetChaseTarget(Pawn)
    if not UGCGameSystem.IsServer() then
        return false
    end
    if self:IsSdfRopeDead() then
        return false
    end

    -- 回位期间不接目标，回到初始点后才恢复追击。
    if self.bReturningHome then
        return false
    end

    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return false
    end

    local Blackboard = self:GetBlackboard()
    if Blackboard == nil then
        -- 区域会每 0.2s 重试，只打一条避免刷屏
        if not self.bLoggedNoBlackboard then
            self.bLoggedNoBlackboard = true
            GuardianLog("黑板为空，写 Target 失败（行为树可能未挂黑板）")
        end
        return false
    end

    Blackboard:SetValueAsObject(BP_Guardian_Base.BlackboardTargetKey, Pawn)

    -- 目标统一用 PlayerKey 比较（Actor userdata 跨回调不可靠）
    local previousKey = self.ChaseTargetKey or 0
    self.ChaseTargetKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)) or 0
    if previousKey ~= self.ChaseTargetKey then self:NotifyGuardianChaseTarget(previousKey, false) end
    self:NotifyGuardianChaseTarget(self.ChaseTargetKey, true)
    GuardianLog("目标设置 Key=" .. tostring(self.ChaseTargetKey))

    return true
end

-- 仅供守卫目标切换使用。每个玩家汇总追击自己的守卫。
function BP_Guardian_Base:NotifyGuardianChaseTarget(playerKey, bChasing)
    if not UGCGameSystem.IsServer() then return end
    if not playerKey or playerKey <= 0 then return end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerKey(playerKey)
    if UE.IsValid(controller) and controller.SetGuardianChaseTarget then
        controller:SetGuardianChaseTarget(self, bChasing)
    end
end

function BP_Guardian_Base:ClearChaseTarget()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Blackboard = self:GetBlackboard()
    if Blackboard ~= nil then
        Blackboard:SetValueAsObject(BP_Guardian_Base.BlackboardTargetKey, nil)
    end

    self:NotifyGuardianChaseTarget(self.ChaseTargetKey, false)
    self.ChaseTargetKey = 0
    GuardianLog("目标清空")
    if not self:IsSdfRopeDead() then
        self:UpdateReturnHomeFlag() -- 立刻补写回位标志，避免扫描间隙里被提前脱战
    end
end

-- 当前目标的 PlayerKey（0 = 无目标）
function BP_Guardian_Base:GetChaseTargetKey()
    return tonumber(self.ChaseTargetKey) or 0
end

-- 黑板里的 Target 是否仍有效（玩家死亡/重生换 Pawn 时，区域据此重推）
function BP_Guardian_Base:IsChaseTargetValid()
    if (tonumber(self.ChaseTargetKey) or 0) <= 0 then
        return false
    end

    local Blackboard = self:GetBlackboard()
    if Blackboard == nil then
        return false
    end

    local Target = Blackboard:GetValueAsObject(BP_Guardian_Base.BlackboardTargetKey)
    if Target == nil then
        return false
    end

    return UGCObjectUtility.IsObjectValid(Target)
end

-- 传送回初始点并清目标（调试 / 下期刷新用）
function BP_Guardian_Base:ResetToHome()
    if not UGCGameSystem.IsServer() then
        return
    end

    if self.HomeLocation ~= nil then
        UGCActorComponentUtility.SetActorLocation(self, self.HomeLocation)
    end

    self:ClearChaseTarget()
    GuardianLog("已复位到初始点")
end

-- 胶囊整体在体积薄板下方才算陷入，留 20 容差避免贴着底面被误判。
function BP_Guardian_Base:IsBelowSpecialVolume()
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return false end
    local bottomZ = game:GetSpecialBlockingVolumeBottomZ()
    local capsule = self.CapsuleComponent
    if not bottomZ or not UE.IsValid(capsule) then return false end
    local bottom = self:K2_GetActorLocation().Z - capsule:GetScaledCapsuleHalfHeight()
    return bottom < bottomZ - 20
end

-- 服务端按绳索状态、客户端按位置推导，只在变化时设置。
function BP_Guardian_Base:RefreshSpecialVolumeIgnore()
    local bIgnore = self:IsBelowSpecialVolume()
    if UGCGameSystem.IsServer() then
        bIgnore = bIgnore or self.SdfRopeRise ~= nil or self.SdfRopeDescend ~= nil or self.SdfReturnRope ~= nil
    end
    if self.bSpecialVolumeIgnored == bIgnore then return end
    self.bSpecialVolumeIgnored = bIgnore
    local game = UGCGameSystem.GetGameState()
    local bApplied = UE.IsValid(game) and game:SetPawnIgnoreSpecialVolume(self, bIgnore) or false
    ugcprint('[SpecialVolume] 门卫忽略=' .. tostring(bIgnore) .. ' 已应用=' .. tostring(bApplied))
end

-- 初始点世界坐标
function BP_Guardian_Base:GetHomeLocation()
    return self.HomeLocation
end

-- 仅服务端：回位中到家或超时后，恢复接受区域推来的目标。
function BP_Guardian_Base:UpdateReturningHome()
    if not self.bReturningHome or self.HomeLocation == nil then
        return
    end
    local Now = KismetSystemLibrary.GetGameTimeInSeconds(self)
    -- 走到绳旁与下降阶段单独计时，超时放弃回位。
    if self.SdfReturnRope or self.SdfRopeDescend then
        if Now - (self.ReturnPhaseStarted or Now) < BP_Guardian_Base.ReturnPhaseTimeout then
            return
        end
        self:AbortSdfReturnRope("phase_timeout")
        return
    end
    local Delta = UGCMathUtility.SubtractVector(self:K2_GetActorLocation(), self.HomeLocation)
    local Dist = Delta ~= nil and UGCMathUtility.VSize(Delta) or 0
    local Elapsed = Now - (self.ReturnHomeStarted or Now)
    if Dist > BP_Guardian_Base.ReturnHomeRadius and Elapsed < BP_Guardian_Base.ReturnHomeTimeout then
        return
    end
    self.bReturningHome = false
    RopeLog(string.format("回位结束 距离=%.0f 用时=%.1f", Dist, Elapsed))
end

-- 仅服务端：玩家新偷蛋时打断回位并立即追击。
function BP_Guardian_Base:OnEggStolen(Pawn)
    if not UGCGameSystem.IsServer() then return end
    if self:IsSdfRopeDead() then return end
    if self.bReturningHome then
        self:AbortSdfReturnRope("new_egg")
    end
    self:SetChaseTarget(Pawn)
end

-- 是否正在回位（区域据此决定要不要重推目标）
function BP_Guardian_Base:IsReturningHome()
    return self.bReturningHome == true
end

-- 仅服务端：没有持蛋目标需要回位、且身在地表时，锁定最近的绳准备下降。
function BP_Guardian_Base:BeginSdfReturnRope()
    local now = KismetSystemLibrary.GetGameTimeInSeconds(self)
    if now < (self.SdfRopeDescendBlockedUntil or 0) then return false end
    local rope = Rope.FindNearest(self, BP_Guardian_Base.RopeReturnSearchRadius)
    local info = UE.IsValid(rope) and rope.SdfRopeInfo
    if not info then return false end
    if self:K2_GetActorLocation().Z < info.top - BP_Guardian_Base.RopeClimbDepth then return false end
    self:ClearChaseTarget()
    self.bReturningHome = true
    self.ReturnPhaseStarted = KismetSystemLibrary.GetGameTimeInSeconds(self)
    self.ReturnHomeStarted = nil
    self.SdfReturnRope = { rope = rope, serial = info.serial }
    RopeLog(string.format("开始回位：沿绳下降 serial=%s", tostring(info.serial)))
    return true
end

-- 仅服务端：回位时先走到绳旁并沿绳下降到洞底，再交给回位分支。
function BP_Guardian_Base:UpdateSdfReturnRope()
    local returnRope = self.SdfReturnRope
    local rope = returnRope.rope
    local info = UE.IsValid(rope) and rope.SdfRopeInfo
    if not info or info.serial ~= returnRope.serial or self:IsSdfRopeDead() then
        self:AbortSdfReturnRope("interrupted")
        return
    end
    -- 下降中由位移定时器驱动。
    if self.SdfRopeDescend then return end
    -- 已经掉回洞里：不用再下降，直接走回初始点。
    if self:K2_GetActorLocation().Z < info.top - BP_Guardian_Base.RopeClimbDepth then
        self.SdfReturnRope = nil
        self.ReturnHomeStarted = KismetSystemLibrary.GetGameTimeInSeconds(self)
        self:WriteSdfRopeBlackboard(nil)
        RopeLog("回位：已在洞里，直接走回初始点")
        return
    end
    -- 地表上垂直判定不适用，只比水平距离。
    local location, ropeLocation = self:K2_GetActorLocation(), rope:K2_GetActorLocation()
    local distance = (location.X - ropeLocation.X)^2 + (location.Y - ropeLocation.Y)^2
    if distance <= info.radius^2 then
        self:BeginSdfRopeDescend(rope, info)
    else
        self:WriteSdfRopeBlackboard(rope)
    end
end

-- 仅服务端：从 fromZ 向下做射线查询，返回命中的地面高度；查不到返回 nil。
function BP_Guardian_Base:FindSdfRopeFloorZ(terrain, x, y, fromZ, toZ)
    if not UE.IsValid(terrain) or toZ >= fromZ then return nil end
    -- 体积只挡移动不挡查询，必须排除；PlayerPawn 通道打不到体素地面，改用落点查找同款通道。
    local ignored = {self}
    local game = UGCGameSystem.GetGameState()
    local volume = UE.IsValid(game) and game:GetSpecialBlockingVolume() or nil
    if volume then ignored[#ignored+1] = volume end
    local bHit, hit = UGCSceneQueryUtility.QueryByLineSingle(terrain,Vector.New(x,y,fromZ),Vector.New(x,y,toZ),
        ESceneQueryType.TraceTeleport,ignored,true)
    if bHit and hit and hit.bBlockingHit then return hit.ImpactPoint.Z end
    return nil
end

-- 仅服务端：进入下降状态，位移由 Tick 驱动。
function BP_Guardian_Base:BeginSdfRopeDescend(rope, info)
    local movement = self.CharacterMovement
    if UE.IsValid(movement) then movement:StopMovementImmediately() end
    local capsule = self.CapsuleComponent
    local halfHeight = UE.IsValid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
    -- 门卫可能停在洞口边缘：探测与下降都在绳的正上方进行，探到的地面必须在洞里。
    local ropeLocation = rope:K2_GetActorLocation()
    local location = Vector.New(ropeLocation.X, ropeLocation.Y, self:K2_GetActorLocation().Z)
    local toZ = info.minimum - BP_Guardian_Base.ropeFloorProbeRange
    local floorZ = self:FindSdfRopeFloorZ(rope.SdfRopeTerrain, location.X, location.Y, location.Z, toZ)
    if not floorZ or floorZ > info.top - BP_Guardian_Base.RopeClimbDepth then
        RopeLog(string.format("下降取消：绳下探测不到洞底地面 result=no_floor x=%.0f y=%.0f fromZ=%.0f toZ=%.0f floorZ=%s",
            location.X, location.Y, location.Z, toZ, tostring(floorZ)))
        self.SdfRopeDescendBlockedUntil = KismetSystemLibrary.GetGameTimeInSeconds(self)
            + BP_Guardian_Base.ropeDescendRetryCooldown
        self:AbortSdfReturnRope("no_floor")
        return
    end
    self:K2_SetActorLocation(location, false, nil, false)
    local targetZ = math.min(location.Z, floorZ + halfHeight + BP_Guardian_Base.ropeDescendExtraZ)
    self.SdfRopeDescend = {
        rope = rope, serial = info.serial,
        startZ = location.Z,
        targetZ = targetZ,
        started = self:GetRopeClimbTime(),
    }
    local Blackboard = self:GetBlackboard()
    if Blackboard ~= nil then
        Blackboard:ClearValue(BP_Guardian_Base.BlackboardRopeKey)
        Blackboard:SetValueAsBool(BP_Guardian_Base.BlackboardRisingKey, true)
    end
    self:SyncRopeClimbData(-1, location.Z, targetZ, location.X, location.Y)
    RopeLog(string.format("开始下降 serial=%s targetZ=%.0f floorZ=%.0f minimum=%.0f",
        tostring(info.serial), targetZ, floorZ, info.minimum))
end

-- 双端：按固定速度竖直下降；服务端到洞底后交给移动组件落地并走回初始点，客户端只停本地驱动。
function BP_Guardian_Base:UpdateSdfRopeDescend()
    local descend = self.SdfRopeDescend
    if not descend then return end
    local elapsed = self:GetRopeClimbTime() - descend.started
    local location = self:K2_GetActorLocation()
    local z = math.max(descend.startZ - BP_Guardian_Base.ropeDescendSpeed * elapsed, descend.targetZ)
    self:K2_SetActorLocation(Vector.New(location.X, location.Y, z), false, nil, false)
    if z > descend.targetZ then return end
    self:ClearSdfRopeDescend()
    if not UGCGameSystem.IsServer() then return end
    self.SdfReturnRope = nil
    self:ResetSdfRopeBlackboard()
    self.ReturnHomeStarted = KismetSystemLibrary.GetGameTimeInSeconds(self)
    RopeLog(string.format("下降完成，开始走回初始点 z=%.0f targetZ=%.0f", z, descend.targetZ))
end

function BP_Guardian_Base:ClearSdfRopeDescend()
    self.SdfRopeDescend = nil
end

-- 仅服务端：绳索失效、死亡或超时，放弃回位并恢复接受目标。
function BP_Guardian_Base:AbortSdfReturnRope(reason)
    self:ClearSdfRopeDescend()
    self:SyncRopeClimbData(0, 0, 0, 0, 0)
    self.SdfReturnRope = nil
    self:ResetSdfRopeBlackboard()
    self.bReturningHome = false
    RopeLog("回位中止 result=" .. tostring(reason))
end

-- 仅服务端：上升中校验绳索，其余时间按条件决定是否去爬绳。
function BP_Guardian_Base:UpdateSdfRopeScan()
    if not UGCGameSystem.IsServer() then return end
    -- 黑板可能晚于 BeginPlay 就绪，补写直到成功一次
    self:RefreshSpecialVolumeIgnore()
    self:UpdateReturningHome()
    self:WriteBlackboardHome()
    self:UpdateReturnHomeFlag()
    local rise = self.SdfRopeRise
    if rise then
        self:CheckSdfRopeRise(rise)
        return
    end
    if self:IsSdfRopeDead() then return end
    -- 回位时先沿绳下降回洞底，期间不再考虑爬绳。
    if self.bReturningHome and self.SdfReturnRope then
        self:UpdateSdfReturnRope()
        return
    end
    -- 没有持蛋目标需要回位、且身在地表：先沿绳下降回洞底。
    if not self.bReturningHome and self.bReturnHomeFlag and self:BeginSdfReturnRope() then
        return
    end
    -- 爬绳：先就近找绳，找不到再扩大范围；只要目标已上绳或已到地表就优先爬绳，不再施放技能。
    local rope = Rope.FindNearest(self, BP_Guardian_Base.RopeSearchRadius)
        or Rope.FindNearest(self, BP_Guardian_Base.RopeChaseSearchRadius)
    local info = UE.IsValid(rope) and rope.SdfRopeInfo
    -- 不满足爬绳条件时清掉绳位置，把行为树让给追击。
    if not info or not self:CanClimbSdfRope(info) then
        self:WriteSdfRopeBlackboard(nil)
        return
    end
    if Rope.DistanceIfReachable(rope, self) then
        self:BeginSdfRopeRise(rope, info)
    else
        self:WriteSdfRopeBlackboard(rope)
    end
end

-- 仅服务端：自己在洞里，且追击目标正在上升或已到地表。
function BP_Guardian_Base:CanClimbSdfRope(info)
    local depth = info.top - BP_Guardian_Base.RopeClimbDepth
    if self:K2_GetActorLocation().Z >= depth then return false end
    local Blackboard = self:GetBlackboard()
    if Blackboard == nil then return false end
    local Target = Blackboard:GetValueAsObject(BP_Guardian_Base.BlackboardTargetKey)
    if not UGCObjectUtility.IsObjectValid(Target) then return false end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(Target)
    if UE.IsValid(controller) and (controller.SdfRopeRise or controller.SdfRopeArrival) then return true end
    return Target:K2_GetActorLocation().Z >= depth
end

-- 仅服务端：把绳位置写进黑板，让行为树把门卫带到绳子旁。
function BP_Guardian_Base:WriteSdfRopeBlackboard(rope)
    if not UGCGameSystem.IsServer() then return end
    local Blackboard = self:GetBlackboard()
    if Blackboard == nil then return end
    if UE.IsValid(rope) then
        -- 目标点取绳的水平位置 + 怪物自身高度：绳顶在地表，洞里的怪物走不到那个高度。
        local ropeLocation = rope:K2_GetActorLocation()
        local selfLocation = self:K2_GetActorLocation()
        Blackboard:SetValueAsVector(BP_Guardian_Base.BlackboardRopeKey,
            Vector.New(ropeLocation.X,ropeLocation.Y,selfLocation.Z))
    else
        Blackboard:ClearValue(BP_Guardian_Base.BlackboardRopeKey)
    end
end

-- 仅服务端：清掉绳索相关黑板键。
function BP_Guardian_Base:ResetSdfRopeBlackboard()
    if not UGCGameSystem.IsServer() then return end
    local Blackboard = self:GetBlackboard()
    if Blackboard == nil then return end
    Blackboard:ClearValue(BP_Guardian_Base.BlackboardRopeKey)
    Blackboard:SetValueAsBool(BP_Guardian_Base.BlackboardRisingKey, false)
end

-- 仅服务端：进入上升状态，位移由 Tick 驱动。
function BP_Guardian_Base:BeginSdfRopeRise(rope, info)
    local movement = self.CharacterMovement
    if UE.IsValid(movement) then movement:StopMovementImmediately() end
    local location = self:K2_GetActorLocation()
    local targetZ = info.top + BP_Guardian_Base.ropeLandingExtraZ
    self.SdfRopeRise = {
        rope = rope, serial = info.serial,
        startZ = location.Z,
        targetZ = targetZ,
        started = self:GetRopeClimbTime(),
    }
    local Blackboard = self:GetBlackboard()
    if Blackboard ~= nil then
        Blackboard:ClearValue(BP_Guardian_Base.BlackboardRopeKey)
        Blackboard:SetValueAsBool(BP_Guardian_Base.BlackboardRisingKey, true)
    end
    self:SyncRopeClimbData(1, location.Z, targetZ, location.X, location.Y)
    RopeLog(string.format("开始上升 serial=%s targetZ=%.0f",
        tostring(info.serial), self.SdfRopeRise.targetZ))
end

-- 双端：按固定速度竖直抬升；服务端到顶后找落点传送，客户端到顶只停本地驱动。
function BP_Guardian_Base:UpdateSdfRopeRise()
    local rise = self.SdfRopeRise
    if not rise then return end
    local elapsed = self:GetRopeClimbTime() - rise.started
    local location = self:K2_GetActorLocation()
    local z = math.min(rise.startZ + BP_Guardian_Base.ropeRiseSpeed * elapsed, rise.targetZ)
    self:K2_SetActorLocation(Vector.New(location.X, location.Y, z), false, nil, false)
    if z < rise.targetZ then return end
    self:ClearSdfRopeRise()
    if UGCGameSystem.IsServer() then self:CompleteSdfRopeRise(rise) end
end

-- 仅服务端：绳索失效或死亡时中止上升。
function BP_Guardian_Base:CheckSdfRopeRise(rise)
    local rope = rise.rope
    if UE.IsValid(rope) and rope.SdfRopeInfo and rope.SdfRopeInfo.serial == rise.serial
        and not self:IsSdfRopeDead() then
        return
    end
    self:ClearSdfRopeRise()
    self:SyncRopeClimbData(0, 0, 0, 0, 0)
    self:ResetSdfRopeBlackboard()
    RopeLog("上升中止 result=interrupted")
end

-- 仅服务端：到顶后找可行走落点并传送，绳索保留到区域刷新。
function BP_Guardian_Base:CompleteSdfRopeRise(rise)
    local landing, reason = Rope.FindLanding(rise.rope, self)
    if landing then
        UGCActorComponentUtility.SetActorLocation(self, Vector.New(landing.X, landing.Y,
            landing.Z + BP_Guardian_Base.ropeLandingExtraZ))
    end
    self:ResetSdfRopeBlackboard()
    -- 落地后不清目标：蛋还在玩家手上就继续追，没有持蛋目标时才由扫描启动回位。
    self:RefreshSpecialVolumeIgnore()
    RopeLog("上升完成 result=" .. (landing and "teleported" or tostring(reason)))
end

function BP_Guardian_Base:ClearSdfRopeRise()
    self.SdfRopeRise = nil
end

function BP_Guardian_Base:IsSdfRopeDead()
    if self.SdfRopeDeadTag == nil then
        self.SdfRopeDeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead")
    end
    local Tag = self.SdfRopeDeadTag
    if Tag == nil or not UGCGameplayTagSystem.IsValidTag(Tag) then return false end
    return UGCPersistEffectSystem.HasDynamicState(self, Tag)
end

function BP_Guardian_Base:ReceiveEndPlay()
    self:NotifyGuardianChaseTarget(self.ChaseTargetKey, false)
    if self.SdfRopeTimer then UGCGameSystem.ClearTimer(self, self.SdfRopeTimer) end
    self.SdfRopeTimer, self.SdfRopeTimerDelegate = nil, nil
    self:ClearSdfRopeRise()
    self:ClearSdfRopeDescend()
    local parent = BP_Guardian_Base.SuperClass
    if parent and parent.ReceiveEndPlay then parent.ReceiveEndPlay(self) end
end

-- 双端：爬升状态有效才允许 Tick 驱动位移；服务端额外校验绳索没换。
function BP_Guardian_Base:CanTickSdfRopeClimb()
    local climb = self.SdfRopeRise or self.SdfRopeDescend
    if not climb or not climb.started then return false end
    if self:IsSdfRopeDead() then return false end
    if not UGCGameSystem.IsServer() then return true end
    local info = UE.IsValid(climb.rope) and climb.rope.SdfRopeInfo
    return info ~= nil and info.serial == climb.serial
end

-- 双端统一按服务端世界时间算进度，否则两端高度各算各的。
function BP_Guardian_Base:GetRopeClimbTime()
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return KismetSystemLibrary.GetGameTimeInSeconds(self) end
    return game:GetServerWorldTimeSeconds()
end

-- 仅服务端：把爬升参数写进复制串，客户端据此在本地重建状态并由 Tick 驱动。
function BP_Guardian_Base:SyncRopeClimbData(dir, startZ, targetZ, x, y)
    self.RopeClimbToken = (self.RopeClimbToken or 0) + 1
    self.RopeClimbData = string.format("%d,%d,%.3f,%.3f,%.3f,%.3f,%.3f",
        self.RopeClimbToken, dir, startZ, targetZ, self:GetRopeClimbTime(), x, y)
    self:ForceNetUpdate()
end

-- 客户端：按复制串重建本地爬升状态，位置与时间都取服务端口径。
function BP_Guardian_Base:OnRep_RopeClimbData()
    if UGCGameSystem.IsServer() then return end
    local data = self.RopeClimbData
    if not data or data == "" then return end
    local parsed = {}
    for value in data:gmatch("[^,]+") do parsed[#parsed+1] = tonumber(value) end
    local _, dir, startZ, targetZ, started, x, y = table.unpack(parsed)
    if not started or not dir then return end
    self:ClearSdfRopeRise()
    self:ClearSdfRopeDescend()
    if dir == 0 then return end
    self:K2_SetActorLocation(Vector.New(x, y, self:K2_GetActorLocation().Z), false, nil, false)
    local climb = { startZ = startZ, targetZ = targetZ, started = started }
    if dir > 0 then self.SdfRopeRise = climb else self.SdfRopeDescend = climb end
end

function BP_Guardian_Base:ReceiveTick(DeltaTime)
    local parent = BP_Guardian_Base.SuperClass
    if parent and parent.ReceiveTick then parent.ReceiveTick(self, DeltaTime) end
    if self:CanTickSdfRopeClimb() then
        if self.SdfRopeRise then self:UpdateSdfRopeRise() else self:UpdateSdfRopeDescend() end
    end
    if not UGCGameSystem.IsServer() then self:RefreshSpecialVolumeIgnore() end
end

function BP_Guardian_Base:GetReplicatedProperties()
    return "RopeClimbData"
end

-- ---受击前置事件
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- function BP_Guardian_Base:PreTakeDamageEvent(Damage, EventInstigator, DamageCauser, DamageContext)
     
-- end

-- ---受击后置事件
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- function BP_Guardian_Base:PostTakeDamageEvent(Damage, EventInstigator, DamageCauser, DamageContext)
    
-- end

-- ---受击前置伤害修改
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- ---@return float 修改后的伤害值
-- function BP_Guardian_Base:PreOverrideDamage(Damage, EventInstigator, DamageCauser, DamageContext)
--     return Damage
-- end

-- ---受击后置伤害修改
-- ---生效范围：服务器
-- ---@param Damage float 伤害值
-- ---@param EventInstigator AController 伤害来源的Controller
-- ---@param DamageCauser AActor 伤害来源
-- ---@param DamageContext FGameMagnitudeContext  伤害上下文
-- ---@return float 修改后的伤害值
-- function BP_Guardian_Base:PostOverrideDamage(Damage, EventInstigator, DamageCauser, DamageContext)
--     return Damage
-- end

---角色死亡事件
---生效范围：服务器&客户端
---@param Damage float 伤害值
---@param EventInstigator AController 伤害来源的Controller
---@param DamageCauser AActor 伤害来源
---@param FDamageEvent DamageEvent 伤害事件
---@param DamageTypeID int32 伤害类型
function BP_Guardian_Base:BPDie(KillingDamage, EventInstigator, DamageCauser, DamageEvent, DamageTypeID)
    if not self:HasAuthority() then return end
    -- 死亡动画仍在播放时，立即取消这只守卫的追击提示。
    self:ClearChaseTarget()
    self.UGCPresetCommonDropItemComponent:StartDrop(self, EventInstigator, {})
end

-- 睡觉特效只在休闲 Idle 播；战斗状态按层计数，统一按当前是否在战斗中判定
function BP_Guardian_Base:RefreshSleepParticle()
    if UGCGameSystem.IsServer() then return end -- 特效开关只在客户端有效
    local Particle = self.SleepParticleSystem
    if not UE.IsValid(Particle) then return end
    local bActive = not self:IsInBattleState()
    if self.bSleepParticleActive == bActive then return end
    self.bSleepParticleActive = bActive
    if bActive then Particle:K2_Activate(true) else Particle:K2_Deactivate() end
    GuardianLog("睡觉特效 " .. (bActive and "开" or "关"))
end

function BP_Guardian_Base:IsInBattleState()
    if self.BattleStateTag == nil then
        self.BattleStateTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Action.Battle")
    end
    local Tag = self.BattleStateTag
    if Tag == nil or not UGCGameplayTagSystem.IsValidTag(Tag) then return false end
    return UGCPersistEffectSystem.HasDynamicState(self, Tag)
end

---状态进入事件
---生效范围：服务器&客户端
---@param DynamicState FGameplayTag 进入的状态
function BP_Guardian_Base:OnEnterTagState_BP(DynamicState)
    self:RefreshSleepParticle()
end

---状态退出事件
---生效范围：服务器&客户端
---@param DynamicState FGameplayTag 退出的状态
function BP_Guardian_Base:OnLeaveTagState_BP(DynamicState)
    self:RefreshSleepParticle()
end

-- ---状态打断事件
-- ---生效范围：服务器&客户端
-- ---@param DynamicState FGameplayTag 打断的状态
-- function BP_Guardian_Base:OnInterruptTagState_BP(DynamicState)
--     local Tag = BlueprintGameplayTagLibrary.GetTagName(DynamicState)
--     ugcprint('OnInterruptTagState_BP' .. Tag)
-- end

-- ---行为树消息
-- ---生效范围：服务器
-- ---@param NotifyMsg string 消息
-- function BP_Guardian_Base:OnBehaviorNotify_BP(NotifyMsg)
--     ugcprint('OnBehaviorNotify_BP: ' .. NotifyMsg)
-- end

-- ---怪物的目标发生变化事件
-- ---生效范围：服务器&客户端
-- ---@param NewTarget AActor 新目标
-- ---@param OldTarget AActor 旧目标
-- function BP_Guardian_Base:OnTargetChange_BP(NewTarget, OldTarget)
    
-- end

return BP_Guardian_Base
