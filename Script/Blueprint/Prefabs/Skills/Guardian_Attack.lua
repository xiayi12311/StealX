---@class Guardian_Attack_C:PESkillTemplate_Base_C
---@field SkillAnimationIndex int32
--Edit Below--
local Guardian_Attack = {}

local Guardian = require("Script.Blueprint.Prefabs.Monsters.BP_Guardian_Base")

function Guardian_Attack:CanActivateSkill_BP()
    if not UGCGameSystem.IsServer() then return true end
    local Owner = self:GetOwnerActor()
    return UE.IsValid(Owner) and Owner:CanGuardianAttack()
end

-- 蓄力期间队首可能变化，不能把上一次攻击结算给新目标。
function Guardian_Attack:OnActivateSkill_BP()
    if not UGCGameSystem.IsServer() then return false end
    local Owner = self:GetOwnerActor()
    if not UE.IsValid(Owner) or not Owner:CanGuardianAttack() then return false end
    self.AttackTask = Owner.ActiveTask
    self.AttackKey = Owner:GetChaseTargetKey()
    return Guardian_Attack.SuperClass.OnActivateSkill_BP(self)
end

function Guardian_Attack:DropPawnOriginalTreasure()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Owner = self:GetOwnerActor()
    -- 切速只限制起手，前摇结束时仍需确认原任务和持有人。
    local Task = self.AttackTask
    if not UE.IsValid(Owner) or not Task or Owner.ActiveTask ~= Task
        or Owner:GetChaseTargetKey() ~= self.AttackKey or not UE.IsValid(Owner.GuardianPawn)
        or not UE.IsValid(Task.Item) or not Task.Item:IsHeldByKey(self.AttackKey) then
        return
    end

    local Blackboard = Owner:GetBlackboard()
    if Blackboard == nil then
        return
    end

    local Target = Blackboard:GetValueAsObject(Guardian.BlackboardTargetKey)
    if not UGCObjectUtility.IsObjectValid(Target) then
        return
    end

    -- 进入命中回调即记录位置，掉落点不跟随之后的击飞或脱困位移。
    local DropOrigin = UGCActorComponentUtility.GetActorLocation(Target)
    local PlayerKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Target)) or 0
    if PlayerKey <= 0 or PlayerKey ~= self.AttackKey then
        return
    end

    local Controller = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
    if not UE.IsValid(Controller) or UGCGameSystem.GetPlayerPawnByPlayerController(Controller) ~= Target then
        return
    end

    self.AttackTask = nil
    local Direction = Owner:GetActorForwardVector()
    local HitBack = {
        HorizontalSpeed = 700 * Owner.GuardianConfig.GuardianKnockbackScale,
        VerticalSpeed = 500, HorizontalFriction = 0.1, Duration = 1, Priority = 0,
    }
    if DropOrigin and UE.IsValid(Controller.YXOriginalTreasureComponent) then
        Controller.YXOriginalTreasureComponent:ForceDropOriginalTreasure(Target, DropOrigin, true)
    end
    -- 返程绳逻辑关闭，命中后直接击飞。
    local function Launch()
        if UE.IsValid(Controller) and UE.IsValid(Target) and UGCGameSystem.GetPlayerPawnByPlayerController(Controller) == Target then
            UGCGameplayTaskSystem.PlayerPawn.HitBack.NewTask(Controller, Target, Direction, HitBack)
        end
    end
    -- local Rope = Target.YXRopeClimbingComponent
    -- if not UE.IsValid(Rope) or not Rope:InterruptClimbing(Launch) then Launch() end
    Launch()
end

return Guardian_Attack