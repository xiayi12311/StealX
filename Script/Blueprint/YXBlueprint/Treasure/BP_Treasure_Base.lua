---@class BP_Treasure_Base_C:AActor
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type BP_Treasure_Base_C
local BP_Treasure_Base = {}
 
--[[
function BP_Treasure_Base:ReceiveBeginPlay()
    BP_Treasure_Base.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_Treasure_Base:ReceiveTick(DeltaTime)
    BP_Treasure_Base.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_Treasure_Base:ReceiveEndPlay()
    BP_Treasure_Base.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_Treasure_Base:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_Treasure_Base:GetAvailableServerRPCs()
    return
end
--]]

return BP_Treasure_Base