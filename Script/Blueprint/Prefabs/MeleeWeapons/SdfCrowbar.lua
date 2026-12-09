---@class SdfCrowbar_C:BP_UGC_MeleeWeap_Crowbar_C
---@field SdfDigAbilityLevel int32
---@field SdfDigConfigRow FString
---@field SdfVoxelDamageTable UDataTable
---@field SdfBrushMultiplierTable UDataTable
--Edit Below--
local SdfCrowbar = {}

--[[
function SdfCrowbar:ReceiveBeginPlay()
    SdfCrowbar.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function SdfCrowbar:ReceiveTick(DeltaTime)
    SdfCrowbar.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function SdfCrowbar:ReceiveEndPlay()
    SdfCrowbar.SuperClass.ReceiveEndPlay(self)
end
--]]

--[[
function SdfCrowbar:GetReplicatedProperties()
    return
end
--]]

--[[
function SdfCrowbar:GetAvailableServerRPCs()
    return
end
--]]

return SdfCrowbar