---@class BP_Guardian_Base_C:BP_GenericMonster_Base_C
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
-- 自身比绳顶低这么多才算在洞里。
BP_Guardian_Base.RopeClimbDepth = 100
BP_Guardian_Base.ropeRiseSpeed = 300
-- 落点额外抬高，避免胶囊卡进地形。
BP_Guardian_Base.ropeLandingExtraZ = 50
local ropeScanInterval = 0.2
local ropeRiseInterval = 0.03

-- 回位点：服务端记初始位置并写进黑板 HomeLocation，行为树「回位待机」据此移动
BP_Guardian_Base.EnableBlackboardHome = true
BP_Guardian_Base.BlackboardHomeKey = "HomeLocation"

-- 回位开关：无目标且偏离初始点时置 true，行为树「回位待机」的条件读它
BP_Guardian_Base.BlackboardReturnHomeKey = "bReturnHome"
BP_Guardian_Base.ReturnHomeRadius = 50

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

    if UGCGameSystem.IsServer() then
        -- 上升只由服务端驱动，位置同步交给引擎。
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
    if not self.SdfRopeRise then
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

-- 初始点世界坐标
function BP_Guardian_Base:GetHomeLocation()
    return self.HomeLocation
end

-- 仅服务端：上升中校验绳索，其余时间按条件决定是否去爬绳。
function BP_Guardian_Base:UpdateSdfRopeScan()
    if not UGCGameSystem.IsServer() then return end
    -- 黑板可能晚于 BeginPlay 就绪，补写直到成功一次
    self:WriteBlackboardHome()
    self:UpdateReturnHomeFlag()
    local rise = self.SdfRopeRise
    if rise then
        self:CheckSdfRopeRise(rise)
        return
    end
    if self:IsSdfRopeDead() then return end
    local rope = Rope.FindNearest(self, BP_Guardian_Base.RopeSearchRadius)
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
        Blackboard:SetValueAsVector(BP_Guardian_Base.BlackboardRopeKey, rope:K2_GetActorLocation())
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

-- 仅服务端：进入上升状态并启动位移定时器。
function BP_Guardian_Base:BeginSdfRopeRise(rope, info)
    local movement = self.CharacterMovement
    if UE.IsValid(movement) then movement:StopMovementImmediately() end
    self.SdfRopeRise = {
        rope = rope, serial = info.serial,
        startZ = self:K2_GetActorLocation().Z,
        targetZ = info.top + BP_Guardian_Base.ropeLandingExtraZ,
        started = KismetSystemLibrary.GetGameTimeInSeconds(self),
    }
    local Blackboard = self:GetBlackboard()
    if Blackboard ~= nil then
        Blackboard:ClearValue(BP_Guardian_Base.BlackboardRopeKey)
        Blackboard:SetValueAsBool(BP_Guardian_Base.BlackboardRisingKey, true)
    end
    self.SdfRopeRiseTimer, self.SdfRopeRiseDelegate = UGCGameSystem.SetTimer(self, function()
        self:UpdateSdfRopeRise()
    end, ropeRiseInterval, true)
    RopeLog(string.format("开始上升 serial=%s targetZ=%.0f",
        tostring(info.serial), self.SdfRopeRise.targetZ))
end

-- 仅服务端：按固定速度竖直抬升，到顶后传送。
function BP_Guardian_Base:UpdateSdfRopeRise()
    local rise = self.SdfRopeRise
    if not rise then return end
    local elapsed = KismetSystemLibrary.GetGameTimeInSeconds(self) - rise.started
    local location = self:K2_GetActorLocation()
    local z = math.min(rise.startZ + BP_Guardian_Base.ropeRiseSpeed * elapsed, rise.targetZ)
    self:K2_SetActorLocation(Vector.New(location.X, location.Y, z), false, nil, false)
    if z < rise.targetZ then return end
    self:ClearSdfRopeRise()
    self:CompleteSdfRopeRise(rise)
end

-- 仅服务端：绳索失效或死亡时中止上升。
function BP_Guardian_Base:CheckSdfRopeRise(rise)
    local rope = rise.rope
    if UE.IsValid(rope) and rope.SdfRopeInfo and rope.SdfRopeInfo.serial == rise.serial
        and not self:IsSdfRopeDead() then
        return
    end
    self:ClearSdfRopeRise()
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
    RopeLog("上升完成 result=" .. (landing and "teleported" or tostring(reason)))
end

function BP_Guardian_Base:ClearSdfRopeRise()
    if self.SdfRopeRiseTimer then UGCGameSystem.ClearTimer(self, self.SdfRopeRiseTimer) end
    self.SdfRopeRise, self.SdfRopeRiseTimer, self.SdfRopeRiseDelegate = nil, nil, nil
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
    local parent = BP_Guardian_Base.SuperClass
    if parent and parent.ReceiveEndPlay then parent.ReceiveEndPlay(self) end
end

-- function BP_Guardian_Base:ReceiveTick(DeltaTime)
--     BP_Guardian_Base.SuperClass.ReceiveTick(self, DeltaTime)
-- end

-- function BP_Guardian_Base:GetReplicatedProperties()
--     return
-- end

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
    if self:HasAuthority() then
        -- 只有服务端才可以掉落
        self.UGCPresetCommonDropItemComponent:StartDrop(self, EventInstigator, {})
    end
end

-- ---状态进入事件
-- ---生效范围：服务器&客户端
-- ---@param DynamicState FGameplayTag 进入的状态
-- function BP_Guardian_Base:OnEnterTagState_BP(DynamicState)
--     local Tag = BlueprintGameplayTagLibrary.GetTagName(DynamicState)
--     ugcprint('OnEnterTagState_BP: ' .. Tag)
-- end

-- ---状态退出事件
-- ---生效范围：服务器&客户端
-- ---@param DynamicState FGameplayTag 退出的状态
-- function BP_Guardian_Base:OnLeaveTagState_BP(DynamicState)
--     local Tag = BlueprintGameplayTagLibrary.GetTagName(DynamicState)
--     ugcprint('OnLeaveTagState_BP: ' .. Tag)
-- end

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
