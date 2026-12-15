---@class Crowd_C:AActor
---@field Position_05 USceneComponent
---@field Position_04 USceneComponent
---@field Position_03 USceneComponent
---@field Position_02 USceneComponent
---@field Position_01 USceneComponent
---@field ChildActor UChildActorComponent
---@field SkeletalMesh4 USkeletalMeshComponent
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field SkeletalMesh USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field bLoopDissolvePreview bool
---@field DissolveOutSeconds float
---@field DissolveInSeconds float
---@field DissolveMaterial ULuaArrayHelper<UObject>
--Edit Below--
local Crowd = {}

local VisibleSeconds = 1.5
local HiddenSeconds = 0.8
local VisibleDissolve = -0.10
local HiddenDissolve = 1.36
local EndBlendStart = 0.75
local EndBlendFinish = 0.98
local DissolveTargetTag = "DissolveTarget"
local HairSlotTagPrefix = "DissolveHair:"
local ExistingMeshFields = { "SkeletalMesh", "SkeletalMesh1", "SkeletalMesh2", "SkeletalMesh3", "SkeletalMesh4" }

local BodyTextureParameters = {
    { Source = "BaseColor", Target = "BaseColor_1" },
    { Source = "Normal", Target = "Normal_1" },
    { Source = "RMA", Target = "RMA_1" },
}

-- Used only by this blueprint. Match the body and hair visibility ranges to the same playback progress.
function Crowd:UpdateDissolveProgress(Progress)
    local State = self.DissolveState
    if State.Progress == Progress then return end
    State.Progress = Progress

    local BodyAmount
    local HairAmount
    if Progress >= 1 then
        BodyAmount = HiddenDissolve
        HairAmount = HiddenDissolve
    else
        if Progress <= 0.10 then
            BodyAmount = VisibleDissolve + 0.14 * (Progress / 0.10)
        else
            BodyAmount = 0.04 + 0.58 * ((Progress - 0.10) / 0.90)
        end
        if Progress <= 0.25 then
            HairAmount = VisibleDissolve + 0.273 * (Progress / 0.25)
        else
            HairAmount = 0.173 + 0.27 * (Progress - 0.25)
        end
    end

    local bIsVisible = Progress < 1
    local EndAlpha = math.min(1, math.max(0, (Progress - EndBlendStart) / (EndBlendFinish - EndBlendStart)))
    for _, Target in ipairs(State.Targets) do
        local TargetBody, TargetHair = BodyAmount, HairAmount
        if Target.bBlendDissolveEnd and EndAlpha > 0 then
            -- Finish the mask before the mesh visibility changes.
            TargetBody = BodyAmount + (HiddenDissolve - BodyAmount) * EndAlpha
            TargetHair = HairAmount + (HiddenDissolve - HairAmount) * EndAlpha
        end
        for _, Slot in ipairs(Target.Slots) do
            Slot.Material:SetScalarParameterValue("Dissolve", Slot.bIsHair and TargetHair or TargetBody)
        end
        if Target.bIsVisible ~= bIsVisible then
            Target.bIsVisible = bIsVisible
            Target.Mesh:SetVisibility(bIsVisible, false, false)
        end
    end
end

-- Used only by this blueprint. Validate all slots on this mesh before assigning any materials.
function Crowd:CreateDissolveTarget(Mesh, BodyTemplate, HairTemplate)
    local Target = { Mesh = Mesh, Slots = {}, bBlendDissolveEnd = Mesh == self.SkeletalMesh1 }
    local HairIndex = Mesh:GetMaterialIndex("hair")
    local SlotNames = Mesh:GetMaterialSlotNames()
    local SlotCount = SlotNames:Num()
    if SlotCount == 0 then return nil, "mesh has no material slots" end

    local NoGlow = KismetMathLibrary.MakeColor(0, 0, 0, 0)
    for Index = 0, SlotCount - 1 do
        local SlotName = tostring(SlotNames:Get(Index + 1))
        local bIsHair = Index == HairIndex or Mesh:ComponentHasTag(HairSlotTagPrefix .. SlotName)
        if bIsHair and not UE.IsValid(HairTemplate) then
            return nil, string.format("slot %s has no hair dissolve material", SlotName)
        end
        local Template = bIsHair and HairTemplate or BodyTemplate
        local Material = KismetMaterialLibrary.CreateDynamicMaterialInstance(self, Template)
        if not UE.IsValid(Material) then
            return nil, string.format("could not create the dissolve material for slot %s", SlotName)
        end

        if not bIsHair then
            local Original = Mesh:GetMaterial(Index)
            if not UE.IsValid(Original) then
                return nil, string.format("slot %s has no source material", SlotName)
            end
            local Source = KismetMaterialLibrary.CreateDynamicMaterialInstance(self, Original)
            if not UE.IsValid(Source) then
                return nil, string.format("could not read the source material for slot %s", SlotName)
            end
            for _, Parameter in ipairs(BodyTextureParameters) do
                local Texture = Source:K2_GetTextureParameterValue(Parameter.Source)
                if not UE.IsValid(Texture) then
                    return nil, string.format("slot %s has no %s texture", SlotName, Parameter.Source)
                end
                Material:SetTextureParameterValue(Parameter.Target, Texture)
            end
            Material:SetVectorParameterValue("DIsColor01", NoGlow)
            Material:SetVectorParameterValue("DIsColor02", NoGlow)
        end

        Target.Slots[#Target.Slots + 1] = { Index = Index, Material = Material, bIsHair = bIsHair }
    end
    return Target
end

-- Used only by this blueprint. Include legacy meshes until an existing component opts in.
function Crowd:GetDissolveMeshes(MeshClass)
    local TaggedMeshes = UGCActorComponentUtility.GetComponentsByTag(self, MeshClass, DissolveTargetTag) or {}
    local Meshes = {}
    local SeenMeshes = {}

    local function AddMesh(Mesh)
        if UE.IsValid(Mesh) and not SeenMeshes[Mesh] then
            SeenMeshes[Mesh] = true
            Meshes[#Meshes + 1] = Mesh
        end
    end

    for _, Mesh in ipairs(TaggedMeshes) do
        AddMesh(Mesh)
    end
    for _, Field in ipairs(ExistingMeshFields) do
        local Mesh = self[Field]
        if UE.IsValid(Mesh) and Mesh:ComponentHasTag(DissolveTargetTag) then
            return Meshes
        end
    end
    for _, Field in ipairs(ExistingMeshFields) do
        AddMesh(self[Field])
    end
    return Meshes
end

function Crowd:ReceiveBeginPlay()
    if UGCGameSystem.IsServer() then
        self:SetActorTickEnabled(false)
        return
    end
    Crowd.SuperClass.ReceiveBeginPlay(self)
    local Materials = self.DissolveMaterial
    if self.bLoopDissolvePreview ~= true or Materials:Num() < 1 then
        self:SetActorTickEnabled(false)
        return
    end

    local BodyTemplate = Materials:Get(1)
    local HairTemplate = Materials:Num() >= 2 and Materials:Get(2) or nil
    local MeshClass = UE.LoadClass("/Script/Engine.SkeletalMeshComponent")
    if not UE.IsValid(BodyTemplate) or not UE.IsValid(MeshClass) then
        self:SetActorTickEnabled(false)
        ugcprint("[CrowdDissolve] Cannot resolve the body material or skeletal mesh class")
        return
    end

    local Targets = {}
    local SlotCount = 0
    for _, Mesh in ipairs(self:GetDissolveMeshes(MeshClass)) do
        if UE.IsValid(Mesh) then
            local Target, Reason = self:CreateDissolveTarget(Mesh, BodyTemplate, HairTemplate)
            if Target then
                Targets[#Targets + 1] = Target
                SlotCount = SlotCount + #Target.Slots
            else
                ugcprint(string.format("[CrowdDissolve] %s: %s", UE.GetName(Mesh), Reason))
            end
        end
    end
    if #Targets == 0 then
        self:SetActorTickEnabled(false)
        ugcprint("[CrowdDissolve] No tagged skeletal meshes are ready")
        return
    end

    self.DissolveState = {
        Targets = Targets,
        Clock = 0,
        OutSeconds = math.max(0.05, self.DissolveOutSeconds),
        InSeconds = math.max(0.05, self.DissolveInSeconds),
    }
    self:UpdateDissolveProgress(0)
    for _, Target in ipairs(Targets) do
        for _, Slot in ipairs(Target.Slots) do
            Target.Mesh:SetMaterial(Slot.Index, Slot.Material)
        end
    end
    self:SetActorTickEnabled(true)
    ugcprint(string.format("[CrowdDissolve] Masked preview started with %d meshes and %d slots", #Targets, SlotCount))
end

function Crowd:ReceiveTick(DeltaSeconds)
    if UGCGameSystem.IsServer() then return end
    local State = self.DissolveState
    if not State then return end

    local FadeOutEnd = VisibleSeconds + State.OutSeconds
    local HiddenEnd = FadeOutEnd + HiddenSeconds
    local Clock = (State.Clock + DeltaSeconds) % (HiddenEnd + State.InSeconds)
    State.Clock = Clock
    local Progress = 0
    if Clock >= HiddenEnd then
        Progress = 1 - (Clock - HiddenEnd) / State.InSeconds
    elseif Clock >= FadeOutEnd then
        Progress = 1
    elseif Clock >= VisibleSeconds then
        Progress = (Clock - VisibleSeconds) / State.OutSeconds
    end
    self:UpdateDissolveProgress(Progress)
end

function Crowd:ReceiveEndPlay(Reason)
    self.DissolveState = nil
    Crowd.SuperClass.ReceiveEndPlay(self, Reason)
end

return Crowd
