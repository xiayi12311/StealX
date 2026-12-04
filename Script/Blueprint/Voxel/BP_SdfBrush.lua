---@class BP_SdfBrush_C:AActor
---@field BrushSphere USphereComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
local BP_SdfBrush = {}

function BP_SdfBrush:ReceiveBeginPlay()
    local parent = BP_SdfBrush.SuperClass
    if parent and parent.ReceiveBeginPlay then parent.ReceiveBeginPlay(self) end
    local class = UGCObjectUtility.FindClass("SphereComponent")
    local components = class and UGCActorComponentUtility.GetComponentsByClass(self, class) or {}
    self.SdfBrushShape = components[1]
    self:SetActorEnableCollision(false)
end

function BP_SdfBrush:ApplyToTerrain(terrain, hitPoint)
    if not self:HasAuthority() or not UE.IsValid(terrain) or not hitPoint
        or not UE.IsValid(self.SdfBrushShape) then return false end
    self:K2_SetActorLocation(Vector.New(hitPoint.X, hitPoint.Y, hitPoint.Z))
    return terrain:SubtractSphere(hitPoint, self.SdfBrushShape:GetScaledSphereRadius())
end

return BP_SdfBrush
