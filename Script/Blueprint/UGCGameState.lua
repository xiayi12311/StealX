---@class UGCGameState_C:BP_UGCGameState_C
---@field YX_RPCComponent YX_RPCComponent_C
--Edit Below--
UGCGameSystem.UGCRequire('Script.Common.ue_enum_custom')
UGCGameSystem.UGCRequire('Script.Common.YX_Res')
UGCGameSystem.UGCRequire('Script.Common.VectorHelper')
local UGCGameState = {}; 
function UGCGameState:ReceiveBeginPlay()
    UGCGameState.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        -- 60 秒点用于存档，15 秒点用于把玩家提前返回大厅
        UGCGameSystem.SetDSCloseNotify({ 60, 15 })
    end
end
-- function UGCGameState:ReceiveTick(DeltaTime)

-- end
-- function UGCGameState:ReceiveEndPlay()
 
-- end
return UGCGameState;
