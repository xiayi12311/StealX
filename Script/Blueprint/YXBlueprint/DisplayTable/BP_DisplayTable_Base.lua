---@class BP_DisplayTable_Base_C:AActor
---@field Box UBoxComponent
---@field STCustomMesh USTCustomMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type BP_DisplayTable_Base_C
local BP_DisplayTable_Base = {}
 
--[[
function BP_DisplayTable_Base:ReceiveBeginPlay()
    BP_DisplayTable_Base.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_DisplayTable_Base:ReceiveTick(DeltaTime)
    BP_DisplayTable_Base.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_DisplayTable_Base:ReceiveEndPlay()
    BP_DisplayTable_Base.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_DisplayTable_Base:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_DisplayTable_Base:GetAvailableServerRPCs()
    return
end
--]]

return BP_DisplayTable_Base