---@class TrapItem_C:Template_ItemHandle_C
--Edit Below--
local TrapItem = {}

-- V2 使用入口不自动消耗，等服务端确认落点后再扣除一个。
function TrapItem:OnUseV2()
    if not UGCGameSystem.IsServer() then return end
    local bag = UGCItemSystemV2.GetOwnBackpackComponent(self)
    if not UE.IsValid(bag) then return end
    local pc = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(bag)
    if UE.IsValid(pc) and UE.IsValid(pc.YXTrapComponent) then
        pc.YXTrapComponent:StartAction()
    end
end

return TrapItem
