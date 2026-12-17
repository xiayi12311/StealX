---@class BP_Area_Lobby_C:BP_Area_Base_C
--Edit Below--
local BP_Area_Lobby = {}

local Base = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
BP_Area_Lobby = setmetatable({}, { __index = Base })
BP_Area_Lobby.__index = Base

function BP_Area_Lobby:ReceiveBeginPlay()
    BP_Area_Lobby.SuperClass.ReceiveBeginPlay(self)
end

function BP_Area_Lobby:ReceiveEndPlay()
    BP_Area_Lobby.SuperClass.ReceiveEndPlay(self)
end

-- 基类从重叠的玩家 Pawn 解析 PlayerKey，客户端不参与结算。
function BP_Area_Lobby:OnPlayerEnter(PlayerKey)
    if not UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
    if not UE.IsValid(PC) or not UE.IsValid(PC.YXEggComponent) then return end
    local Egg = PC.YXEggComponent:FindMyHeldOriginalEgg()
    if not UE.IsValid(Egg) then return end
    self:TryStoreRawTreasure(UGCGameSystem.GetPlayerPawnByPlayerController(PC), Egg)
end

function BP_Area_Lobby:TryStoreRawTreasure(Pawn, Egg)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(Pawn) or not UE.IsValid(Egg) or Egg.bStoredInBag or Egg.bStoringInBag
        or not Egg:IsHeld() or Egg:GetAttachParentActor() ~= Pawn then return end
    local State = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    if not UE.IsValid(State) then return end
    -- 背包取出的私人物品穿过大厅时保持手持，不重复入包。
    if Egg.BagSlot then return end
    if not State.bArchiveInited then
        -- 读档完成后仍在大厅且仍持有这一件才补交。
        State.PendingRawTreasure = { Lobby = self, Pawn = Pawn, Egg = Egg }
        return
    end

    Egg.bStoringInBag = true
    local bSaved = State:StoreRawTreasure(Egg)
    Egg.bStoringInBag = nil
    if bSaved then
        Egg:SetHolderKey(0)
        UGCActorComponentUtility.DestroyActor(Egg)
    end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(State)
    if UE.IsValid(PC) and UE.IsValid(PC.YXWidgetMangerComponent) then
        PC.YXWidgetMangerComponent:ShowTipsUI_Server(bSaved and "偷取成功" or "入包失败，原始宝物仍在手中，请重新进入大厅")
    end
end

return BP_Area_Lobby
