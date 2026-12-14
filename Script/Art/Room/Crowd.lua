---@class Crowd_C:AActor
---@field SkeletalMesh4 USkeletalMeshComponent
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field SkeletalMesh USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
local Crowd = {}

local VisibleSeconds = 1.5
local HiddenSeconds = 0.8
local VisibleDissolve = -0.10
local HiddenDissolve = 1.36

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

    for _, Slot in ipairs(State.Slots) do
        Slot.Material:SetScalarParameterValue("Dissolve", Slot.bIsHair and HairAmount or BodyAmount)
    end

    local bIsVisible = Progress < 1
    if State.bIsVisible ~= bIsVisible then
        State.bIsVisible = bIsVisible
        State.Mesh:SetVisibility(bIsVisible, false, false)
    end
end

-- Used only by this blueprint. Prepare every material before replacing any of the mesh slots.
function Crowd:CreateDissolveState(Mesh, BodyTemplate, HairTemplate)
    local State = {
        Mesh = Mesh, Slots = {}, Clock = 0, bIsVisible = true,
        OutSeconds = math.max(0.05, self.DissolveOutSeconds),
        InSeconds = math.max(0.05, self.DissolveInSeconds),
    }
    local HairIndex = Mesh:GetMaterialIndex("hair")
    if HairIndex < 0 then return nil end

    local NoGlow = KismetMathLibrary.MakeColor(0, 0, 0, 0)
    local SlotNames = Mesh:GetMaterialSlotNames()
    for Index = 0, SlotNames:Num() - 1 do
        local bIsHair = Index == HairIndex
        local Material = KismetMaterialLibrary.CreateDynamicMaterialInstance(self, bIsHair and HairTemplate or BodyTemplate)
        if not UE.IsValid(Material) then return nil end

        if not bIsHair then
            local Original = Mesh:GetMaterial(Index)
            if not UE.IsValid(Original) then return nil end
            local Source = KismetMaterialLibrary.CreateDynamicMaterialInstance(self, Original)
            if not UE.IsValid(Source) then return nil end
            for _, Parameter in ipairs(BodyTextureParameters) do
                local Texture = Source:K2_GetTextureParameterValue(Parameter.Source)
                if not UE.IsValid(Texture) then return nil end
                Material:SetTextureParameterValue(Parameter.Target, Texture)
            end
            Material:SetVectorParameterValue("DIsColor01", NoGlow)
            Material:SetVectorParameterValue("DIsColor02", NoGlow)
        end

        State.Slots[#State.Slots + 1] = { Index = Index, Material = Material, bIsHair = bIsHair }
    end
    return State
end

function Crowd:ReceiveBeginPlay()
    if UGCGameSystem.IsServer() then
        self:SetActorTickEnabled(false)
        return
    end
    Crowd.SuperClass.ReceiveBeginPlay(self)
    local Mesh = self.SkeletalMesh
    local Materials = self.DissolveMaterial
    if self.bLoopDissolvePreview ~= true or not UE.IsValid(Mesh) or Materials:Num() ~= 2 then
        self:SetActorTickEnabled(false)
        return
    end

    local BodyTemplate = Materials:Get(1)
    local HairTemplate = Materials:Get(2)
    if not UE.IsValid(BodyTemplate) or not UE.IsValid(HairTemplate) then
        self:SetActorTickEnabled(false)
        return
    end

    local State = self:CreateDissolveState(Mesh, BodyTemplate, HairTemplate)
    if not State then
        self:SetActorTickEnabled(false)
        print("[CrowdDissolve] Cannot prepare the masked preview materials")
        return
    end

    self.DissolveState = State
    self:UpdateDissolveProgress(0)
    for _, Slot in ipairs(State.Slots) do
        Mesh:SetMaterial(Slot.Index, Slot.Material)
    end
    self:SetActorTickEnabled(true)
    print(string.format("[CrowdDissolve] Masked preview started with %d slots", #State.Slots))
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
