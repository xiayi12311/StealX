---@class BP_Guardian_Base_C:BP_GenericMonster_Base_C
---@field SleepParticleSystem UParticleSystemComponent
--Edit Below--
-- 区域门卫：由区域推目标，自己只认黑板（追击/回位/移动由行为树负责）
-- 框架不会自动继承父类 Lua 方法，必须显式 require + 元表
local Base = require("Script.Blueprint.Prefabs.Monsters.BP_GenericMonster_Base")
UGCGameSystem.UGCRequire("Script.GameAttribute.game_attribute_type")
local SpeedAttribute = UGCNativeGameAttributeType.Character_UGCGeneralMoveSpeedScale
local BaseAcceleration = 8192
local Landing = UGCGameSystem.UGCRequire("Script.Common.Rope.RopeLanding")
local Rope = UGCGameSystem.UGCRequire("Script.Common.Rope.SdfRope")
local BP_Guardian_Base = setmetatable({}, { __index = Base })
BP_Guardian_Base.__index = BP_Guardian_Base

-- 黑板键名（与 BB_GuardianBase 一致）
BP_Guardian_Base.BlackboardTargetKey = "Target"
BP_Guardian_Base.BlackboardAttackRangeKey = "AttackRangeCm"
BP_Guardian_Base.BlackboardSpeedKey = "BaseMoveSpeed"

-- 返程绳黑板键（需在 BB_GuardianBase 里建同名字段）
BP_Guardian_Base.BlackboardRopeKey = "RopeLocation"
BP_Guardian_Base.BlackboardRisingKey = "bRopeRising"
BP_Guardian_Base.RopeSearchRadius = 200
-- 爬绳时找绳的扩大范围：怪物可能在洞里离绳较远处追击，与近处范围合并后只搜索一次。
BP_Guardian_Base.RopeChaseSearchRadius = 2000
-- 下降前向下探测地面的参数：最多探到绳底以下这么多。
BP_Guardian_Base.ropeFloorProbeRange = 500
-- 探测不到地面而取消下降后，隔这么久才再尝试，避免每轮扫描反复重试。
BP_Guardian_Base.ropeDescendRetryCooldown = 10
-- 自身比绳顶低这么多才算在洞里。
BP_Guardian_Base.RopeClimbDepth = 100
-- 仅用于爬升终点，安全落点已包含胶囊站立高度。
local ropeRiseExtraZ = 50
local ropeScanInterval = 0.2
local ropeExitInputSeconds = 1
local pathIdle = EPathFollowingStatus and EPathFollowingStatus.Idle or 0
local ropeAttackSlot = "Skill.Slot.Slot0"
local ropeAttackPause = 2
-- 复制串：token,状态(1 上升 / 2 攻击暂停 / -1 下降 / 0 无),startZ,targetZ,started(服务端世界时间),x,y,实际速度
BP_Guardian_Base.RopeClimbData = ""

-- 回位点：服务端记初始位置并写进黑板 HomeLocation，行为树「回位待机」据此移动
BP_Guardian_Base.EnableBlackboardHome = true
BP_Guardian_Base.BlackboardHomeKey = "HomeLocation"
-- 初始朝向目标点：行为树「待机脱战」的转向节点读它，把朝向拉回开局方向
BP_Guardian_Base.BlackboardHomeLookAtKey = "HomeLookAt"

-- 回位开关：无目标且偏离初始点时置 true，行为树「回位待机」的条件读它
BP_Guardian_Base.BlackboardReturnHomeKey = "bReturnHome"
BP_Guardian_Base.ReturnHomeRadius = 50
-- 到家判定的高度容差：初始点可能比实际地面高一截。
BP_Guardian_Base.ReturnHomeHeightTolerance = 100
-- 回位最长耗时：超时后恢复接受目标，避免走不到初始点时一直卡在回位。
BP_Guardian_Base.ReturnHomeTimeout = 30
-- 初始点记录：等落地后再记，最多等这么久（秒），超时也直接记当前点。
BP_Guardian_Base.HomeRecordTimeout = 5
-- 走到绳旁并掉到洞底的最长耗时：超时放弃回位，避免卡住。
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

function BP_Guardian_Base:SetGuardianSpeedScale(Scale)
    if not UGCGameSystem.IsServer() then return end
    if not self.bGuardianSpeedReady then
        self.PendingGuardianSpeedScale = Scale
        return
    end
    UGCAttributeSystem.SetGameAttributeValue(self, SpeedAttribute, Scale)
end

function BP_Guardian_Base:ApplyGuardianSpeed(Ratio)
    if not UGCGameSystem.IsServer() then return end
    local Scale = self.GuardianConfig.GuardianSpeedScale * Ratio
    if Scale == self.ActiveGuardianScale then return end
    self.ActiveGuardianScale = Scale
    self:SetGuardianSpeedScale(Scale)
end

local chaseSampleSeconds = 0.1
local chaseCorrectionSeconds = 1

-- 地面和绳上都按实际路程测速，同帧的技能检查复用采样。
local function SampleChaseSpeed(sample, position, now, normal)
    if now <= sample.lastTime then return false end
    sample.travel = sample.travel + VectorHelper.GetDistance3D(sample.position, position)
    sample.position, sample.lastTime = position, now
    local elapsed = now - sample.started
    if elapsed < chaseSampleSeconds then return false end

    local speed = sample.travel / elapsed
    sample.started, sample.travel = now, 0
    sample.slow = speed < normal and sample.previous ~= nil and sample.previous < normal
    sample.speed = (speed + (sample.previous or speed)) * 0.5
    sample.previous = speed
    return true
end

function BP_Guardian_Base:UpdateChaseSpeed(Pawn)
    if not UGCGameSystem.IsServer() then return end
    local config = self.GuardianConfig
    local position = Pawn:K2_GetActorLocation()
    local distance = VectorHelper.GetDistance3D(self:K2_GetActorLocation(), position)
    local gap = distance - config.GuardianChaseSwitchDistance * 100
    local now = KismetSystemLibrary.GetGameTimeInSeconds(self)
    local sample = self.ChaseSample
    if not sample then
        sample = { position = position, started = now, lastTime = now, travel = 0 }
        self.ChaseSample = sample
    end
    if not sample.normal then
        local board = self:GetBlackboard()
        local base = board and board:GetValueAsFloat(BP_Guardian_Base.BlackboardSpeedKey) or 0
        if base > 0 and config.GuardianSpeedScale > 0 then sample.normal = base * config.GuardianSpeedScale end
    end
    local normal = sample.normal
    local updated = normal and SampleChaseSpeed(sample, position, now, normal)
    -- 首次拉开距离才进极限，回到跟随距离后需确认玩家减速才退出。
    local extreme = gap > 0 or (self.bExtremeChase == true and normal ~= nil and not sample.slow)
    -- 间距快速缩小时先制动，确认减速前仍禁止起手。
    local brake = extreme and normal and gap < -normal * chaseSampleSeconds
        and sample.speed and distance < sample.speed * chaseSampleSeconds * 2
    if brake and not sample.braking then
        sample.braking = true
        self:ApplyGuardianSpeed(math.min(1, distance / (normal * chaseSampleSeconds * 2)))
    elseif not brake and (updated or extreme ~= self.bExtremeChase or sample.braking) then
        sample.braking = nil
        self.bExtremeChase = extreme
        local ratio = 1
        if extreme then
            ratio = config.GuardianExtremeSpeedRatio
            if sample.speed and not sample.slow and (sample.speed >= normal or gap <= 0) then
                local target = math.max(normal, sample.speed)
                local limit = target + normal * (ratio - 1)
                local speed = math.min(limit, math.max(0, target + gap / chaseCorrectionSeconds))
                -- 按厘米每秒取整，避免浮点尾差反复触发绳速同步。
                ratio = math.floor(speed + 0.5) / normal
            end
        end
        self:ApplyGuardianSpeed(ratio)
    end
    return distance
end

function BP_Guardian_Base:CanGuardianAttack()
    if not UGCGameSystem.IsServer() then return false end
    local Pawn = self.GuardianPawn
    if not UE.IsValid(Pawn) or not self.ActiveTask or not UE.IsValid(self.ActiveTask.Item) then return false end
    if not self.ActiveTask.Item:IsHeldByKey(self:GetChaseTargetKey()) then return false end
    self:UpdateChaseSpeed(Pawn)
    return not self.bExtremeChase
end

-- 临时复用回位分支，真实出生点与朝向始终保留。
function BP_Guardian_Base:SetRecoveryLocation(Location)
    if not UGCGameSystem.IsServer() then return end
    if not Location and not self.RecoveryLocation then return end
    self.RecoveryLocation = Location
    if not Location then self.RecoveryTask = nil end
    self.bHomeWritten = false
    self.bReturnHomeGiveUp = false
    self:WriteBlackboardHome()
    local Controller = self:GetController()
    if UE.IsValid(Controller) then Controller:StopMovement() end
    self:UpdateReturnHomeFlag()
end

function BP_Guardian_Base:CancelGuardianWork()
    if not UGCGameSystem.IsServer() then return end
    if not self.ActiveTask then return end
    if self.CarryingTreasure and UE.IsValid(self.ActiveTask.Item) then
        self.ActiveTask.Item:ReleaseFromGuardian(self:K2_GetActorLocation())
    end
    self.ActiveTask, self.WakeAt, self.GuardianPawn, self.CarryingTreasure = nil, nil, nil, nil
    self:SetRecoveryLocation(nil)
    if self:GetChaseTargetKey() > 0 then self:ClearChaseTarget() end
    self:ApplyGuardianSpeed(self.GuardianConfig.GuardianReturnSpeedRatio)
end

function BP_Guardian_Base:SetGuardianTask(Task)
    if not UGCGameSystem.IsServer() then return end
    if not Task then
        self:CancelGuardianWork()
        return
    end
    if self:IsSdfRopeDead() then return end
    if self.CarryingTreasure and Task ~= self.ActiveTask then
        if UE.IsValid(self.ActiveTask.Item) then return end
        self.CarryingTreasure = nil
    end
    if not self.ActiveTask and not self:IsInBattleState() and not self.bReturnHomeFlag and not self.bReturningHome then
        self.WakeAt = KismetSystemLibrary.GetGameTimeInSeconds(self) + self.GuardianConfig.GuardianWakeDelay
    end
    self.ActiveTask = Task
    if self.WakeAt or self.SdfRopeFall then return end
    local Item = Task.Item
    if Task.Recover then
        if self.RecoveryLocation and self.RecoveryTask == Task then return end
        self.GuardianPawn = nil
        self.RecoveryTask = Task
        self:ApplyGuardianSpeed(self.GuardianConfig.GuardianPickupSpeedRatio)
        self:SetRecoveryLocation(Item:K2_GetActorLocation())
        if self:GetChaseTargetKey() > 0 then self:ClearChaseTarget() end
        return
    end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(Item.HolderKey)
    if not UE.IsValid(Pawn) then return end
    if self:GetChaseTargetKey() == Item.HolderKey and self:IsChaseTargetValid() then return end
    if self.bReturningHome then self:AbortSdfReturnRope("new_original_treasure") end
    self:SetRecoveryLocation(nil)
    self.ChaseSample, self.bExtremeChase = nil, nil
    self:UpdateChaseSpeed(Pawn)
    if self:SetChaseTarget(Pawn) then self.GuardianPawn = Pawn end
end

-- 仅在出绳后等待首次寻路请求的间隙补输入，寻路接管后不再重启。
local function UpdateRopeExitInput(self, pawn, distance)
    local controller = self:GetController()
    local board = self:GetBlackboard()
    if self:GetRopeClimbTime() >= self.RopeExitInputUntil or self.SdfRopeRise or self.SdfRopeFall
        or self.bReturningHome or self.RecoveryLocation or not board or not UE.IsValid(controller)
        or controller:GetMoveStatus() ~= pathIdle
        or distance <= board:GetValueAsFloat(BP_Guardian_Base.BlackboardAttackRangeKey) then
        self.RopeExitInputUntil = nil
        return
    end
    local origin, target = self:K2_GetActorLocation(), pawn:K2_GetActorLocation()
    local dx, dy = target.X - origin.X, target.Y - origin.Y
    local horizontal = math.sqrt(dx*dx + dy*dy)
    if horizontal == 0 then
        self.RopeExitInputUntil = nil
        return
    end
    self:AddMovementInput(Vector.New(dx / horizontal, dy / horizontal, 0), 1, false)
end

function BP_Guardian_Base:UpdateGuardianTask()
    if not UGCGameSystem.IsServer() then return end
    if self.WakeAt then
        if KismetSystemLibrary.GetGameTimeInSeconds(self) < self.WakeAt then return end
        self.WakeAt = nil
        self.GuardianArea:OnOriginalTreasureHoldCheck()
        return
    end
    if self.SdfRopeFall then return end
    if UE.IsValid(self.GuardianPawn) then
        local distance = self:UpdateChaseSpeed(self.GuardianPawn)
        if self.RopeExitInputUntil then UpdateRopeExitInput(self, self.GuardianPawn, distance) end
        return
    end
    self.RopeExitInputUntil = nil
    if not self.RecoveryLocation or self.SdfRopeRise or self.SdfReturnRope then return end
    local Item = self.ActiveTask.Item
    if not UE.IsValid(Item) or not self:IsAtHome(self.RecoveryLocation) then return end
    if self.CarryingTreasure then
        Item:ReleaseFromGuardian(Item.OriginalTreasureSpawnLocation)
        self.CarryingTreasure = nil
        self.GuardianArea:RemoveGuardianTask(self.ActiveTask)
        self:SetRecoveryLocation(nil)
        self.GuardianArea:OnOriginalTreasureHoldCheck()
    elseif Item:CarryByGuardian(self) then
        self.CarryingTreasure = true
        self:ApplyGuardianSpeed(self.GuardianConfig.GuardianCarrySpeedRatio)
        self:SetRecoveryLocation(Item.OriginalTreasureSpawnLocation)
    end
end

function BP_Guardian_Base:RefreshGuardianAcceleration()
    local Scale = UGCAttributeSystem.GetGameAttributeValue(self, SpeedAttribute)
    if Scale and UGCObjectUtility.IsObjectValid(self.CharacterMovement) then
        self.CharacterMovement.MaxAcceleration = BaseAcceleration * Scale
    end
end

function BP_Guardian_Base:ReceiveBeginPlay()
    BP_Guardian_Base.SuperClass.ReceiveBeginPlay(self)
    self:RefreshSpecialVolumeIgnore()
    self.GuardianSpeedDelegate = UGCAttributeSystem.AddGameAttributeChangedDelegate(self, SpeedAttribute, function()
        self:RefreshGuardianAcceleration()
        self:RefreshRopeSpeed()
    end)
    self:RefreshGuardianAcceleration()

    if UGCGameSystem.IsServer() then
        self.bGuardianSpeedReady = true
        if self.PendingGuardianSpeedScale then
            self:SetGuardianSpeedScale(self.PendingGuardianSpeedScale)
            self.PendingGuardianSpeedScale = nil
        end
        self.SdfRopeTimer, self.SdfRopeTimerDelegate = UGCGameSystem.SetTimer(self, function()
            self:UpdateSdfRopeScan()
        end, ropeScanInterval, true)

        self.HomeRotation = UGCActorComponentUtility.GetActorRotation(self)
        self.bHomeRecorded = false
        self.HomeRecordElapsed = 0
        self:TryRecordHome()

    else
        self.RopeClimbChanged = UGCDelegateUtility.CreateLuaDelegate()
        self.RopeClimbChanged:Add(self.ApplyRopeClimbData, self)
        self:ApplyRopeClimbData(self.RopeClimbData)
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
    self:InitGuardianBlackboard(Blackboard)
    return Blackboard
end

-- 场景实例的行为树参数可能为空，首次取得黑板时从实际子类读取默认值。
function BP_Guardian_Base:InitGuardianBlackboard(board)
    if not UGCGameSystem.IsServer() then return end
    local class = UGCObjectUtility.GetObjectClass(self)
    local defaults = UE.IsValid(class) and UGCObjectUtility.GetClassDefaultObject(class)
    local setting = UE.IsValid(defaults) and UGCGenericCharacterSystem.GetBehaviorTreeSetting(defaults)
    local values = setting and setting.BTReflectProp_Float
    local speedKey = BP_Guardian_Base.BlackboardSpeedKey
    local speed = values and values[speedKey]
    if type(speed) == "number" then
        board:SetValueAsFloat(speedKey, speed)
    end
    local key = BP_Guardian_Base.BlackboardAttackRangeKey
    local range = values and values[key]
    if type(range) == "number" then
        board:SetValueAsFloat(key, range)
    end
    GuardianLog("攻击距离初始化 蓝图=" .. tostring(range) .. " 黑板=" .. tostring(board:GetValueAsFloat(key)))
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

    Blackboard:SetValueAsVector(BP_Guardian_Base.BlackboardHomeKey, self.RecoveryLocation or self.HomeLocation)
    if self.HomeRotation ~= nil then
        local Yaw = math.rad(self.HomeRotation.Yaw or 0)
        -- 目标点取初始点正前方 1000cm，转向节点据此把门卫转回开局朝向
        Blackboard:SetValueAsVector(BP_Guardian_Base.BlackboardHomeLookAtKey, Vector.New(
            self.HomeLocation.X + math.cos(Yaw) * 1000, self.HomeLocation.Y + math.sin(Yaw) * 1000, self.HomeLocation.Z))
    end
    self.bHomeWritten = true
end

-- 仅服务端：落地后记录初始点；摆放高度可能悬空，移动节点够不到目标点会卡到超时。
function BP_Guardian_Base:TryRecordHome()
    if self.bHomeRecorded then return end
    local movement = self.CharacterMovement
    local bFalling = UE.IsValid(movement) and movement:IsFalling()
    if bFalling and self.HomeRecordElapsed < BP_Guardian_Base.HomeRecordTimeout then
        self.HomeRecordElapsed = self.HomeRecordElapsed + ropeScanInterval
        return
    end
    self.HomeLocation = UGCActorComponentUtility.GetActorLocation(self)
    self.bHomeRecorded = true
    GuardianLog(string.format("初始点记录 (%.0f, %.0f, %.0f) Yaw=%s 落地=%s",
        self.HomeLocation.X or 0, self.HomeLocation.Y or 0, self.HomeLocation.Z or 0,
        tostring(self.HomeRotation and self.HomeRotation.Yaw), tostring(not bFalling)))
    self:WriteBlackboardHome()
end

-- 仅服务端：水平距离与高度差分开判，初始点可能比实际地面高一截。
function BP_Guardian_Base:IsAtHome(Destination)
    Destination = Destination or self.HomeLocation
    if Destination == nil then return false end
    local location = self:K2_GetActorLocation()
    local radius = tonumber(BP_Guardian_Base.ReturnHomeRadius) or 50
    local dx, dy = location.X - Destination.X, location.Y - Destination.Y
    if dx * dx + dy * dy > radius * radius then return false end
    local Z = location.Z
    if self.RecoveryLocation and Destination == self.RecoveryLocation and UE.IsValid(self.CapsuleComponent) then
        -- 宝物目标在地面，门卫坐标位于胶囊中心。
        Z = Z - self.CapsuleComponent:GetScaledCapsuleHalfHeight()
    end
    return math.abs(Z - Destination.Z) <= BP_Guardian_Base.ReturnHomeHeightTolerance
end


-- 仅服务端：按"无目标且偏离初始点"开关回位标志；上升中与有目标时让给绳索/追击分支。
function BP_Guardian_Base:UpdateReturnHomeFlag()
    local Blackboard = self:GetBlackboard()
    if Blackboard == nil or self.HomeLocation == nil then
        return
    end

    local bNeed = false
    if self.RecoveryLocation or self.SdfReturnRope or self.SdfRopeFall then
        bNeed = true -- 回位绳阶段仍算回位中，不能让「待机脱战」提前脱战
    elseif not self.SdfRopeRise and not self.bReturnHomeGiveUp then
        local Target = Blackboard:GetValueAsObject(BP_Guardian_Base.BlackboardTargetKey)
        if not UGCObjectUtility.IsObjectValid(Target) then
            bNeed = not self:IsAtHome()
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

    self.RopeExitInputUntil = nil
    Blackboard:SetValueAsObject(BP_Guardian_Base.BlackboardTargetKey, Pawn)
    self.bReturnHomeGiveUp = false -- 重新追击后允许再次回位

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
    self.ChaseSample, self.bExtremeChase = nil, nil
    self.ApproachRope = nil
    self.RopeExitInputUntil = nil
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
end

-- 夜间直接满足行为树待机脱战条件，不走寻路和返程绳分支。
function BP_Guardian_Base:ReturnToSleepAtNight()
    if not UGCGameSystem.IsServer() then return end
    if self:IsSdfRopeDead() or not self.HomeLocation then return end
    self:CancelGuardianWork()
    self:ClearSdfRopeRise()
    self:AbortSdfReturnRope("night")
    local Controller = self:GetController()
    if UE.IsValid(Controller) then Controller:StopMovement() end
    if UE.IsValid(self.CharacterMovement) then self.CharacterMovement:StopMovementImmediately() end
    self.bReturnHomeGiveUp = false
    self:ResetToHome()
    if self.HomeRotation then UGCActorComponentUtility.SetActorRotation(self, self.HomeRotation) end
    self:RefreshSpecialVolumeIgnore()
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
        bIgnore = bIgnore or self.SdfRopeRise ~= nil or self.SdfRopeFall ~= nil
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
    -- 走到绳旁与下落阶段单独计时，超时放弃回位。
    if self.SdfReturnRope or self.SdfRopeFall then
        if Now - (self.ReturnPhaseStarted or Now) < BP_Guardian_Base.ReturnPhaseTimeout then
            return
        end
        self:AbortSdfReturnRope("phase_timeout")
        return
    end
    local Elapsed = Now - (self.ReturnHomeStarted or Now)
    local bAtHome = self:IsAtHome()
    if not bAtHome and Elapsed < BP_Guardian_Base.ReturnHomeTimeout then
        return
    end
    -- 走不到家也要结束回位：否则黑板 bReturnHome 一直为真，行为树永远停在回位分支不进脱战。
    if not bAtHome then
        self.bReturnHomeGiveUp = true
        RopeLog("回位超时放弃，停在原地脱战")
    end
    self.bReturningHome = false
end

-- 入夜时拾取和送回中的门卫也需重置。
function BP_Guardian_Base:IsReturningHome()
    return self.bReturningHome == true or self.RecoveryLocation ~= nil
end

-- 仅服务端：没有携带原始宝物的目标需要回位、且身在地表时，锁定最近的绳准备下落。
function BP_Guardian_Base:BeginSdfReturnRope()
    local now = KismetSystemLibrary.GetGameTimeInSeconds(self)
    if now < (self.SdfRopeDescendBlockedUntil or 0) then return false end
    local rope = Rope.FindNearestInArea(self, self.GuardianArea)
    local info = UE.IsValid(rope) and rope.SdfRopeInfo
    if not info then return false end
    if self:K2_GetActorLocation().Z < info.top - BP_Guardian_Base.RopeClimbDepth then return false end
    if self.RecoveryLocation and self.RecoveryLocation.Z >= info.top - BP_Guardian_Base.RopeClimbDepth then return false end
    self:ClearChaseTarget()
    self:StartSdfRopeReturnPhase(rope, info)
    return true
end

function BP_Guardian_Base:StartSdfRopeReturnPhase(rope, info)
    if not UGCGameSystem.IsServer() then return end
    self.bReturningHome = true
    self.ReturnPhaseStarted = KismetSystemLibrary.GetGameTimeInSeconds(self)
    self.ReturnHomeStarted = nil
    self.SdfReturnRope = { rope = rope, serial = info.serial }
end

-- 仅服务端：回位时先走到绳旁并掉到洞底，再交给回位分支。
function BP_Guardian_Base:UpdateSdfReturnRope()
    local returnRope = self.SdfReturnRope
    local rope = returnRope.rope
    local info = UE.IsValid(rope) and rope.SdfRopeInfo
    if not info or info.serial ~= returnRope.serial or self:IsSdfRopeDead() then
        self:AbortSdfReturnRope("interrupted")
        return
    end
    -- 下降由 Tick 驱动，扫描只做绳索校验。
    if self.SdfRopeFall then return end
    -- 已经掉回洞里：不用再下降，直接走回初始点。
    if self:K2_GetActorLocation().Z < info.top - BP_Guardian_Base.RopeClimbDepth then
        self.SdfReturnRope = nil
        self.ReturnHomeStarted = KismetSystemLibrary.GetGameTimeInSeconds(self)
        self:WriteSdfRopeBlackboard(nil)
        return
    end
    -- 地表上垂直判定不适用，只比水平距离。
    local location, ropeLocation = self:K2_GetActorLocation(), rope:K2_GetActorLocation()
    local distance = (location.X - ropeLocation.X)^2 + (location.Y - ropeLocation.Y)^2
    if distance <= info.radius^2 then
        self:BeginSdfRopeFall(rope, info)
    else
        self:WriteSdfRopeBlackboard(rope)
    end
end

-- 仅服务端：从 fromZ 向下做射线查询，返回命中的地面高度；查不到返回 nil。
function BP_Guardian_Base:FindSdfRopeFloorZ(terrain, x, y, fromZ, toZ, ignoredPawn)
    if not UGCGameSystem.IsServer() then return nil end
    if not UE.IsValid(terrain) or toZ >= fromZ then return nil end
    -- 斜洞的可破坏地形可能遮住绳子正下方的洞底。
    local ignored = {self, terrain}
    if UE.IsValid(ignoredPawn) then ignored[#ignored+1] = ignoredPawn end
    local game = UGCGameSystem.GetGameState()
    local volume = UE.IsValid(game) and game:GetSpecialBlockingVolume() or nil
    if volume then ignored[#ignored+1] = volume end
    local bHit, hit = UGCSceneQueryUtility.QueryByLineSingle(self,Vector.New(x,y,fromZ),Vector.New(x,y,toZ),
        ESceneQueryType.TraceTeleport,ignored,true)
    if bHit and hit and hit.bBlockingHit then return hit.ImpactPoint.Z end
    return nil
end

function BP_Guardian_Base:BeginSdfRopeFall(rope, info)
    local movement = self.CharacterMovement
    if UE.IsValid(movement) then movement:StopMovementImmediately() end
    local fromZ = self:K2_GetActorLocation().Z
    local toZ = info.minimum - BP_Guardian_Base.ropeFloorProbeRange
    local limitZ = info.top - BP_Guardian_Base.RopeClimbDepth
    local ropeLocation = rope:K2_GetActorLocation()
    local terrain = rope.SdfRopeTerrain
    local floorZ = self:FindSdfRopeFloorZ(terrain, ropeLocation.X, ropeLocation.Y, fromZ, toZ)
    if not floorZ or floorZ > limitZ then
        RopeLog(string.format("下降取消：绳正下方未探到有效洞底 result=no_floor ropeX=%.0f ropeY=%.0f fromZ=%.0f toZ=%.0f limitZ=%.0f",
            ropeLocation.X, ropeLocation.Y, fromZ, toZ, limitZ))
        self.SdfRopeDescendBlockedUntil = KismetSystemLibrary.GetGameTimeInSeconds(self)
            + BP_Guardian_Base.ropeDescendRetryCooldown
        self:AbortSdfReturnRope("no_floor")
        return
    end
    local location = Vector.New(ropeLocation.X, ropeLocation.Y, fromZ)
    local capsule = self.CapsuleComponent
    local halfHeight = UE.IsValid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
    -- 落点留 2.4 余量，避免胶囊底陷进地面。
    local targetZ = math.min(location.Z, floorZ + halfHeight + 2.4)
    self:K2_SetActorLocation(location, false, nil, false)
    self.SdfRopeFall = {
        rope = rope, serial = info.serial,
        startZ = location.Z, targetZ = targetZ,
        x = location.X, y = location.Y,
    }
    local Blackboard = self:GetBlackboard()
    if Blackboard ~= nil then
        Blackboard:ClearValue(BP_Guardian_Base.BlackboardRopeKey)
        Blackboard:SetValueAsBool(BP_Guardian_Base.BlackboardRisingKey, true)
    end
    self:EnterSdfRopeFallMove()
    self:SyncRopeClimbData(-1, self.SdfRopeFall)
    RopeLog(string.format("开始下降 startZ=%.0f targetZ=%.0f floorZ=%.0f x=%.0f y=%.0f",
        location.Z, targetZ, floorZ, location.X, location.Y))
end

-- 双端：下降期间关碰撞并切飞行模式，洞口比胶囊窄也不会被顶回去。
function BP_Guardian_Base:EnterSdfRopeFallMove()
    if self.bSdfRopeFallMove then return end
    self.bSdfRopeFallMove = true
    self:SetActorEnableCollision(false)
    local movement = self.CharacterMovement
    if UE.IsValid(movement) then
        movement:StopMovementImmediately()
        movement:SetMovementMode(EMovementMode.MOVE_Flying, 0)
    end
end

-- 双端：恢复碰撞与行走模式。
function BP_Guardian_Base:ExitSdfRopeFallMove()
    if not self.bSdfRopeFallMove then return end
    self.bSdfRopeFallMove = false
    self:SetActorEnableCollision(true)
    local movement = self.CharacterMovement
    if UE.IsValid(movement) then movement:SetMovementMode(EMovementMode.MOVE_Walking, 0) end
end

-- 双端：按速度竖直下降，位置直接写入，不受洞口尺寸限制。
function BP_Guardian_Base:UpdateSdfRopeFall()
    local fall = self.SdfRopeFall
    if not fall then return end
    local elapsed = math.max(self:GetRopeClimbTime() - fall.started, 0)
    local z = math.max(fall.startZ - fall.speed * elapsed, fall.targetZ)
    self:K2_SetActorLocation(Vector.New(fall.x, fall.y, z), false, nil, false)
    if z > fall.targetZ then return end
    self:FinishSdfRopeFall()
end

-- 双端：下降结束，恢复碰撞与行走；服务端交回回位分支。
function BP_Guardian_Base:FinishSdfRopeFall()
    self:ClearSdfRopeFall()
    self:ExitSdfRopeFallMove()
    if not UGCGameSystem.IsServer() then return end
    self:SyncRopeClimbData(0)
    self.SdfReturnRope = nil
    self:ResetSdfRopeBlackboard()
    self.ReturnHomeStarted = KismetSystemLibrary.GetGameTimeInSeconds(self)
    if self.ActiveTask then self.GuardianArea:OnOriginalTreasureHoldCheck() end
    RopeLog(string.format("下降完成 z=%.0f", self:K2_GetActorLocation().Z))
end

function BP_Guardian_Base:ClearSdfRopeFall()
    self.SdfRopeFall = nil
end

-- 仅服务端：绳索失效、死亡或超时，放弃回位并恢复接受目标。
function BP_Guardian_Base:AbortSdfReturnRope(reason)
    self:ClearSdfRopeFall()
    self:ExitSdfRopeFallMove()
    self:SyncRopeClimbData(0)
    self.SdfReturnRope = nil
    self:ResetSdfRopeBlackboard()
    self.bReturningHome = false
    RopeLog("回位中止 result=" .. tostring(reason))
end

-- 仅服务端：上升中校验绳索，其余时间按条件决定是否去爬绳。
function BP_Guardian_Base:UpdateSdfRopeScan()
    if not UGCGameSystem.IsServer() then return end
    self.ApproachRope = nil
    -- 黑板可能晚于 BeginPlay 就绪，补写直到成功一次
    self:RefreshSpecialVolumeIgnore()
    self:TryRecordHome()
    self:UpdateReturningHome()
    self:WriteBlackboardHome()
    self:UpdateReturnHomeFlag()
    local rise = self.SdfRopeRise
    if rise then
        self:CheckSdfRopeRise(rise)
        return
    end
    if self:IsSdfRopeDead() then return end
    -- 回位时先掉回洞底，期间不再考虑爬绳。
    if self.bReturningHome and self.SdfReturnRope then
        self:UpdateSdfReturnRope()
        return
    end
    -- 没有携带原始宝物的目标需要回位、且身在地表：先掉回洞底。
    if not self.bReturningHome and self.bReturnHomeFlag and self:BeginSdfReturnRope() then
        return
    end
    -- 爬绳：一次遍历选出范围内最近的绳；只要目标已上绳或已到地表就优先爬绳。
    local rope = Rope.FindNearestInArea(self, self.GuardianArea,
        math.max(BP_Guardian_Base.RopeSearchRadius, BP_Guardian_Base.RopeChaseSearchRadius))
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
        if UE.IsValid(self.GuardianPawn) then
            self.ApproachRope = { rope = rope, serial = info.serial }
        end
    end
end

-- 两次选绳之间只检查追击选中的绳，进入交互范围再做完整校验。
function BP_Guardian_Base:TryEnterChaseRope()
    if not UGCGameSystem.IsServer() then return end
    local approach = self.ApproachRope
    local rope = approach.rope
    local info = UE.IsValid(rope) and rope.SdfRopeInfo
    if not info or info.serial ~= approach.serial or not UE.IsValid(self.GuardianPawn)
        or self.bReturningHome or self.SdfRopeFall or self.SdfRopeRise then
        self.ApproachRope = nil
        return
    end
    local p, r = self:K2_GetActorLocation(), rope:K2_GetActorLocation()
    if (p.X-r.X)^2 + (p.Y-r.Y)^2 > Rope.GetAttachRadius(info)^2 then return end
    if Rope.DistanceIfReachable(rope, self) and self:CanClimbSdfRope(info) then
        self:BeginSdfRopeRise(rope, info)
    end
end

-- 仅服务端：自己在洞里，且追击目标正在上升或已到地表。
function BP_Guardian_Base:CanClimbSdfRope(info)
    local depth = info.top - BP_Guardian_Base.RopeClimbDepth
    if self:K2_GetActorLocation().Z >= depth then return false end
    if self.RecoveryLocation then return self.RecoveryLocation.Z >= depth end
    local Blackboard = self:GetBlackboard()
    if Blackboard == nil then return false end
    local Target = Blackboard:GetValueAsObject(BP_Guardian_Base.BlackboardTargetKey)
    if not UGCObjectUtility.IsObjectValid(Target) then return false end
    local climbing = Target.YXRopeClimbingComponent
    if UE.IsValid(climbing) and climbing:IsClimbing() then return true end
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
    self.ApproachRope = nil
    local movement = self.CharacterMovement
    if UE.IsValid(movement) then movement:StopMovementImmediately() end
    local location = self:K2_GetActorLocation()
    local targetZ = info.top + ropeRiseExtraZ
    local attackSkill
    for _, skill in pairs(UGCPersistEffectSystem.GetSkillsByClass(self, nil) or {}) do
        if UE.IsValid(skill) and UGCGameplayTagSystem.EqualsTag(skill.PESkillSlot, ropeAttackSlot) then
            attackSkill = skill
            break
        end
    end
    self.SdfRopeRise = {
        rope = rope, serial = info.serial,
        attackSkill = attackSkill, paused = false,
        startZ = location.Z, targetZ = targetZ,
        x = location.X, y = location.Y,
    }
    local Blackboard = self:GetBlackboard()
    if Blackboard ~= nil then
        Blackboard:ClearValue(BP_Guardian_Base.BlackboardRopeKey)
        Blackboard:SetValueAsBool(BP_Guardian_Base.BlackboardRisingKey, true)
    end
    self:SyncRopeClimbData(1, self.SdfRopeRise)
end

function BP_Guardian_Base:TrySdfRopeAttack(rise, location)
    if not UGCGameSystem.IsServer() then return false end
    local skill = rise.attackSkill
    if UE.IsValid(skill) and skill:IsActivating() then return true end
    if rise.paused or not self:CanGuardianAttack() then return false end

    local board = self:GetBlackboard()
    local target = board and board:GetValueAsObject(BP_Guardian_Base.BlackboardTargetKey)
    if not UE.IsValid(target) then return false end
    local distance = VectorHelper.GetDistance3D(location, target:K2_GetActorLocation())
    rise.closest = math.min(rise.closest or distance, distance)
    if distance > board:GetValueAsFloat(BP_Guardian_Base.BlackboardAttackRangeKey) then return false end

    if not UE.IsValid(skill) or not skill:CanActivateSkill() then
        if not rise.loggedUnavailable then
            RopeLog(string.format("绳上攻击不可用 距离=%.1f 技能有效=%s", distance, tostring(UE.IsValid(skill))))
            rise.loggedUnavailable = true
        end
        return false
    end

    skill:SetSelectTargetOneActor(target)
    skill:ActivateSkill()
    local active = UE.IsValid(skill) and skill:IsActivating() or false
    if active or not rise.loggedFailure then
        RopeLog(string.format("绳上施放 距离=%.1f 激活=%s", distance, tostring(active)))
        rise.loggedFailure = not active
    end
    return active
end

-- 区域清目标有宽限期，攻击结束时以当前追击目标的实际持宝状态为准。
function BP_Guardian_Base:ShouldReturnAfterRopeAttack()
    if not UGCGameSystem.IsServer() then return false end
    if self.RecoveryLocation then
        local rise = self.SdfRopeRise
        local info = rise and UE.IsValid(rise.rope) and rise.rope.SdfRopeInfo
        return info and self.RecoveryLocation.Z < info.top - BP_Guardian_Base.RopeClimbDepth
    end
    if not self:IsChaseTargetValid() then return true end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerKey(self:GetChaseTargetKey())
    if not UE.IsValid(controller) then return false end
    local treasures = controller.YXOriginalTreasureComponent
    if not UE.IsValid(treasures) then return false end
    return not UE.IsValid(treasures:FindMyHeldOriginalTreasure())
end

-- 服务端到顶后找落点传送，客户端到顶只停本地驱动。
function BP_Guardian_Base:UpdateSdfRopeRise()
    local rise = self.SdfRopeRise
    if not rise then return end
    local location = self:K2_GetActorLocation()
    local now = self:GetRopeClimbTime()
    if UGCGameSystem.IsServer() then
        local paused = self:TrySdfRopeAttack(rise, location)
        if self.SdfRopeRise ~= rise then return end
        if rise.paused and not paused and self:ShouldReturnAfterRopeAttack() then
            local rope = rise.rope
            local info = UE.IsValid(rope) and rope.SdfRopeInfo
            if not info or info.serial ~= rise.serial then
                self:CheckSdfRopeRise(rise)
                return
            end
            self:ClearSdfRopeRise()
            self:StartSdfRopeReturnPhase(rope, info)
            self:ClearChaseTarget()
            self:BeginSdfRopeFall(rope, info)
            return
        end
        if paused ~= rise.paused then
            -- 恢复时从停住的高度重新计时，避免把攻击耗时算进爬升距离。
            rise.paused = paused
            if paused then
                rise.startZ, rise.x, rise.y = location.Z, location.X, location.Y
            end
            self:SyncRopeClimbData(paused and ropeAttackPause or 1, rise)
            RopeLog(string.format("%s上升 z=%.1f", paused and "暂停" or "恢复", rise.startZ))
        end
    end
    if rise.paused then
        self:K2_SetActorLocation(Vector.New(rise.x, rise.y, rise.startZ), false, nil, false)
        return
    end
    local z = math.min(rise.startZ + rise.speed * math.max(now - rise.started, 0), rise.targetZ)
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
    self:SyncRopeClimbData(0)
    self:ResetSdfRopeBlackboard()
    RopeLog("上升中止 result=interrupted")
end

-- 追击出绳时，洞口由特殊阻挡体积承托，玩家仍可穿过该体积。
local function FindVolumeLanding(guardian, rope)
    local game = UGCGameSystem.GetGameState()
    local volume = UE.IsValid(game) and game:GetSpecialBlockingVolume()
    local capsule = guardian.CapsuleComponent
    if not UE.IsValid(volume) or not game.SpecialBlockingVolumeTopZ or not UE.IsValid(capsule) then return end
    local root = UGCActorComponentUtility.GetRootComponent(volume)
    if not UE.IsValid(root) or not root:K2_IsQueryCollisionEnabled()
        or root:GetCollisionResponseToChannel(capsule:GetCollisionObjectType()) ~= ECollisionResponse.ECR_Block
        or capsule:GetCollisionResponseToChannel(root:GetCollisionObjectType()) ~= ECollisionResponse.ECR_Block then return end

    local origin = rope:K2_GetActorLocation()
    local center, extent = root:GetBoundsOirgin(), root:GetBoundsBoxExtent()
    local radius, half = capsule:GetScaledCapsuleRadius(), capsule:GetScaledCapsuleHalfHeight()
    if not center or not extent or math.abs(origin.X - center.X) + radius > extent.X
        or math.abs(origin.Y - center.Y) + radius > extent.Y then return end
    local landing = Vector.New(origin.X, origin.Y, game.SpecialBlockingVolumeTopZ + half + 2.4)
    local blocked = UGCSceneQueryUtility.QueryByCapsuleSingle(guardian, landing, landing,
        ESceneQueryType.Teleport, radius, half, {guardian, volume}, true)
    if not blocked then return landing end
end

local function GetGuardianRopeSpeed(guardian, board)
    local base = board and board:GetValueAsFloat(BP_Guardian_Base.BlackboardSpeedKey) or 0
    local scale = UGCAttributeSystem.GetGameAttributeValue(guardian, SpeedAttribute) or 1
    return base * scale
end

-- 仅服务端：到顶后找可行走落点并传送，绳索保留到区域刷新。
function BP_Guardian_Base:CompleteSdfRopeRise(rise)
    if not UGCGameSystem.IsServer() then return end
    RopeLog(string.format("上升到顶 最近距离=%s 技能有效=%s",
        rise.closest and string.format("%.1f", rise.closest) or "无目标", tostring(UE.IsValid(rise.attackSkill))))
    local landing, reason
    if self:IsChaseTargetValid() then
        landing = FindVolumeLanding(self, rise.rope)
    end
    if not landing then
        landing, reason = Landing.FindLanding(rise.rope, self)
    end
    if landing then UGCActorComponentUtility.SetActorLocation(self, landing) end
    -- 行走模式会立即检查脚下支撑，先恢复对阻挡体积的碰撞。
    self:RefreshSpecialVolumeIgnore()
    local board = landing and self:GetBlackboard()
    local pawn = board and board:GetValueAsObject(BP_Guardian_Base.BlackboardTargetKey)
    if UE.IsValid(pawn) and self:GetChaseTargetKey() > 0 then
        local distance = self:UpdateChaseSpeed(pawn)
        local origin, target = self:K2_GetActorLocation(), pawn:K2_GetActorLocation()
        local dx, dy = target.X - origin.X, target.Y - origin.Y
        local horizontal = math.sqrt(dx*dx + dy*dy)
        if horizontal > 0 then
            local facing = UGCMathUtility.FindLookAtRotation(origin, Vector.New(target.X, target.Y, origin.Z))
            local controller = self:GetController()
            if UE.IsValid(controller) then controller:SetControlRotation(facing) end
            UGCActorComponentUtility.SetActorRotation(self, facing)
        end
        local movement = self.CharacterMovement
        if UE.IsValid(movement) then
            movement:SetMovementMode(EMovementMode.MOVE_Walking, 0)
            if horizontal > 0 and distance > board:GetValueAsFloat(BP_Guardian_Base.BlackboardAttackRangeKey) then
                self.RopeExitInputUntil = self:GetRopeClimbTime() + ropeExitInputSeconds
                UpdateRopeExitInput(self, pawn, distance)
            else
                movement:StopMovementImmediately()
            end
        end
    end
    self:ResetSdfRopeBlackboard()
    self:SyncRopeClimbData(0)
    if not landing then RopeLog("上升落点失败 result=" .. tostring(reason)) end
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
    if self.RopeClimbChanged then
        self.RopeClimbChanged:Remove(self.ApplyRopeClimbData, self)
        self.RopeClimbChanged = nil
    end
    if self.GuardianSpeedDelegate then
        UGCAttributeSystem.RemoveGameAttributeChangedDelegate(self, SpeedAttribute, self.GuardianSpeedDelegate)
        self.GuardianSpeedDelegate = nil
    end
    self:NotifyGuardianChaseTarget(self.ChaseTargetKey, false)
    if self.SdfRopeTimer then UGCGameSystem.ClearTimer(self, self.SdfRopeTimer) end
    self.SdfRopeTimer, self.SdfRopeTimerDelegate = nil, nil
    self:ClearSdfRopeRise()
    self:ClearSdfRopeFall()
    local parent = BP_Guardian_Base.SuperClass
    if parent and parent.ReceiveEndPlay then parent.ReceiveEndPlay(self) end
end

-- 双端：上升状态有效才允许 Tick 驱动位移；服务端额外校验绳索没换。
function BP_Guardian_Base:CanTickSdfRopeClimb()
    local rise = self.SdfRopeRise
    if not rise or not rise.started then return false end
    if self:IsSdfRopeDead() then return false end
    if not UGCGameSystem.IsServer() then return true end
    local info = UE.IsValid(rise.rope) and rise.rope.SdfRopeInfo
    return info ~= nil and info.serial == rise.serial
end

-- 双端：下降状态有效才允许 Tick 驱动位移；服务端额外校验绳索没换。
function BP_Guardian_Base:CanTickSdfRopeFall()
    local fall = self.SdfRopeFall
    if not fall then return false end
    if self:IsSdfRopeDead() then return false end
    if not UGCGameSystem.IsServer() then return true end
    local info = UE.IsValid(fall.rope) and fall.rope.SdfRopeInfo
    return info ~= nil and info.serial == fall.serial
end

-- 双端统一按服务端世界时间算进度，否则两端高度各算各的。
function BP_Guardian_Base:GetRopeClimbTime()
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return KismetSystemLibrary.GetGameTimeInSeconds(self) end
    return game:GetServerWorldTimeSeconds()
end

function BP_Guardian_Base:RefreshRopeSpeed()
    if not UGCGameSystem.IsServer() then return end
    local climb = self.SdfRopeRise or self.SdfRopeFall
    if not climb or climb.paused then return end
    -- 换速时从当前高度重新计时，暂停中的门卫在恢复时取新速度。
    if self.SdfRopeRise and climb.started then
        -- 调速发生在本帧爬升之前，先补齐旧速度下已走过的距离。
        local elapsed = math.max(self:GetRopeClimbTime() - climb.started, 0)
        climb.startZ = math.min(climb.targetZ, climb.startZ + climb.speed * elapsed)
    else
        climb.startZ = self:K2_GetActorLocation().Z
    end
    self:SyncRopeClimbData(self.SdfRopeRise and 1 or -1, climb)
end

function BP_Guardian_Base:SyncRopeClimbData(dir, climb)
    if not UGCGameSystem.IsServer() then return end
    local now = self:GetRopeClimbTime()
    if climb then
        climb.speed = GetGuardianRopeSpeed(self, self:GetBlackboard())
        climb.started = now
    end
    self.RopeClimbToken = (self.RopeClimbToken or 0) + 1
    self.RopeClimbData = string.format("%d,%d,%.3f,%.3f,%.3f,%.3f,%.3f,%.6f",
        self.RopeClimbToken, dir, climb and climb.startZ or 0, climb and climb.targetZ or 0,
        now, climb and climb.x or 0, climb and climb.y or 0, climb and climb.speed or 0)
    self:ForceNetUpdate()
end

function BP_Guardian_Base:OnRep_RopeClimbData()
    if UGCGameSystem.IsServer() then return end
    if self.RopeClimbChanged then self.RopeClimbChanged:Broadcast(self.RopeClimbData) end
end

function BP_Guardian_Base:ApplyRopeClimbData(data)
    if UGCGameSystem.IsServer() then return end
    if not data or data == "" then return end
    local parsed = {}
    for value in data:gmatch("[^,]+") do parsed[#parsed+1] = tonumber(value) end
    local _, dir, startZ, targetZ, started, x, y, speed = table.unpack(parsed)
    if not started or not dir or not speed then return end
    self:ClearSdfRopeRise()
    self:ClearSdfRopeFall()
    if dir == 0 then
        self:ExitSdfRopeFallMove()
        return
    end
    local z = dir == ropeAttackPause and startZ or self:K2_GetActorLocation().Z
    self:K2_SetActorLocation(Vector.New(x, y, z), false, nil, false)
    local climb = { startZ = startZ, targetZ = targetZ, started = started, x = x, y = y, speed = speed }
    if dir > 0 then
        climb.paused = dir == ropeAttackPause
        self.SdfRopeRise = climb
        return
    end
    self.SdfRopeFall = climb
    self:EnterSdfRopeFallMove()
end

function BP_Guardian_Base:ReceiveTick(DeltaTime)
    local parent = BP_Guardian_Base.SuperClass
    if parent and parent.ReceiveTick then parent.ReceiveTick(self, DeltaTime) end
    if UGCGameSystem.IsServer() and self.ActiveTask then self:UpdateGuardianTask() end
    if self.ApproachRope then self:TryEnterChaseRope() end
    if self:CanTickSdfRopeClimb() then
        self:UpdateSdfRopeRise()
    end
    if self:CanTickSdfRopeFall() then
        self:UpdateSdfRopeFall()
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
    self:CancelGuardianWork()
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
