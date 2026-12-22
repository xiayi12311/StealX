---@class Guardian_Attack_C:PESkillTemplate_Base_C
---@field SkillAnimationIndex int32
--Edit Below--
local Guardian_Attack = {}

local Guardian = require("Script.Blueprint.Prefabs.Monsters.BP_Guardian_Base")

-- 守卫冲量命中的蓝图回调。专服中断攀爬，并按命中位置处理原始宝物掉落。
function Guardian_Attack:DropPawnOriginalTreasure()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Owner = self:GetOwnerActor()
    if not UGCObjectUtility.IsObjectValid(Owner) then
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
    if PlayerKey <= 0 then
        return
    end

    local Controller = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
    if not UE.IsValid(Controller) or UGCGameSystem.GetPlayerPawnByPlayerController(Controller) ~= Target then
        return
    end

    -- 门卫命中：人还在宝物所属区域内就传回出生点，出区域才掉在原地。
    -- 先按命中位置和当前绳索处理掉落，再清理攀爬状态。
    if DropOrigin and UE.IsValid(Controller.YXOriginalTreasureComponent) then
        Controller.YXOriginalTreasureComponent:ForceDropOriginalTreasure(Target, DropOrigin, true)
    end
    local Rope = Target.YXRopeClimbingComponent
    if UE.IsValid(Rope) then
        Rope:InterruptClimbing()
    end
end

--[[
function Guardian_Attack:OnEnableSkill_BP()
end

function Guardian_Attack:OnDisableSkill_BP(DeltaTime)
end

function Guardian_Attack:OnActivateSkill_BP()
end

function Guardian_Attack:OnDeActivateSkill_BP()
end

function Guardian_Attack:CanActivateSkill_BP()
end

--]]

return Guardian_Attack