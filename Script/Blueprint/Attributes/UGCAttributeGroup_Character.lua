---@class UGCAttributeGroup_Character_C:GameAttributeGroup
--Edit Below--
---@type UGCAttributeGroup_Character_C
local UGCAttributeGroup_Character = {}

--[[
function UGCAttributeGroup_Character:ReceiveBeginPlay()
    UGCAttributeGroup_Character.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function UGCAttributeGroup_Character:ReceiveTick(DeltaTime)
    UGCAttributeGroup_Character.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function UGCAttributeGroup_Character:ReceiveEndPlay()
    UGCAttributeGroup_Character.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function UGCAttributeGroup_Character:GetReplicatedProperties()
    return
end
--]]

--[[
function UGCAttributeGroup_Character:GetAvailableServerRPCs()
    return
end
--]]

-- 跌落伤害倍率
---@param OriginalValue number
---@param AttributeOwnerActor AActor
---@return number
function UGCAttributeGroup_Character:GetFallingDamageRatio_Override(OriginalValue, AttributeOwnerActor)
    -- 跌落伤害倍率为0
	return 0;
end

return UGCAttributeGroup_Character