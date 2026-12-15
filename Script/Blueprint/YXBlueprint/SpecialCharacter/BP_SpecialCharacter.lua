---@class BP_SpecialCharacter_C:AActor
---@field ShoesSKMesh USkeletalMeshComponent
---@field ShoesSTMesh UStaticMeshComponent
---@field LowerBodySKMesh USkeletalMeshComponent
---@field LowerBodySTMesh UStaticMeshComponent
---@field HeadSKMesh USkeletalMeshComponent
---@field HeadSTMesh UStaticMeshComponent
---@field HairSKMesh USkeletalMeshComponent
---@field HairSTMesh UStaticMeshComponent
---@field MasterMesh USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field MasterMeshAsset USkeletalMesh
---@field HairMeshAsset UObject
---@field HeadMeshAsset UObject
---@field LowerBodyMeshAsset UObject
---@field ShoesMeshAsset UObject
---@field MasterAnimation UAnimSequence
---@field HairSocketName FName
---@field HairMeshTransform FTransform
---@field HeadSocketName FName
---@field HeadMeshTransform FTransform
---@field LowerBodySocketName FName
---@field LowerBodyMeshTransform FTransform
---@field ShoesSocketName FName
---@field ShoesMeshTransform FTransform
---@field AnimationPlayRate float
---@field bLoopAnimation bool
--Edit Below--
---@type BP_SpecialCharacter_C
local BP_SpecialCharacter = {}
 
--[[
function BP_SpecialCharacter:ReceiveBeginPlay()
    BP_SpecialCharacter.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_SpecialCharacter:ReceiveTick(DeltaTime)
    BP_SpecialCharacter.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_SpecialCharacter:ReceiveEndPlay()
    BP_SpecialCharacter.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_SpecialCharacter:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_SpecialCharacter:GetAvailableServerRPCs()
    return
end
--]]

return BP_SpecialCharacter