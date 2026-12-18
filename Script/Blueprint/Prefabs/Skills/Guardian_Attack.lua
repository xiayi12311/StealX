---@class Guardian_Attack_C:PESkillTemplate_Base_C
---@field SkillAnimationIndex int32
--Edit Below--
local Guardian_Attack = {}

local Guardian = require("Script.Blueprint.Prefabs.Monsters.BP_Guardian_Base")

-- 行为冲量命中时让黑板 Target 手上的原始宝物掉落，落点遵循原始宝物自身逻辑；双端都会调用，只在服务端执行。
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

    -- 在命中回调内立即取位置，落点不跟随后续击飞位移。
    local DropOrigin = UGCActorComponentUtility.GetActorLocation(Target)
    if not DropOrigin then return end
    local PlayerKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Target)) or 0
    if PlayerKey <= 0 then
        return
    end

    local Controller = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
    if not UE.IsValid(Controller) or not UE.IsValid(Controller.YXOriginalTreasureComponent) then return end
    Controller.YXOriginalTreasureComponent:ForceDropOriginalTreasure(Target, DropOrigin)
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