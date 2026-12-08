---@class BP_Guardian_Base_C:BP_GenericMonster_Base_C
--Edit Below--
-- 区域门卫：由区域推目标，自己只认黑板（追击/回位/移动由行为树负责）
-- 框架不会自动继承父类 Lua 方法，必须显式 require + 元表
local Base = require("Script.Blueprint.Prefabs.Monsters.BP_GenericMonster_Base")
local BP_Guardian_Base = setmetatable({}, { __index = Base })
BP_Guardian_Base.__index = BP_Guardian_Base

-- 黑板键名（与 BB_GuardianBase 一致）
BP_Guardian_Base.BlackboardTargetKey = "Target"

-- 回位点只存 Lua（self.HomeLocation）。若以后行为树要用 MoveToEx 读黑板回位，
-- 给 BB 加同名 Vector 键后把开关置 true
BP_Guardian_Base.EnableBlackboardHome = false
BP_Guardian_Base.BlackboardHomeKey = "HomeLocation"

-- 调试打印开关
BP_Guardian_Base.DebugPrint = true

local function GuardianLog(Text)
    if BP_Guardian_Base.DebugPrint then
        ugcprint("[Guardian] " .. tostring(Text))
    end
end

function BP_Guardian_Base:ReceiveBeginPlay()
    BP_Guardian_Base.SuperClass.ReceiveBeginPlay(self)

    if UGCGameSystem.IsServer() then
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
    if self.HomeLocation == nil then
        return
    end

    local Blackboard = self:GetBlackboard()
    if Blackboard == nil then
        return
    end

    Blackboard:SetValueAsVector(BP_Guardian_Base.BlackboardHomeKey, self.HomeLocation)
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
    self.ChaseTargetKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)) or 0
    GuardianLog("目标设置 Key=" .. tostring(self.ChaseTargetKey))

    return true
end

function BP_Guardian_Base:ClearChaseTarget()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Blackboard = self:GetBlackboard()
    if Blackboard ~= nil then
        Blackboard:SetValueAsObject(BP_Guardian_Base.BlackboardTargetKey, nil)
    end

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

-- function BP_Guardian_Base:ReceiveTick(DeltaTime)
--     BP_Guardian_Base.SuperClass.ReceiveTick(self, DeltaTime)
-- end

-- function BP_Guardian_Base:ReceiveEndPlay()
--     BP_Guardian_Base.SuperClass.ReceiveEndPlay(self) 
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
