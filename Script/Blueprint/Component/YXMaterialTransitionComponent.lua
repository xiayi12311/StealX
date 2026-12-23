---@class YXMaterialTransitionComponent_C:ActorComponent
--Edit Below--
local YXMaterialTransitionComponent = {}
local Transition = YXMaterialTransitionComponent

local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local MaterialPath = "Asset/Art/Room/Materials/Dissolve/MI_Dissolve_inst.MI_Dissolve_inst"
local Visible, Hidden = -0.10, 1.36

function Transition:PlayByID(MaterialID)
    if UGCGameSystem.IsServer() then return end
    self:Reset()
    if MaterialID == 0 then return end
    local Config = GameData.GetTreasureTrait(MaterialID)
    local Texture = GameData.GetTraitTexture(Config)
    if not Texture or not Config.Duration or Config.Duration <= 0
        or not Config.HoldTime or Config.HoldTime < 0 then
        ugcprint("[YXMaterialTransitionComponent] invalid config id=" .. tostring(MaterialID))
        return
    end
    self.Config = Config
    self.BaseTexture = Texture
    self:Play(Config.bLoop)
end

function Transition:CreateOverlay()
    if UGCGameSystem.IsServer() then return end
    local Material = GameData.LoadTreasureAsset(UGCGameSystem.GetUGCResourcesFullPath(MaterialPath))
    if not UE.IsValid(Material) then return end
    local Overlay = KismetMaterialLibrary.CreateDynamicMaterialInstance(self, Material)
    if not UE.IsValid(Overlay) then return end
    Overlay:SetTextureParameterValue("BaseColor_1", self.BaseTexture)
    Overlay:SetScalarParameterValue("Dissolve", Hidden)
    return Overlay
end

-- 0 显示原外观，1 完全覆盖。沿用预览模板的非线性溶解区间。
function Transition:ApplyProgress(Progress)
    if UGCGameSystem.IsServer() then return end
    self.Progress = math.max(0, math.min(1, Progress))
    local Amount = 1 - self.Progress
    local Value
    if Amount <= 0 then
        Value = Visible
    elseif Amount >= 1 then
        Value = Hidden
    elseif Amount < 0.10 then
        Value = Visible + 0.14 * Amount / 0.10
    else
        Value = 0.04 + 0.58 * (Amount - 0.10) / 0.90
    end
    if self.LastValue ~= Value then
        self.Overlay:SetScalarParameterValue("Dissolve", Value)
        self.LastValue = Value
    end
end

function Transition:Stop()
    if UGCGameSystem.IsServer() then return end
    if self.Timer then
        UGCGameSystem.ClearTimer(self, self.Timer)
        self.Timer = nil
        self.TimerDelegate = nil
    end
end

function Transition:ReleaseOverlay()
    if UGCGameSystem.IsServer() then return end
    self:Stop()
    local Mesh = self.TargetMesh
    if UE.IsValid(Mesh) and UE.IsValid(self.Overlay) and Mesh:GetOverlayMaterial() == self.Overlay then
        Mesh:SetOverlayMaterial(nil)
        if not self.bWasEnabled then Mesh:SetUseOverlayMaterials(false) end
    end
    self.TargetMesh = nil
    self.Overlay = nil
    self.LastValue = nil
    self.Progress = nil
end

function Transition:Reset()
    if UGCGameSystem.IsServer() then return end
    self:ReleaseOverlay()
    self.Config = nil
    self.BaseTexture = nil
end

function Transition:Prepare()
    if UGCGameSystem.IsServer() then return false end
    if not self.Config then return false end
    local Owner = self:GetOwner()
    if not UE.IsValid(Owner) then return false end
    local Mesh = Owner.StaticMesh
    if not UE.IsValid(Mesh) then
        ugcprint("[YXMaterialTransitionComponent] missing StaticMesh owner=" .. tostring(Owner))
        return false
    end
    if UE.IsValid(self.Overlay) and self.TargetMesh == Mesh and Mesh:GetOverlayMaterial() == self.Overlay then
        return true
    end
    self:ReleaseOverlay()
    if UE.IsValid(Mesh:GetOverlayMaterial()) or Mesh:GetUseIndexedOverlayMaterials() then
        ugcprint("[YXMaterialTransitionComponent] overlay occupied owner=" .. tostring(Owner))
        return false
    end
    local Overlay = self:CreateOverlay()
    if not UE.IsValid(Overlay) then
        ugcprint("[YXMaterialTransitionComponent] failed to create overlay owner=" .. tostring(Owner)
            .. " material=" .. MaterialPath)
        return false
    end
    self.TargetMesh = Mesh
    self.Overlay = Overlay
    self.bWasEnabled = Mesh:GetUseOverlayMaterials()
    Mesh:SetOverlayMaterial(Overlay)
    if not self.bWasEnabled then Mesh:SetUseOverlayMaterials(true) end
    return true
end

function Transition:SetProgress(Progress)
    if UGCGameSystem.IsServer() then return end
    self:Stop()
    if self:Prepare() then self:ApplyProgress(Progress) end
end

function Transition:StartTransition(bReverse, bLoop)
    if UGCGameSystem.IsServer() then return end
    self:Stop()
    if not self:Prepare() then return end
    local Duration = self.Config.Duration
    local Half = Duration + self.Config.HoldTime
    local Start = self.Progress or (bReverse and 1 or 0)
    local StartTime = UGCGameSystem.GetTimeSeconds(self)
    self:ApplyProgress(Start)
    self.Timer, self.TimerDelegate = UGCGameSystem.SetTimer(self, function()
        if not UE.IsValid(self) then return end
        if not UE.IsValid(self.TargetMesh) or not UE.IsValid(self.Overlay)
            or self.TargetMesh:GetOverlayMaterial() ~= self.Overlay then
            self:Reset()
            return
        end
        local Elapsed = UGCGameSystem.GetTimeSeconds(self) - StartTime
        local Offset = (bReverse and 1 - Start or Start) * Duration + Elapsed
        if bLoop then
            local Phase = Offset % (2 * Half)
            Offset = Phase < Half and Phase or Duration - (Phase - Half)
        elseif Offset >= Duration then
            self:Stop()
        end
        local Progress = Offset / Duration
        self:ApplyProgress(bReverse and 1 - Progress or Progress)
    end, 1 / 30, true)
end

function Transition:Play(bLoop)
    if UGCGameSystem.IsServer() then return end
    self:StartTransition(false, bLoop)
end

function Transition:Reverse(bLoop)
    if UGCGameSystem.IsServer() then return end
    self:StartTransition(true, bLoop)
end

function Transition:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then self:Reset() end
    YXMaterialTransitionComponent.SuperClass.ReceiveEndPlay(self)
end

return YXMaterialTransitionComponent
