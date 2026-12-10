---@class UGCGameState_C:BP_UGCGameState_C
---@field YX_RPCComponent YX_RPCComponent_C
--Edit Below--
local UGCGameState = {}
local Delegate = require("common.Delegate")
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
-- 专服本局的玩家入体素盒事件。区域与体素从同一个 GameState 实例取委托。
function UGCGameState:GetVoxelPawnEnteredTrigger()
    if not UGCGameSystem.IsServer() then return end
    if not self.VoxelPawnEnteredTrigger then self.VoxelPawnEnteredTrigger = Delegate.New() end
    return self.VoxelPawnEnteredTrigger
end

-- function UGCGameState:ReceiveBeginPlay()

-- end
-- function UGCGameState:ReceiveTick(DeltaTime)

-- end
-- function UGCGameState:ReceiveEndPlay()
 
-- end
return UGCGameState;
