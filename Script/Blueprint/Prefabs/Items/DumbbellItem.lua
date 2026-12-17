---@type DumbbellItem_C
local DumbbellItem = {}

-- V2 背包已经确认使用者。道具不消耗，每次只启动该玩家自己的训练。
function DumbbellItem:OnUseV2()
    if not UGCGameSystem.IsServer() then return end
    local Backpack = UGCItemSystemV2.GetOwnBackpackComponent(self)
    if not UE.IsValid(Backpack) then return end
    local Controller = UGCBackpackSystemV2.GetPlayerControllerByBackpackComponent(Backpack)
    if not UE.IsValid(Controller) then return end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(Controller)
    local Training = UE.IsValid(Pawn) and Pawn.YXDumbbellTrainingComponent or nil
    if UE.IsValid(Training) then Training:TryStartTraining(self) end
end

return DumbbellItem
