---@class YXMutationComponent_C:ActorComponent
--Edit Below--
local YXMutationComponent = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
-- 雷劫的闪电束从挂点向下发射，单独抬高源点，环身光效仍用表内偏移。
local LightningPath = "/Game/Arts_Effect/ParticleSystems/Share/P_lightning_01.P_lightning_01"
local Motion = {
    RainbowCenter = 1,                 -- 变异彩虹的颜色通道中心强度（无单位），与天然彩虹独立。
    RainbowAmplitude = 1,              -- 变异彩虹的通道摆幅（无单位），0 表示固定颜色。
    LightningSourceLift = 2048,         -- 雷劫闪电束发射源额外抬高的距离（厘米）。环身特效仍按变异表的偏移摆放。
    -- 环绕龙形挂件的材质染色（RGBA，无单位）。RGB 可超过 1 增强亮度。
    DecorationTint = { R = 2.5, G = 1.25, B = 0.18, A = 1 },
    MotionInterval = 0.05,              -- 悬浮、环绕和动态变色的刷新间隔（秒）。越小越平滑，刷新开销越高。
    ExtraEmitterThreshold = 3,          -- 追加次要粒子特效时的数量阈值（个，非负整数）。达到后停止追加，不裁剪主特效。
    MotionSpeed = 2,                    -- 变异动画的基础相位速度（弧度/秒）。影响悬浮、环绕和动态颜色，正值越大变化越快。
    FloatHeight = 8,                    -- 悬浮中心相对模型初始高度的偏移（厘米），正值抬高。
    FloatAmplitude = 7,                 -- 模型向上或向下偏离悬浮中心的最大距离（厘米），全程高差为此值的两倍。
    OrbitRadius = 28,                   -- 环绕挂件或粒子与中心的水平距离（厘米）。调大可扩大环绕圈。
    OrbitAmplitude = 8,                 -- 环绕时相对变异表设定高度的上下摆幅（厘米），0 表示保持固定高度。
    OrbitFrequency = 2,                 -- 环绕时上下摆动的频率倍率（倍）。2 表示绕一圈上下摆动两次。
    PulseRed = 1.6,                     -- 脉冲材质红色通道的中心强度（无单位），可大于 1。
    PulseAmplitude = 0.4,               -- 红色通道偏离中心强度的最大幅度（无单位）。0 表示亮度恒定。
    PulseFrequency = 2,                 -- 脉冲相对基础相位速度的频率倍率（倍）。调大可加快明暗交替。
    PulseGreen = 0.06,                  -- 脉冲材质绿色通道的固定强度（无单位）。调大会增加绿色。
    PulseBlue = 0.06,                   -- 脉冲材质蓝色通道的固定强度（无单位）。调大会增加蓝色。
}
local LightningSourceLift = Motion.LightningSourceLift

-- 仅客户端创建表现，不移动宝物 Actor、展台或交互根节点。
--- 清除已有变异表现。
--- 执行端：仅客户端
function YXMutationComponent:ClearEffects()
    if UGCGameSystem.IsServer() then return end
    if self.MotionTimer then
        UGCTimerUtility.RemoveLuaTimer(self.MotionTimer)
        self.MotionTimer = nil
    end
    for _, Timer in ipairs(self.RepeatTimers or {}) do
        UGCTimerUtility.RemoveLuaTimer(Timer)
    end
    self.RepeatTimers = nil
    if self.Origin and UE.IsValid(self.Mesh) then
        self.Mesh:K2_SetRelativeLocation(self.Origin, false, nil, true)
    end
    for _, FX in ipairs(self.Emitters or {}) do
        if UE.IsValid(FX) then FX:K2_DestroyComponent(FX) end
    end
    for _, Actor in ipairs(self.Attachments or {}) do
        if UE.IsValid(Actor) then UGCActorComponentUtility.DestroyActor(Actor) end
    end
    self.Mesh, self.Origin, self.Emitters, self.Attachments = nil, nil, nil, nil
    self.OrbitEmitter, self.OrbitRoot = nil, nil
    self.MotionMaterial, self.OrbitHeight = nil, nil
    self.bRainbow, self.bPulse = false, false
end

--- 挂接变异装饰物。
--- 执行端：仅客户端
---@param Row table 对应的数据表配置行
function YXMutationComponent:AttachDecoration(Row)
    if UGCGameSystem.IsServer() then return end
    local Path = GameData.TreasureAssetPath(Row.AttachmentClass)
    if not Path then return end
    local Class = UGCObjectUtility.LoadClass(Path)
    if not UE.IsValid(Class) then
        ugcprint("[YXMutationComponent] 挂件类加载失败 ID=" .. Row.MutationID .. " Path=" .. Path)
        return
    end
    local Owner = self:GetOwner()
    local Actor = UGCActorComponentUtility.SpawnActor(Owner, Class, UGCActorComponentUtility.GetActorLocation(Owner),
        Rotator.New(0, 0, 0), Vector.New(1, 1, 1), nil)
    if not UE.IsValid(Actor) then return end
    Actor:SetActorEnableCollision(false)
    local Root = UGCActorComponentUtility.GetRootComponent(Actor)
    local Snap = EAttachmentRule.SnapToTarget
    if UE.IsValid(Root) and Root:K2_AttachToComponent(self.Mesh, "", Snap, Snap, Snap, false) then
        self.Attachments[#self.Attachments + 1] = Actor
        if Row.AnimationType == "Orbit" then
            self.OrbitRoot, self.OrbitHeight = Root, Row.EffectOffset
            if UE.IsValid(Actor.DragonMesh) then
                for Slot = 0, 2 do
                    local Material = Actor.DragonMesh:CreateDynamicMaterialInstance(Slot, nil)
                    if UE.IsValid(Material) then
                        Material:SetVectorParameterValue("ColorTint", KismetMathLibrary.MakeColor(Motion.DecorationTint.R,
                            Motion.DecorationTint.G, Motion.DecorationTint.B, Motion.DecorationTint.A))
                    end
                end
            end
        end
    else
        UGCActorComponentUtility.DestroyActor(Actor)
    end
end

--- 按资源路径生成粒子效果。
--- 执行端：仅客户端
---@param Row table 对应的数据表配置行
---@param Path string 资源路径
---@param bPrimary boolean 是否为主粒子效果
function YXMutationComponent:SpawnEffect(Row, Path, bPrimary)
    if UGCGameSystem.IsServer() then return end
    local AssetPath = GameData.TreasureAssetPath(Path)
    local Template = GameData.LoadTreasureAsset(AssetPath)
    local Lift = Row.MutationID == 8 and AssetPath == LightningPath and LightningSourceLift or 0
    self:AttachEmitter(Row, Template, bPrimary, Lift)
end

--- 将粒子发射器挂接到宝物。
--- 执行端：仅客户端
---@param Row table 对应的数据表配置行
---@param Template UParticleSystem 粒子系统模板
---@param bPrimary boolean 是否为主粒子效果
---@param Lift number|nil 粒子额外抬升高度（厘米）
function YXMutationComponent:AttachEmitter(Row, Template, bPrimary, Lift)
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(Template) then return end
    local Size = (Row.EffectScale or 0) > 0 and Row.EffectScale or 1
    local Height = (Row.EffectOffset or 0) + (Lift or 0)
    local Emitters = self.Emitters
    local Slot = #Emitters + 1
    --- 播放变异表现。
    --- 执行端：仅客户端
    local function Play()
        if not UE.IsValid(self) or self.Emitters ~= Emitters or not UE.IsValid(self.Mesh)
            or not UE.IsValid(Template) or UE.IsValid(Emitters[Slot]) then return end
        local FX = UGCGameSystem.SpawnEmitterAttached(Template, self.Mesh, "", Vector.New(0, 0, Height),
            Rotator.New(0, 0, 0), Vector.New(Size, Size, Size), (EAttachLocation and EAttachLocation.KeepRelativeOffset) or 0, true)
        if not UE.IsValid(FX) then return end
        Emitters[Slot] = FX
        if Row.AnimationType == "Orbit" then
            self.OrbitEmitter, self.OrbitHeight = FX, Row.EffectOffset
        end
    end
    Play()
    if bPrimary and UE.IsValid(Emitters[Slot]) and Row.RepeatSeconds > 0 then
        self.RepeatTimers[#self.RepeatTimers + 1] = UGCTimerUtility.CreateLuaTimer(Row.RepeatSeconds, Play, true)
    end
end

-- 天然粒子在后天变异处理完后追加，共用挂载与清理逻辑，不参与后天变异的槽位分配。
--- 应用天然词条粒子。
--- 执行端：仅客户端
---@param Set table 合并后的天然词条数据
function YXMutationComponent:ApplyTraitParticles(Set)
    if UGCGameSystem.IsServer() then return end
    local Owner = self:GetOwner()
    if not UE.IsValid(Owner) or not UE.IsValid(Owner.StaticMesh) then return end
    self.Mesh = Owner.StaticMesh
    self.Emitters = self.Emitters or {}
    for _, Row in ipairs(Set.Rows) do
        local Index = 1
        while true do
            local Template = GameData.TreasureArrayItem(Row.ParticleEffects, Index)
            if Template == nil then break end
            self:AttachEmitter(Row, Template, false)
            Index = Index + 1
        end
    end
end

--- 更新变异模型运动。
--- 执行端：仅客户端
function YXMutationComponent:UpdateMotion()
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(self.Mesh) then self:ClearEffects() return end
    local T = UGCGameSystem.GetTimeSeconds(self) * Motion.MotionSpeed
    if self.Origin then
        local P = self.Origin
        self.Mesh:K2_SetRelativeLocation(Vector.New(P.X, P.Y, P.Z + Motion.FloatHeight + Motion.FloatAmplitude * math.sin(T)), false, nil, true)
    end
    if UE.IsValid(self.OrbitEmitter) or UE.IsValid(self.OrbitRoot) then
        local Position = Vector.New(Motion.OrbitRadius * math.cos(T), Motion.OrbitRadius * math.sin(T),
            self.OrbitHeight + Motion.OrbitAmplitude * math.sin(Motion.OrbitFrequency * T))
        if UE.IsValid(self.OrbitEmitter) then self.OrbitEmitter:K2_SetRelativeLocation(Position, false, nil, true) end
        if UE.IsValid(self.OrbitRoot) then
            self.OrbitRoot:K2_SetRelativeLocation(Position, false, nil, true)
            self.OrbitRoot:K2_SetRelativeRotation(Rotator.New(0, math.deg(T) % 360, 0), false, nil, true)
        end
    end
    if not UE.IsValid(self.MotionMaterial) then return end
    local R, G, B
    if self.bRainbow then
        local Phase = 2 * math.pi / 3
        local Center, Amplitude = Motion.RainbowCenter, Motion.RainbowAmplitude
        R, G, B = Center + Amplitude * math.sin(T), Center + Amplitude * math.sin(T + Phase),
            Center + Amplitude * math.sin(T + 2 * Phase)
    elseif self.bPulse then
        R, G, B = Motion.PulseRed + Motion.PulseAmplitude * math.sin(T * Motion.PulseFrequency),
            Motion.PulseGreen, Motion.PulseBlue
    end
    self.MotionMaterial:SetVectorParameterValue("Tint1", KismetMathLibrary.MakeColor(R, G, B, 1))
end

--- 应用变异材质。
--- 执行端：仅客户端
---@param Row table 对应的数据表配置行
---@return boolean 是否成功应用材质
function YXMutationComponent:ApplyMaterial(Row)
    if UGCGameSystem.IsServer() then return false end
    local Transition = self:GetOwner().YXMaterialTransitionComponent
    if UE.IsValid(Transition) and Transition:PlayMutation(Row) then return true end
    local bRainbow = Row.AnimationType == "Ascend" or Row.AnimationType == "Rainbow"
    local bPulse = Row.AnimationType == "Pulse"
    if not bRainbow and not bPulse then return false end
    self.MotionMaterial = self.Mesh:CreateDynamicMaterialInstance(0, nil)
    if not UE.IsValid(self.MotionMaterial) then return false end
    self.bRainbow, self.bPulse = bRainbow, bPulse
    return true
end

--- 按位掩码应用变异效果。
--- 执行端：仅客户端
---@param Mask number 后天变异位掩码
---@return boolean 是否包含已应用的材质效果
function YXMutationComponent:ApplyEffects(Mask)
    if UGCGameSystem.IsServer() then return false end
    self:ClearEffects()
    local Set = GameData.GetMutations(Mask)
    local Owner = self:GetOwner()
    if not Set or not UE.IsValid(Owner) or not UE.IsValid(Owner.StaticMesh) then return false end
    self.Mesh, self.Emitters, self.Attachments = Owner.StaticMesh, {}, {}
    self.RepeatTimers = {}
    local bHasMaterial = false
    local Extras = {}
    for _, Row in ipairs(Set.Rows) do
        if not bHasMaterial then bHasMaterial = self:ApplyMaterial(Row) end
        if Row.AnimationType == "Float" or Row.AnimationType == "Ascend" then
            local P = self.Mesh.RelativeLocation
            self.Origin = Vector.New(P.X, P.Y, P.Z)
        end
        self:AttachDecoration(Row)
        -- 先给每条变异一个粒子槽，剩余位置再按优先级补充附加特效。
        local bFirst = true
        local Index = 1
        while true do
            local Entry = GameData.TreasureArrayItem(Row.ParticleEffects, Index)
            if Entry == nil then break end
            Index = Index + 1
            local Path = GameData.TreasureAssetPath(Entry)
            if Path then
                if bFirst then
                    self:SpawnEffect(Row, Path, true)
                    bFirst = false
                else
                    Extras[#Extras + 1] = { Row = Row, Path = Path }
                end
            end
        end
    end
    for _, Extra in ipairs(Extras) do
        if #self.Emitters >= Motion.ExtraEmitterThreshold then break end
        self:SpawnEffect(Extra.Row, Extra.Path)
    end
    self:UpdateMotion()
    if self.Origin or self.OrbitRoot or self.OrbitEmitter or self.bRainbow or self.bPulse then
        self.MotionTimer = UGCTimerUtility.CreateLuaTimer(Motion.MotionInterval, function()
            if UE.IsValid(self) then self:UpdateMotion() end
        end, true)
    end
    return bHasMaterial
end

--- 清理变异组件资源。
--- 执行端：双端可用
function YXMutationComponent:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then self:ClearEffects() end
    YXMutationComponent.SuperClass.ReceiveEndPlay(self)
end

return YXMutationComponent
