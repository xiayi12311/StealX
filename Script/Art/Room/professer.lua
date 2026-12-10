---@class professer_C:AActor
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type Stage_C
local professer = {}
 
--[[
function professer:ReceiveBeginPlay()
    professer.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function professer:ReceiveTick(DeltaTime)
    professer.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function professer:ReceiveEndPlay()
    professer.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function professer:GetReplicatedProperties()
    return
end
--]]

--[[
function professer:GetAvailableServerRPCs()
    return
end
--]]

return professer