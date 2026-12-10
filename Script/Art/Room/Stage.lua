---@class Stage_C:AActor
---@field STCustomMesh USTCustomMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type Stage_C
local Stage = {}
 
--[[
function Stage:ReceiveBeginPlay()
    Stage.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function Stage:ReceiveTick(DeltaTime)
    Stage.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function Stage:ReceiveEndPlay()
    Stage.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function Stage:GetReplicatedProperties()
    return
end
--]]

--[[
function Stage:GetAvailableServerRPCs()
    return
end
--]]

return Stage