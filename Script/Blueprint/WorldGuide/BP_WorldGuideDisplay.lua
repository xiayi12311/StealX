---@class BP_WorldGuideDisplay_C:AActor
---@field GuideMaterialSource UWidgetComponent
---@field PathMarker40 UStaticMeshComponent
---@field PathMarker39 UStaticMeshComponent
---@field PathMarker38 UStaticMeshComponent
---@field PathMarker37 UStaticMeshComponent
---@field PathMarker36 UStaticMeshComponent
---@field PathMarker35 UStaticMeshComponent
---@field PathMarker34 UStaticMeshComponent
---@field PathMarker33 UStaticMeshComponent
---@field PathMarker32 UStaticMeshComponent
---@field PathMarker31 UStaticMeshComponent
---@field PathMarker30 UStaticMeshComponent
---@field PathMarker29 UStaticMeshComponent
---@field PathMarker28 UStaticMeshComponent
---@field PathMarker27 UStaticMeshComponent
---@field PathMarker26 UStaticMeshComponent
---@field PathMarker25 UStaticMeshComponent
---@field PathMarker24 UStaticMeshComponent
---@field PathMarker23 UStaticMeshComponent
---@field PathMarker22 UStaticMeshComponent
---@field PathMarker21 UStaticMeshComponent
---@field PathMarker20 UStaticMeshComponent
---@field PathMarker19 UStaticMeshComponent
---@field PathMarker18 UStaticMeshComponent
---@field PathMarker17 UStaticMeshComponent
---@field PathMarker16 UStaticMeshComponent
---@field PathMarker15 UStaticMeshComponent
---@field PathMarker14 UStaticMeshComponent
---@field PathMarker13 UStaticMeshComponent
---@field PathMarker12 UStaticMeshComponent
---@field PathMarker11 UStaticMeshComponent
---@field PathMarker10 UStaticMeshComponent
---@field PathMarker9 UStaticMeshComponent
---@field PathMarker8 UStaticMeshComponent
---@field PathMarker7 UStaticMeshComponent
---@field PathMarker6 UStaticMeshComponent
---@field PathMarker5 UStaticMeshComponent
---@field PathMarker4 UStaticMeshComponent
---@field PathMarker3 UStaticMeshComponent
---@field PathMarker2 UStaticMeshComponent
---@field MarkerTemplate UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type BP_WorldGuideDisplay_C
local BP_WorldGuideDisplay = {}

--[[
function BP_WorldGuideDisplay:ReceiveBeginPlay()
    BP_WorldGuideDisplay.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_WorldGuideDisplay:ReceiveTick(DeltaTime)
    BP_WorldGuideDisplay.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_WorldGuideDisplay:ReceiveEndPlay()
    BP_WorldGuideDisplay.SuperClass.ReceiveEndPlay(self)
end
--]]

--[[
function BP_WorldGuideDisplay:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_WorldGuideDisplay:GetAvailableServerRPCs()
    return
end
--]]

return BP_WorldGuideDisplay