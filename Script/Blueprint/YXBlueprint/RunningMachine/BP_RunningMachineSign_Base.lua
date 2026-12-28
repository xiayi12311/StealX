---@class BP_RunningMachineSign_Base_C:AActor
---@field Widget UWidgetComponent
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
local BP_RunningMachineSign_Base = {}

-- 旧地图仍有独立立牌实例。升级入口已移到跑步机，旧实例不再显示或参与碰撞。
function BP_RunningMachineSign_Base:ReceiveBeginPlay()
    BP_RunningMachineSign_Base.SuperClass.ReceiveBeginPlay(self)
    self:SetActorHiddenInGame(true)
    self:SetActorEnableCollision(false)
end

return BP_RunningMachineSign_Base
