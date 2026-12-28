---@class BP_Territory_Lv1_C:BP_Territory_Base_C
---@field Box_6 UBoxComponent
---@field Box_5 UBoxComponent
---@field Box_4 UBoxComponent
---@field Box_3 UBoxComponent
---@field Box_2 UBoxComponent
---@field Box_1 UBoxComponent
---@field StaticMesh_6 UStaticMeshComponent
---@field StaticMesh_5 UStaticMeshComponent
---@field StaticMesh_4 UStaticMeshComponent
---@field StaticMesh_3 UStaticMeshComponent
---@field StaticMesh_2 UStaticMeshComponent
---@field StaticMesh_1 UStaticMeshComponent
---@field StaticMesh UStaticMeshComponent
--Edit Below--
---@type BP_Territory_Lv1_C
local BP_Territory_Lv1 = {}
 
--[[
function BP_Territory_Lv1:ReceiveBeginPlay()
    BP_Territory_Lv1.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_Territory_Lv1:ReceiveTick(DeltaTime)
    BP_Territory_Lv1.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_Territory_Lv1:ReceiveEndPlay()
    BP_Territory_Lv1.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_Territory_Lv1:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_Territory_Lv1:GetAvailableServerRPCs()
    return
end
--]]

return BP_Territory_Lv1