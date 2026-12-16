---@class BP_SingleProfessor_Base_C:YX_SpecialCharacterBase_C
---@field ShoesSTMesh UStaticMeshComponent
---@field ShoesSKMesh USkeletalMeshComponent
---@field LowerBodySTMesh UStaticMeshComponent
---@field LowerBodySKMesh USkeletalMeshComponent
---@field HeadSTMesh UStaticMeshComponent
---@field HeadSKMesh USkeletalMeshComponent
---@field HairSTMesh UStaticMeshComponent
---@field HairSKMesh USkeletalMeshComponent
---@field MasterMesh USkeletalMeshComponent
--Edit Below--
---@class Test_SpecialCharacter_C:YX_SpecialCharacterBase_C
---@field ShoesSTMesh UStaticMeshComponent
---@field ShoesSKMesh USkeletalMeshComponent
---@field LowerBodySTMesh UStaticMeshComponent
---@field LowerBodySKMesh USkeletalMeshComponent
---@field HeadSTMesh UStaticMeshComponent
---@field HeadSKMesh USkeletalMeshComponent
---@field HairSTMesh UStaticMeshComponent
---@field HairSKMesh USkeletalMeshComponent
---@field MasterMesh USkeletalMeshComponent

local Base = require("Script.Blueprint.YXBlueprint.SpecialCharacter.YX_SpecialCharacterBase")
local BP_SingleProfessor_Base = setmetatable({}, { __index = Base })
BP_SingleProfessor_Base.__index = BP_SingleProfessor_Base

--[[
function BP_SingleProfessor_Base:ReceiveBeginPlay()
    BP_SingleProfessor_Base.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_SingleProfessor_Base:ReceiveTick(DeltaTime)
    BP_SingleProfessor_Base.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_SingleProfessor_Base:ReceiveEndPlay()
    BP_SingleProfessor_Base.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_SingleProfessor_Base:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_SingleProfessor_Base:GetAvailableServerRPCs()
    return
end
--]]

return BP_SingleProfessor_Base