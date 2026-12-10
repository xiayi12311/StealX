---@class Crowd_C:AActor
---@field SkeletalMesh4 USkeletalMeshComponent
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field SkeletalMesh USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type Stage_C
local Crowd = {}
 
--[[
function Crowd:ReceiveBeginPlay()
    Crowd.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function Crowd:ReceiveTick(DeltaTime)
    Crowd.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function Crowd:ReceiveEndPlay()
    Crowd.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function Crowd:GetReplicatedProperties()
    return
end
--]]

--[[
function Crowd:GetAvailableServerRPCs()
    return
end
--]]

return Crowd