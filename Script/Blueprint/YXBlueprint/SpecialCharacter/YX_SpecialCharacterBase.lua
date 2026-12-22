---@class YX_SpecialCharacterBase_C:AActor
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type YX_SpecialCharacterBase_C
local YX_SpecialCharacterBase = {}

local HairSlotTagPrefix = "DissolveHair:"
local BodyTextureParameters = {
    { Source = "BaseColor", Target = "BaseColor_1" },
    { Source = "Normal", Target = "Normal_1" },
    { Source = "RMA", Target = "RMA_1" },
}

local function CreateDissolveMaterial(Character, Original, Template, bHair)
    if not UGCObjectUtility.IsObjectValid(Template) then return nil, "缺少溶解模板" end
    local Material = KismetMaterialLibrary.CreateDynamicMaterialInstance(Character, Template)
    if not UGCObjectUtility.IsObjectValid(Material) then return nil, "动态材质创建失败" end
    if bHair then return Material end

    if not UGCObjectUtility.IsObjectValid(Original) then return nil, "缺少原材质" end
    local Source = KismetMaterialLibrary.CreateDynamicMaterialInstance(Character, Original)
    if not UGCObjectUtility.IsObjectValid(Source) then return nil, "原材质读取失败" end
    for _, Parameter in ipairs(BodyTextureParameters) do
        local Texture = Source:K2_GetTextureParameterValue(Parameter.Source)
        if not UGCObjectUtility.IsObjectValid(Texture) then return nil, "缺少贴图 " .. Parameter.Source end
        Material:SetTextureParameterValue(Parameter.Target, Texture)
    end
    local NoGlow = KismetMathLibrary.MakeColor(0, 0, 0, 0)
    Material:SetVectorParameterValue("DIsColor01", NoGlow)
    Material:SetVectorParameterValue("DIsColor02", NoGlow)
    return Material
end

-- 只在同一角色内复用，避免不同游客的溶解进度互相覆盖。
local function ResolveMaterial(Character, Mesh, Index, Template, bHair, Materials)
    local Original
    if not bHair then Original = Mesh:GetMaterial(Index) end
    for _, Entry in ipairs(Materials) do
        if Entry.bHair == bHair and Entry.Original == Original then return Entry.Material end
    end
    local Material, Error = CreateDissolveMaterial(Character, Original, Template, bHair)
    if not Material then return nil, Error end
    Materials[#Materials + 1] = { Original = Original, Material = Material, bHair = bHair }
    return Material
end

local function CollectDissolveSlots(Character, Mesh, Slots, Materials, BodyTemplate, HairTemplate)
    local Names = Mesh:GetMaterialSlotNames()
    if not Names or Names:Num() == 0 then return true end
    local HairIndex = Mesh:GetMaterialIndex("hair")
    for Index = 0, Names:Num() - 1 do
        local Name = tostring(Names:Get(Index + 1))
        local bHair = Index == HairIndex or Mesh:ComponentHasTag(HairSlotTagPrefix .. Name)
        local Template = BodyTemplate
        if bHair then Template = HairTemplate end
        local Material, Error = ResolveMaterial(Character, Mesh, Index, Template, bHair, Materials)
        if not Material then
            ugcprint(string.format("[Crowd] %s.%s[%s] %s，整个人物保留原材质",
                UGCObjectUtility.GetObjectName(Character), UGCObjectUtility.GetObjectName(Mesh), Name, Error))
            return false
        end
        Slots[#Slots + 1] = { Mesh = Mesh, Index = Index, Material = Material }
    end
    return true
end

-- 所有部位校验通过后再换材质，避免只溶解半个人物。
function YX_SpecialCharacterBase:InitCrowdDissolve(BodyTemplate, HairTemplate, CacheMeshes)
    if UGCGameSystem.IsServer() then return end
    local Slots, Materials = {}, {}
    local MaterialsValid = not CacheMeshes or (BodyTemplate and HairTemplate)
    if CacheMeshes then self.CrowdSkeletalMeshes = {} end
    local Class = UGCObjectUtility.FindClass("SkeletalMeshComponent")
    if not UGCObjectUtility.IsObjectValid(Class) then
        ugcprint("[Crowd] 找不到组件类 SkeletalMeshComponent")
        return
    end
    for _, Mesh in ipairs(UGCActorComponentUtility.GetComponentsByClass(self, Class) or {}) do
        if UGCObjectUtility.IsObjectValid(Mesh) then
            Mesh:SetCastShadow(false)
            Mesh:SetReceivesDecals(false)
            if CacheMeshes then
                self.CrowdSkeletalMeshes[#self.CrowdSkeletalMeshes + 1] = Mesh
            end
            if MaterialsValid then
                MaterialsValid = CollectDissolveSlots(self, Mesh, Slots, Materials, BodyTemplate, HairTemplate)
            end
        end
    end
    if not MaterialsValid then return end
    for _, Slot in ipairs(Slots) do
        Slot.Mesh:SetMaterial(Slot.Index, Slot.Material)
    end
    for _, Entry in ipairs(Materials) do Entry.Original = nil end
    self.CrowdSlots = Materials
end

function YX_SpecialCharacterBase:SetCrowdAnimationInterval(Interval)
    if UGCGameSystem.IsServer() then return end
    if Interval and not self.CrowdMeshIntervals then
        self.CrowdMeshIntervals = {}
        local Meshes = self.CrowdSkeletalMeshes
        if not Meshes then
            local Class = UGCObjectUtility.FindClass("SkeletalMeshComponent")
            Meshes = UGCActorComponentUtility.GetComponentsByClass(self, Class)
        end
        for _, Mesh in ipairs(Meshes or {}) do
            if UGCObjectUtility.IsObjectValid(Mesh) and Mesh:IsComponentTickEnabled() then
                local Original = Mesh:GetComponentTickInterval()
                if Original < Interval then
                    self.CrowdMeshIntervals[#self.CrowdMeshIntervals + 1] = { Mesh = Mesh, Original = Original }
                    Mesh:SetComponentTickInterval(Interval)
                end
            end
        end
    elseif not Interval and self.CrowdMeshIntervals then
        for _, Entry in ipairs(self.CrowdMeshIntervals) do
            if UGCObjectUtility.IsObjectValid(Entry.Mesh) then
                Entry.Mesh:SetComponentTickInterval(Entry.Original)
            end
        end
        self.CrowdMeshIntervals = nil
    end
end

function YX_SpecialCharacterBase:ApplyCrowdDissolve(Body, Hair, bHidden)
    if UGCGameSystem.IsServer() then return end
    if self.CrowdSlots then
        for _, Slot in ipairs(self.CrowdSlots) do
            Slot.Material:SetScalarParameterValue("Dissolve", Slot.bHair and Hair or Body)
        end
    end
    if self.bCrowdHidden ~= bHidden then
        self.bCrowdHidden = bHidden
        self:SetActorHiddenInGame(bHidden)
    end
end

return YX_SpecialCharacterBase
