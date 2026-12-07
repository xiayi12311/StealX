---@class BP_Area_Base_C:AActor
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field AreaID int32
--Edit Below--
---@type BP_Area_Base_C
local BP_Area_Base = {}
 
--[[
function BP_Area_Base:ReceiveBeginPlay()
    BP_Area_Base.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_Area_Base:ReceiveTick(DeltaTime)
    BP_Area_Base.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_Area_Base:ReceiveEndPlay()
    BP_Area_Base.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_Area_Base:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_Area_Base:GetAvailableServerRPCs()
    return
end
--]]

return BP_Area_Base