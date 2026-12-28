---@class YXMaterialTransitionComponent_C:ActorComponent
--Edit Below--
local YXMaterialTransitionComponent = {}
local Transition = YXMaterialTransitionComponent

local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local MaterialPath = "Asset/Art/Room/Materials/Dissolve/MI_Dissolve_inst.MI_Dissolve_inst"
local Curve = {
    DissolveVisible = -0.10,            -- 覆盖材质完全显现时的溶解参数（无单位），须与材质的可见端点匹配。
    DissolveInterval = 1 / 30,          -- 材质过渡的刷新间隔（秒）。1/30 表示每秒约 30 次，总时长由数据表控制。
    DissolveHidden = 1.36,              -- 覆盖材质完全隐藏时的溶解参数（无单位），须与材质的隐藏端点匹配。
    DissolveBreak = 0.10,               -- 从显现到隐藏的分段位置（比例，严格大于 0 且小于 1）。调大可拉长第一段。
    DissolveFirstGain = 0.14,           -- 第一段从可见端点开始的参数增量（无单位），调大可加快前段溶解。
    DissolveSecondBase = 0.04,          -- 第二段起始参数（无单位）。希望过渡连续时，设为可见端点与第一段增量之和。
    DissolveSecondGain = 0.58,          -- 第二段的参数增量（无单位），调大可加快后段溶解。完全隐藏时使用隐藏端点。
}
local Visible, Hidden = Curve.DissolveVisible, Curve.DissolveHidden

--- 直接设置目标材质。
--- 执行端：仅客户端
---@param Material UMaterialInterface 目标材质
---@return boolean 是否应用成功
function Transition:ApplyDirectMaterial(Material)
    if UGCGameSystem.IsServer() then return false end
    local Owner = self:GetOwner()
    if not UE.IsValid(Owner) or not UE.IsValid(Owner.StaticMesh) then return false end
    self:Reset()
    local Mesh = Owner.StaticMesh
    self.DirectMesh, self.OriginalMaterial = Mesh, Mesh:GetMaterial(0)
    self.DirectMaterial = Material
    Mesh:SetMaterial(0, Material)
    return true
end

--- 按材质编号播放过渡。
--- 执行端：仅客户端
---@param MaterialID number 材质配置编号
---@return boolean|nil 直接设置材质时返回应用结果
function Transition:PlayByID(MaterialID)
    if UGCGameSystem.IsServer() then return end
    local Row = GameData.GetTreasureTrait(MaterialID)
    local Direct = GameData.GetDirectMaterial(Row)
    if Direct then return self:ApplyDirectMaterial(Direct) end
    self:Reset()
    if MaterialID == 0 then return end
    self:PlayConfig(Row, MaterialID)
end

-- 成品变异传入独立表行；天然词条仍使用自己的时长、停留和循环配置。
--- 播放后天变异材质效果。
--- 执行端：仅客户端
---@param Row table 对应的数据表配置行
---@return boolean 是否成功应用材质或创建叠加层
function Transition:PlayMutation(Row)
    if UGCGameSystem.IsServer() then return false end
    local Direct = GameData.GetDirectMaterial(Row)
    if Direct then return self:ApplyDirectMaterial(Direct) end
    if not GameData.GetTraitTextures(Row) then return false end
    self:Reset()
    self:PlayConfig(Row, Row.MutationID, true)
    return UE.IsValid(self.Overlay)
end

--- 按配置播放材质过渡。
--- 执行端：仅客户端
---@param Config table 材质过渡配置
---@param MaterialID number 材质配置编号
---@param bMutation boolean 是否使用后天变异材质
function Transition:PlayConfig(Config, MaterialID, bMutation)
    if UGCGameSystem.IsServer() then return end
    local BaseColor, Normal, RMA = GameData.GetTraitTextures(Config)
    if not BaseColor or not Config.Duration or Config.Duration < 0
        or not Config.HoldTime or Config.HoldTime < 0 then
        ugcprint("[YXMaterialTransitionComponent] invalid config id=" .. tostring(MaterialID))
        return
    end
    self.Config = Config
    if bMutation then
        self.OverridePath = GameData.TreasureAssetPath(Config.OverrideMaterial)
    end
    self.BaseTexture = BaseColor
    self.NormalTexture = Normal
    self.RMATexture = RMA
    self:Play(self.Config.bLoop == true)
end

--- 创建过渡叠加层。
--- 执行端：仅客户端
---@return UMaterialInstanceDynamic|nil 叠加层使用的动态材质实例
function Transition:CreateOverlay()
    if UGCGameSystem.IsServer() then return end
    local Material = GameData.LoadTreasureAsset(self.OverridePath or UGCGameSystem.GetUGCResourcesFullPath(MaterialPath))
    if not UE.IsValid(Material) then return end
    local Overlay = KismetMaterialLibrary.CreateDynamicMaterialInstance(self, Material)
    if not UE.IsValid(Overlay) then return end
    Overlay:SetTextureParameterValue("BaseColor_1", self.BaseTexture)
    if UE.IsValid(self.NormalTexture) then
        Overlay:SetTextureParameterValue("Normal_1", self.NormalTexture)
    end
    if UE.IsValid(self.RMATexture) then
        Overlay:SetTextureParameterValue("RMA_1", self.RMATexture)
    end
    Overlay:SetScalarParameterValue("Dissolve", Hidden)
    return Overlay
end

-- 0 显示原外观，1 完全覆盖。沿用预览模板的非线性溶解区间。
--- 应用材质过渡进度。
--- 执行端：仅客户端
---@param Progress number 过渡进度（0 到 1）
function Transition:ApplyProgress(Progress)
    if UGCGameSystem.IsServer() then return end
    self.Progress = math.max(0, math.min(1, Progress))
    local Amount = 1 - self.Progress
    local Value
    if Amount <= 0 then
        Value = Visible
    elseif Amount >= 1 then
        Value = Hidden
    elseif Amount < Curve.DissolveBreak then
        Value = Visible + Curve.DissolveFirstGain * Amount / Curve.DissolveBreak
    else
        Value = Curve.DissolveSecondBase + Curve.DissolveSecondGain * (Amount - Curve.DissolveBreak) / (1 - Curve.DissolveBreak)
    end
    if self.LastValue ~= Value then
        self.Overlay:SetScalarParameterValue("Dissolve", Value)
        self.LastValue = Value
    end
end

--- 停止材质过渡。
--- 执行端：仅客户端
function Transition:Stop()
    if UGCGameSystem.IsServer() then return end
    if self.Timer then
        UGCGameSystem.ClearTimer(self, self.Timer)
        self.Timer = nil
        self.TimerDelegate = nil
    end
end

--- 释放叠加层。
--- 执行端：仅客户端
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

--- 还原初始材质状态。
--- 执行端：仅客户端
function Transition:Reset()
    if UGCGameSystem.IsServer() then return end
    self:ReleaseOverlay()
    local Mesh = self.DirectMesh
    if UE.IsValid(Mesh) and Mesh:GetMaterial(0) == self.DirectMaterial then
        Mesh:SetMaterial(0, self.OriginalMaterial)
    end
    self.DirectMesh, self.DirectMaterial, self.OriginalMaterial = nil, nil, nil
    self.Config = nil
    self.OverridePath = nil
    self.BaseTexture = nil
    self.NormalTexture = nil
    self.RMATexture = nil
end

--- 准备材质过渡资源。
--- 执行端：仅客户端
---@return boolean 是否准备完成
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

--- 设置过渡进度。
--- 执行端：仅客户端
---@param Progress number 过渡进度（0 到 1）
function Transition:SetProgress(Progress)
    if UGCGameSystem.IsServer() then return end
    self:Stop()
    if self:Prepare() then self:ApplyProgress(Progress) end
end

--- 启动正向或反向过渡。
--- 执行端：仅客户端
---@param bReverse boolean 是否反向播放
---@param bLoop boolean|nil 是否循环播放
function Transition:StartTransition(bReverse, bLoop)
    if UGCGameSystem.IsServer() then return end
    self:Stop()
    if not self:Prepare() then return end
    local Duration = self.Config.Duration
    local Half = Duration + self.Config.HoldTime
    -- 瞬切时直接到达目标。只有配置了停留时间的循环才需要继续切换。
    local Start = self.Progress or (bReverse and 1 or 0)
    if Duration == 0 then Start = bReverse and 0 or 1 end
    self:ApplyProgress(Start)
    if Duration == 0 and (not bLoop or Half == 0) then return end
    local StartTime = UGCGameSystem.GetTimeSeconds(self)
    self.Timer, self.TimerDelegate = UGCGameSystem.SetTimer(self, function()
        if not UE.IsValid(self) then return end
        if not UE.IsValid(self.TargetMesh) or not UE.IsValid(self.Overlay)
            or self.TargetMesh:GetOverlayMaterial() ~= self.Overlay then
            self:Reset()
            return
        end
        if Duration == 0 then
            self:ApplyProgress(1 - self.Progress)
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
    end, Duration == 0 and Half or Curve.DissolveInterval, true)
end

--- 正向播放材质过渡。
--- 执行端：仅客户端
---@param bLoop boolean|nil 是否循环播放
function Transition:Play(bLoop)
    if UGCGameSystem.IsServer() then return end
    self:StartTransition(false, bLoop)
end

--- 反向播放材质过渡。
--- 执行端：仅客户端
---@param bLoop boolean|nil 是否循环播放
function Transition:Reverse(bLoop)
    if UGCGameSystem.IsServer() then return end
    self:StartTransition(true, bLoop)
end

--- 结束时清理过渡资源。
--- 执行端：双端可用
function Transition:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then self:Reset() end
    YXMaterialTransitionComponent.SuperClass.ReceiveEndPlay(self)
end

return YXMaterialTransitionComponent
