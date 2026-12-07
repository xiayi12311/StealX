---@class aktest_C:BP_UGC_Rifle_AKM_C
--Edit Below--
---@type aktest_C
local aktest = {}
 
--[[
function aktest:ReceiveBeginPlay()
    aktest.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function aktest:ReceiveTick(DeltaTime)
    aktest.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function aktest:ReceiveEndPlay()
    aktest.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function aktest:GetReplicatedProperties()
    return
end
--]]

--[[
function aktest:GetAvailableServerRPCs()
    return
end
--]]

return aktest