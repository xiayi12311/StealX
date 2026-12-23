---@class MutationItem6_C:Template_ItemHandle_C
--Edit Below--
local MutationItem6 = {}

function MutationItem6:OnUseV2()
    if not UGCGameSystem.IsServer() then return end
    local Bag = UGCItemSystemV2.GetOwnBackpackComponent(self)
    if not UE.IsValid(Bag) then return end
    local PC = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(Bag)
    if UE.IsValid(PC) then PC:UseMutationStone(self.ItemID) end
end

return MutationItem6
