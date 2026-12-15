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
--Edit Below--
---@class Test_SpecialCharacter_C:YX_SpecialCharacterBase_C
local Base = require("Script.Blueprint.YXBlueprint.SpecialCharacter.YX_SpecialCharacterBase")
local Test_SpecialCharacter = setmetatable({}, { __index = Base })
Test_SpecialCharacter.__index = Test_SpecialCharacter

--[[
function Test_SpecialCharacter:ReceiveBeginPlay()
    Test_SpecialCharacter.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function Test_SpecialCharacter:ReceiveTick(DeltaTime)
    Test_SpecialCharacter.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function Test_SpecialCharacter:ReceiveEndPlay()
    Test_SpecialCharacter.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function Test_SpecialCharacter:GetReplicatedProperties()
    return
end
--]]

--[[
function Test_SpecialCharacter:GetAvailableServerRPCs()
    return
end
--]]

return Test_SpecialCharacter