---@class BP_Professer_Base_C:AActor
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type Stage_C
local BP_Professer_Base = {}
 
--[[
function BP_Professer_Base:ReceiveBeginPlay()
    BP_Professer_Base.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_Professer_Base:ReceiveTick(DeltaTime)
    BP_Professer_Base.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_Professer_Base:ReceiveEndPlay()
    BP_Professer_Base.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_Professer_Base:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_Professer_Base:GetAvailableServerRPCs()
    return
end
--]]

return BP_Professer_Base