---@class UGCGameMode_C:BP_UGCGameBase_C
--Edit Below--
local UGCGameMode = {};
-- function UGCGameMode:ReceiveBeginPlay()

-- end

-- function UGCGameMode:ReceiveTick(DeltaTime)

-- end

-- function UGCGameMode:ReceiveEndPlay()

-- end
-- 普通掉落物由引擎在拾取成功后通知，携带蛋另走蛋组件入口。
function UGCGameMode:UGC_PlayerPickUpEvent(controller, target, itemResId, pickCount)
    if not UGCGameSystem.IsServer() then return end
    local parent = UGCGameMode.SuperClass
    if parent and parent.UGC_PlayerPickUpEvent then
        parent.UGC_PlayerPickUpEvent(self, controller, target, itemResId, pickCount)
    end
    if UE.IsValid(controller) and pickCount and pickCount > 0 then controller:AdvanceSdfGuardianArrow() end
end

return UGCGameMode;
