---@class Crowd_C:AActor
---@field SkeletalMesh4 USkeletalMeshComponent
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field SkeletalMesh USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type Stage_C
local BP_Crowd_Base = {}
 
--[[
function BP_Crowd_Base:ReceiveBeginPlay()
    BP_Crowd_Base.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_Crowd_Base:ReceiveTick(DeltaTime)
    BP_Crowd_Base.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_Crowd_Base:ReceiveEndPlay()
    BP_Crowd_Base.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_Crowd_Base:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_Crowd_Base:GetAvailableServerRPCs()
    return
end
--]]

return BP_Crowd_Base