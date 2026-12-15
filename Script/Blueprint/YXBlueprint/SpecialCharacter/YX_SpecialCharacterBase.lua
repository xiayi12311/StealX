---@class YX_SpecialCharacterBase_C:AActor
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type YX_SpecialCharacterBase_C
local YX_SpecialCharacterBase = {}
 
--[[
function YX_SpecialCharacterBase:ReceiveBeginPlay()
    YX_SpecialCharacterBase.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function YX_SpecialCharacterBase:ReceiveTick(DeltaTime)
    YX_SpecialCharacterBase.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function YX_SpecialCharacterBase:ReceiveEndPlay()
    YX_SpecialCharacterBase.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function YX_SpecialCharacterBase:GetReplicatedProperties()
    return
end
--]]

--[[
function YX_SpecialCharacterBase:GetAvailableServerRPCs()
    return
end
--]]

return YX_SpecialCharacterBase