---@class MutationItem1_C:Template_ItemHandle_C
--Edit Below--
local MutationItem1 = {}

function MutationItem1:OnUseV2()
    if not UGCGameSystem.IsServer() then return end
    local Bag = UGCItemSystemV2.GetOwnBackpackComponent(self)
    if not UE.IsValid(Bag) then return end
    local PC = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(Bag)
    if UE.IsValid(PC) then PC:UseMutationStone(self.ItemID) end
end

return MutationItem1
