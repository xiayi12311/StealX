---@class YXMutationComponent_C:ActorComponent
--Edit Below--
local YXMutationComponent = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
-- 雷劫的闪电束从挂点向下发射，单独抬高源点，环身光效仍用表内偏移。
local LightningPath = "/Game/Arts_Effect/ParticleSystems/Share/P_lightning_01.P_lightning_01"
local Motion = StealXConfig.Mutation
local LightningSourceLift = Motion.LightningSourceLift

-- 仅客户端创建表现，不移动宝物 Actor、展台或交互根节点。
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

function YXMutationComponent:SpawnEffect(Row, Path, bPrimary)
    if UGCGameSystem.IsServer() then return end
    local AssetPath = GameData.TreasureAssetPath(Path)
    local Template = GameData.LoadTreasureAsset(AssetPath)
    local Lift = Row.MutationID == 8 and AssetPath == LightningPath and LightningSourceLift or 0
    self:AttachEmitter(Row, Template, bPrimary, Lift)
end

function YXMutationComponent:AttachEmitter(Row, Template, bPrimary, Lift)
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(Template) then return end
    local Size = (Row.EffectScale or 0) > 0 and Row.EffectScale or 1
    local Height = (Row.EffectOffset or 0) + (Lift or 0)
    local Emitters = self.Emitters
    local Slot = #Emitters + 1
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

function YXMutationComponent:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then self:ClearEffects() end
    YXMutationComponent.SuperClass.ReceiveEndPlay(self)
end

return YXMutationComponent
