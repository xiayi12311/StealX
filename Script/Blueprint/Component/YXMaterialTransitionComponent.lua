---@class YXMaterialTransitionComponent_C:ActorComponent
--Edit Below--
local YXMaterialTransitionComponent = {}
local Transition = YXMaterialTransitionComponent

local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local MaterialPath = "Asset/Art/Room/Materials/Dissolve/MI_Dissolve_inst.MI_Dissolve_inst"
local DissolveInterval = 1 / 30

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

-- 与成品模型共用外观下标，从重载前的款式材质中读取 Albedo。
function Transition:GetTreasureBaseTexture()
    if UGCGameSystem.IsServer() then return end
    local Owner = self:GetOwner()
    local Data = UE.IsValid(Owner) and Owner.TreasureAppearance
    if not Data then return end
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    local Config = Index and Index.ByType[Data.TypeID]
    local Slot = GameData.TreasureAppearanceIndex(Config, false, Data.Hidden)
    local Path = GameData.TreasureArrayItem(Config and Config.TexturePath, Slot)
    local Material = GameData.LoadTreasureAsset(GameData.TreasureAssetPath(Path))
    if UE.IsValid(Material) then
        local Source = KismetMaterialLibrary.CreateDynamicMaterialInstance(self, Material)
        if UE.IsValid(Source) then return Source:K2_GetTextureParameterValue("Albedo") end
    end
end

--- 天然词条可同时重载槽 0 和使用覆盖层。返回是否重载了槽 0，供彩虹效果判定。
function Transition:PlayByID(MaterialID)
    if UGCGameSystem.IsServer() then return false end
    return self:ApplyMaterialRow(GameData.GetTreasureTrait(MaterialID), "MaterialID", MaterialID)
end

--- 后天变异按优先级尝试，重载或溶解任一成功即占用材质效果。
function Transition:PlayMutation(Row)
    if UGCGameSystem.IsServer() then return false end
    if not Row then return false end
    local bDirect = self:ApplyMaterialRow(Row, "MutationID", Row.MutationID)
    return bDirect or UE.IsValid(self.Overlay)
end

--- 两张表统一使用成品基础色和同一溶解模板。返回值仅表示槽 0 是否已重载。
function Transition:ApplyMaterialRow(Row, IDField, ID)
    if UGCGameSystem.IsServer() then return false end
    local Direct = GameData.GetDirectMaterial(Row)
    local bDirect = false
    if Direct then
        bDirect = self:ApplyDirectMaterial(Direct)
    else
        self:Reset()
    end
    if not Row then return bDirect end
    if UE.IsValid(Row.DisTex) then
        local Texture = self:GetTreasureBaseTexture()
        if not UE.IsValid(Texture) or not Row.Dissolve or not Row.DIsColor02
            or not Row.Duration or Row.Duration < 0 or not Row.HoldTime or Row.HoldTime < 0 then
            ugcprint("[YXMaterialTransitionComponent] 无效溶解配置或缺少 Albedo " .. IDField .. "=" .. tostring(ID))
            return bDirect
        end
        self.Config = Row
        self.BaseTexture = Texture
        self:Play(Row.bLoop == true)
    end
    return bDirect
end

--- 创建过渡叠加层。
--- 执行端：仅客户端
---@return UMaterialInstanceDynamic|nil 叠加层使用的动态材质实例
function Transition:CreateOverlay()
    if UGCGameSystem.IsServer() then return end
    local Material = GameData.LoadTreasureAsset(UGCGameSystem.GetUGCResourcesFullPath(MaterialPath))
    if not UE.IsValid(Material) then return end
    local Overlay = KismetMaterialLibrary.CreateDynamicMaterialInstance(self, Material)
    if not UE.IsValid(Overlay) then return end
    Overlay:SetTextureParameterValue("BaseColor_1", self.BaseTexture)
    local Color = self.Config.DIsColor02
    Overlay:SetVectorParameterValue("DIsColor02", KismetMathLibrary.MakeColor(Color.X, Color.Y, Color.Z, 1))
    Overlay:SetTextureParameterValue("DisTex", self.Config.DisTex)
    return Overlay
end

--- 应用材质过渡进度。
--- 执行端：仅客户端
---@param Progress number 过渡进度（0 到 1）
function Transition:ApplyProgress(Progress)
    if UGCGameSystem.IsServer() then return end
    self.Progress = math.max(0, math.min(1, Progress))
    local Range = self.Config.Dissolve
    local Value = Range.X * (1 - self.Progress) + Range.Y * self.Progress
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
    self.BaseTexture = nil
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
    if self.BaseTexture and self:Prepare() then self:ApplyProgress(Progress) end
end

--- 启动正向或反向过渡。
--- 执行端：仅客户端
---@param bReverse boolean 是否反向播放
---@param bLoop boolean|nil 是否循环播放
function Transition:StartTransition(bReverse, bLoop)
    if UGCGameSystem.IsServer() then return end
    self:Stop()
    if not self.BaseTexture or not self:Prepare() then return end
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
    end, Duration == 0 and Half or DissolveInterval, true)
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
