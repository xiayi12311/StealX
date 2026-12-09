---@class BP_SdfBrush_C:AActor
---@field Capsule UCapsuleComponent
---@field BrushDirectionArrow UArrowComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
local BP_SdfBrush = {}

local collisionTypes = {
    {class="SphereComponent", kind="sphere"},
    {class="CapsuleComponent", kind="capsule"},
    {class="BoxComponent", kind="box"},
}

function BP_SdfBrush:ReceiveBeginPlay()
    local parent = BP_SdfBrush.SuperClass
    if parent and parent.ReceiveBeginPlay then parent.ReceiveBeginPlay(self) end
    self.SdfBrushComponents = {}
    for _, collisionType in ipairs(collisionTypes) do
        local class = UGCObjectUtility.FindClass(collisionType.class)
        for _, component in ipairs(UE.IsValid(class) and UGCActorComponentUtility.GetComponentsByClass(self, class) or {}) do
            self.SdfBrushComponents[#self.SdfBrushComponents + 1] = {component=component, kind=collisionType.kind}
        end
    end
    self:SetActorEnableCollision(false)
end

-- Keep native vector values in the current call and export plain cut coordinates.
function BP_SdfBrush.ScaleVector(vector, scale)
    return {X=vector.X * scale, Y=vector.Y * scale, Z=vector.Z * scale}
end

-- Each component keeps its own world center; the multiplier changes only its dimensions.
function BP_SdfBrush:GetBrushShapes(multiplier)
    local shapes = {}
    for _, entry in ipairs(self.SdfBrushComponents or {}) do
        local component = entry.component
        if UE.IsValid(component) then
            local shape = {center=BP_SdfBrush.ScaleVector(component:K2_GetComponentLocation(), 1)}
            if entry.kind == "box" then
                local extent = BP_SdfBrush.ScaleVector(component:GetScaledBoxExtent(), multiplier)
                shape.boxAxes = {
                    BP_SdfBrush.ScaleVector(component:GetForwardVector(), extent.X),
                    BP_SdfBrush.ScaleVector(component:GetRightVector(), extent.Y),
                    BP_SdfBrush.ScaleVector(component:GetUpVector(), extent.Z),
                }
            elseif entry.kind == "capsule" then
                shape.radius = component:GetScaledCapsuleRadius() * multiplier
                -- The segment stops at the center of each cap.
                local halfLength = component:GetScaledCapsuleHalfHeight_WithoutHemisphere() * multiplier
                shape.halfAxis = BP_SdfBrush.ScaleVector(component:GetUpVector(), halfLength)
            else
                shape.radius = component:GetScaledSphereRadius() * multiplier
            end
            shapes[#shapes + 1] = shape
        end
    end
    return shapes
end

function BP_SdfBrush:UpdateSdfBrushPose(hitPoint, hitNormal)
    self:K2_SetActorLocation(Vector.New(hitPoint.X, hitPoint.Y, hitPoint.Z))
    local bHasDirection = false
    if hitNormal then
        local x, y, z = hitNormal.X, hitNormal.Y, hitNormal.Z
        local lengthSquared = x * x + y * y + z * z
        bHasDirection = lengthSquared > 0 and lengthSquared < math.huge
        if bHasDirection then
            local inward = Vector.New(-x, -y, -z)
            self:K2_SetActorRotation(UGCMathUtility.MakeRotFromX(inward), false)
        end
    end
    local arrow = self.BrushDirectionArrow
    if UE.IsValid(arrow) then arrow:SetVisibility(bHasDirection, false, false) end
end

function BP_SdfBrush:ApplyToTerrain(terrain, hitPoint, hitNormal, multiplier, swing, vertexDamage, profile)
    if not UGCGameSystem.IsServer() or not self:HasAuthority() then return false end
    if not UE.IsValid(terrain) or not hitPoint then return false end
    self:UpdateSdfBrushPose(hitPoint, hitNormal)
    return terrain:SubtractBrush(self:GetBrushShapes(multiplier or 1), hitPoint, hitNormal, swing, vertexDamage, profile)
end

return BP_SdfBrush
