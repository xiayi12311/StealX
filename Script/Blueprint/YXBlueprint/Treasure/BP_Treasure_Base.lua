---@class BP_Treasure_Base_C:AActor
---@field YXMutationComponent YXMutationComponent_C
---@field YXMaterialTransitionComponent YXMaterialTransitionComponent_C
---@field AnimSpin UActorSequenceComponent
---@field ParticleSystem_3 UParticleSystemComponent
---@field ParticleSystem_2 UParticleSystemComponent
---@field ParticleSystem_1 UParticleSystemComponent
---@field Widget UWidgetComponent
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
local BP_Treasure_Base = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

-- 归属玩家 Key（鉴定者，0 = 未知）：仅服务端写入，不参与复制
BP_Treasure_Base.OwnerKey = 0
BP_Treasure_Base.CoinsPerSecond = 0

-- 鉴定后才一起公开类型和款式。
BP_Treasure_Base.TreasureAppearance = {}

-- 外观缩放（继承原始宝物的随机尺寸，XYZ 统一）：Actor 缩放不参与网络复制，
-- 数值走复制属性，客户端在 OnRep_TreasureScale 里各自应用
BP_Treasure_Base.TreasureScale = 1

-- 鉴定展演中的成品与背包取出、展台恢复时的临时空闲状态分开。
BP_Treasure_Base.STATE_FREE = 0
BP_Treasure_Base.STATE_HELD = 1
BP_Treasure_Base.STATE_PLACED = 2
BP_Treasure_Base.STATE_SHOWCASE = 3

-- 当前状态（复制属性）
BP_Treasure_Base.TreasureState = 0
-- 持有者玩家 Key（0 = 无人持有；复制属性）
BP_Treasure_Base.HolderKey = 0
-- 被抱在头顶时相对角色原点的 Z 偏移（角色原点在胶囊体中心，原点上方约 130 是头顶）
BP_Treasure_Base.CarryOffsetZ = StealXConfig.Treasure.CarryOffsetZ

-- 展台名称仅用于核对复制后的附着目标，空串表示未陈列。
BP_Treasure_Base.DisplayTableName = ""

local CoinItemID = StealXConfig.Treasure.CoinItemID
local SettlementSeconds = StealXConfig.Treasure.SettlementSeconds
local IncomeTextHeight = StealXConfig.Treasure.IncomeTextHeight
local IncomeTextRange = StealXConfig.Treasure.IncomeTextRange -- 厘米，只控制客户端金币飘字
local IncomeTextScale = StealXConfig.Treasure.IncomeTextScale
local IncomeTextColor = StealXConfig.Treasure.IncomeTextColor
BP_Treasure_Base.IncomeTextData = ""

local function StopIncomeText(Actor)
    if UGCGameSystem.IsServer() then return end
    if Actor.IncomeTextTimer then
        UGCTimerUtility.RemoveLuaTimer(Actor.IncomeTextTimer)
        Actor.IncomeTextTimer = nil
    end
    if Actor.IncomeLabel then
        Actor.IncomeLabel:Close()
        Actor.IncomeLabel = nil
    end
end

function BP_Treasure_Base:ApplyIncomeText(Data)
    if UGCGameSystem.IsServer() then return end
    StopIncomeText(self)
    local Owner, Amount = (Data or ""):match("^(%d+):(%d+%.?%d*)$")
    if not Owner then return end
    local OwnerKey = tonumber(Owner)
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UGCObjectUtility.IsObjectValid(PC) or UGCGameSystem.GetPlayerKeyByPlayerController(PC) ~= OwnerKey then return end
    local Text = "+" .. Amount .. "金币"
    self.IncomeTextTimer = UGCTimerUtility.CreateLuaTimer(StealXConfig.Treasure.IncomeTextInterval, function()
        if not UGCObjectUtility.IsObjectValid(self) or not self.IncomeTextTimer then return end
        if not UGCObjectUtility.IsObjectValid(PC) or UGCGameSystem.GetPlayerKeyByPlayerController(PC) ~= OwnerKey then
            StopIncomeText(self)
            return
        end
        local Pawn = UGCGameSystem.GetLocalPlayerPawn()
        local Origin = UE.IsValid(Pawn) and UGCActorComponentUtility.GetActorLocation(Pawn)
        local Pos = Origin and UGCActorComponentUtility.GetActorLocation(self)
        local bNear = false
        if Pos then
            local X, Y, Z = Pos.X - Origin.X, Pos.Y - Origin.Y, Pos.Z - Origin.Z
            bNear = X * X + Y * Y + Z * Z <= IncomeTextRange * IncomeTextRange
        end
        if not bNear then
            if self.IncomeLabel then self.IncomeLabel:Close() end
            self.IncomeLabel = nil
            return
        end
        if self.IncomeLabel and self.IncomeLabel:Replay() then return end
        local Floats = PC.YXFloatTextComponent
        if UE.IsValid(Floats) then
            self.IncomeLabel = Floats:ShowFloatTextAt(self, IncomeTextHeight, Text, IncomeTextColor, IncomeTextScale)
        end
    end, true)
end

function BP_Treasure_Base:OnRep_IncomeTextData()
    if UGCGameSystem.IsServer() then return end
    if self.IncomeTextChanged then self.IncomeTextChanged:Broadcast(self.IncomeTextData) end
end

-- 同步属性可能先于 BeginPlay 到达，登记时补齐当前手持和材质状态。
function BP_Treasure_Base:TryRegisterFinishedTreasure()
    local State = UGCGameSystem.GetGameState()
    if UE.IsValid(State) and State.RegisterFinishedTreasure then
        self.TreasureRegistry = State
        State:RegisterFinishedTreasure(self)
        if not UGCGameSystem.IsServer() and UE.IsValid(self.RainbowMaterial) then
            State:SetRainbowMaterial(self, self.RainbowMaterial)
        end
        return
    end
    self.RegistryRetry = UGCTimerUtility.CreateLuaTimer(StealXConfig.Treasure.RegistryRetry, function()
        if not UE.IsValid(self) or not self.RegistryRetry then return end
        self.RegistryRetry = nil
        self:TryRegisterFinishedTreasure()
    end, false)
end

function BP_Treasure_Base:ReceiveBeginPlay()
    BP_Treasure_Base.SuperClass.ReceiveBeginPlay(self)
    self:TryRegisterFinishedTreasure()

    self:ApplyTreasureAppearance()

    -- 缩放同理：初始复制不一定触发 OnRep，这里按已同步的值补一次
    self:RefreshPresentation()
    if not UGCGameSystem.IsServer() then
        self.VisitTargetChanged = UGCDelegateUtility.CreateLuaDelegate()
        self.IncomeTextChanged = UGCDelegateUtility.CreateLuaDelegate()
        self.IncomeTextChanged:Add(self.ApplyIncomeText, self)
        self:ApplyIncomeText(self.IncomeTextData)
        self:OnRep_DisplayTableName()
    end
end

function BP_Treasure_Base:ReceiveEndPlay()
    if self.RegistryRetry then
        UGCTimerUtility.RemoveLuaTimer(self.RegistryRetry)
        self.RegistryRetry = nil
    end
    if UE.IsValid(self.TreasureRegistry) then self.TreasureRegistry:UpdateHeldTreasure(self, true) end
    if UGCGameSystem.IsServer() then
        if UE.IsValid(self.AppraisalComponent) and self.AppraisalComponent.AppraisalActors then
            self.AppraisalComponent.AppraisalActors[self] = nil
        end
        if self.ArchiveEntry and self.ArchiveEntry.Actor == self then self.ArchiveEntry.Actor = nil end
        self:ReleaseCarryPose()
        self:ReleaseDisplay()
    else
        self:StopResultRetry()
        if self.VisitTargetChanged then
            self.VisitTargetChanged:Broadcast(false, "")
            self.VisitTargetChanged = nil
        end
        self:StopTreasureTrait()
        StopIncomeText(self)
        if self.IncomeTextChanged then
            self.IncomeTextChanged:Remove(self.ApplyIncomeText, self)
            self.IncomeTextChanged = nil
        end
        self:CancelDisplayCheck()
    end
    self.TreasureRegistry = nil
    BP_Treasure_Base.SuperClass.ReceiveEndPlay(self)
end

--- 声明需要网络复制的属性（服务端写、客户端收）
--- 执行端：双端可用（引擎在类注册时调用）
---@return string 复制属性名列表
function BP_Treasure_Base:GetReplicatedProperties()
    return "TreasureAppearance", "TreasureScale", "TreasureState", "HolderKey",
        "DisplayTableName", "IncomeTextData"
end

--- 声明本类可用的服务端 RPC（当前没有）
--- 执行端：双端可用（引擎在类注册时调用）
function BP_Treasure_Base:GetAvailableServerRPCs()
    return
end

function BP_Treasure_Base:SetTreasureAppearance(TypeID, Hidden, TraitMask, MutationMask)
    if not UGCGameSystem.IsServer() then return end
    self.TreasureAppearance = { TypeID = TypeID, Hidden = Hidden, TraitMask = TraitMask or 0, MutationMask = MutationMask or 0, Income = self.CoinsPerSecond }
    self:ApplyTreasureAppearance()
end

function BP_Treasure_Base:StopTreasureTrait()
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.YXMutationComponent) then self.YXMutationComponent:ClearEffects() end
    if UE.IsValid(self.YXMaterialTransitionComponent) then self.YXMaterialTransitionComponent:Reset() end
    if self.bSpinPlaying then
        self.bSpinPlaying = false
        if UE.IsValid(self.AnimSpin) then self.AnimSpin:StopPlay() end
    end
    if self.RainbowMaterial and UE.IsValid(self.TreasureRegistry) then
        self.TreasureRegistry:SetRainbowMaterial(self, nil)
    end
    self.RainbowMaterial = nil
end

function BP_Treasure_Base:ApplyTreasureTrait(TraitMask, MutationMask)
    if UGCGameSystem.IsServer() then return end
    local Set = GameData.GetTreasureTraits(TraitMask)
    if not Set then return end
    local bMutationMaterial = false
    if MutationMask and MutationMask > 0 and UE.IsValid(self.YXMutationComponent) then
        bMutationMaterial = self.YXMutationComponent:ApplyEffects(MutationMask)
    end
    if UE.IsValid(self.YXMutationComponent) then
        self.YXMutationComponent:ApplyTraitParticles(Set)
    end
    local Transition = self.YXMaterialTransitionComponent
    local bDirectMaterial = false
    if not bMutationMaterial and UE.IsValid(Transition) then
        local ID, Direct = GameData.GetTraitMaterial(TraitMask)
        if Direct then
            bDirectMaterial = Transition:ApplyDirectMaterial(Direct)
        elseif ID > 0 then
            Transition:PlayByID(ID)
        end
    end
    if Set.bSpin then
        local Spin = self.AnimSpin
        if UE.IsValid(Spin) and Spin.StartPlay and Spin.StopPlay then
            Spin:StartPlay(0, true)
            self.bSpinPlaying = true
        else
            ugcprint("[BP_Treasure_Base] AnimSpin 组件或播放接口不可用 TraitMask=" .. tostring(TraitMask))
        end
    end
    if bMutationMaterial or bDirectMaterial or not Set.bRainbow then return end
    local Material = self.StaticMesh:CreateDynamicMaterialInstance(0, nil)
    if not UE.IsValid(Material) then
        ugcprint("[BP_Treasure_Base] 彩虹动态材质创建失败 TraitMask=" .. tostring(TraitMask))
        return
    end

    self.RainbowMaterial = Material
    if UE.IsValid(self.TreasureRegistry) then self.TreasureRegistry:SetRainbowMaterial(self, Material) end
end

function BP_Treasure_Base:ApplyTreasureAppearance()
    local Data = self.TreasureAppearance
    if not Data or not Data.TypeID then return end
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    local Config = Index and Index.ByType[Data.TypeID]
    if not UGCGameSystem.IsServer() then self:StopTreasureTrait() end
    local Mesh = GameData.ApplyTreasureAppearance(self.StaticMesh, Config, false, Data.Hidden)
    if UGCGameSystem.IsServer() then return end
    if Mesh then self:ApplyTreasureTrait(Data.TraitMask, Data.MutationMask) end
end

function BP_Treasure_Base:OnRep_TreasureAppearance()
    if UGCGameSystem.IsServer() then return end
    self:ApplyTreasureAppearance()
    self:RefreshPresentation()
end

-- ⭐ 外观缩放：沿用原始宝物的 XYZ 统一缩放 ⭐

--- 写入缩放值并立即在本端生效；没配或填了 0/负数按 1（缩放 0 会让宝物隐形、碰撞退化）
--- 执行端：仅服务端
---@param Scale number 缩放值
---@return boolean 恒为 true
function BP_Treasure_Base:SetTreasureScale(Scale)
    if not UGCGameSystem.IsServer() then
        return false
    end

    local S = tonumber(Scale)
    if S == nil or S <= 0 then
        S = 1
    end

    self.TreasureScale = S
    return self:ApplyTreasureScale(S)
end

--- 应用 XYZ 统一缩放（服务端/客户端都会调用）
--- 执行端：双端可用
---@param Scale number 缩放值（非正按 1 处理）
---@return boolean 恒为 true
function BP_Treasure_Base:ApplyTreasureScale(Scale)
    local S = tonumber(Scale)
    if S == nil or S <= 0 then
        S = 1
    end

    self:SetActorScale3D(Vector.New(S, S, S))
    return true
end

--- 缩放同步过来后应用
--- 执行端：仅客户端（复制属性回调）
function BP_Treasure_Base:OnRep_TreasureScale()
    if UGCGameSystem.IsServer() then return end
    self:RefreshPresentation()
end

--- 取归属玩家 Key（0 = 未知）
--- 执行端：双端可用（当前只有服务端写入）
---@return number 归属玩家 Key
function BP_Treasure_Base:GetOwnerKey()
    return tonumber(self.OwnerKey) or 0
end

-- ⭐ 携带 / 陈列（状态由服务端推进，走复制属性同步）⭐
-- 宝物不能随手放下：唯一的去处是展台（交互按钮「展示」）

function BP_Treasure_Base:IsHeld()
    return self.TreasureState == self.STATE_HELD
end

function BP_Treasure_Base:IsPlaced()
    return self.TreasureState == self.STATE_PLACED
end

function BP_Treasure_Base:IsHeldByKey(PlayerKey)
    local Holder = tonumber(self.HolderKey) or 0
    return self:IsHeld() and Holder ~= 0 and Holder == tonumber(PlayerKey)
end

local function SettleIncome(Treasure, Income)
    if not UGCGameSystem.IsServer() then return end
    -- 按累计整秒扣除实际到账数，避免定时器漂移和取回时重复结算。
    local Seconds = math.floor(UGCGameSystem.GetTimeSeconds(Treasure) - Income.Start)
    local Due = math.floor(Seconds * Treasure.CoinsPerSecond) - Income.Paid
    if Due <= 0 then return end

    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(Income.OwnerKey)
    local Added = 0
    if UGCObjectUtility.IsObjectValid(PC) and UGCBackpackSystemV2.CheckInitPersistCompleted(PC) then
        Added = PC:YXAddItem(CoinItemID, Due) or 0
        Income.Paid = Income.Paid + Added
    end
    if Added < Due and Treasure.DisplayIncome ~= Income then
        ugcprint(string.format("[BP_Treasure_Base] 展示结束仍有金币未到账 OwnerKey=%s 数量=%d",
            tostring(Income.OwnerKey), Due - Added))
    end
end

function BP_Treasure_Base:StartIncome()
    if not UGCGameSystem.IsServer() then return end
    local Key = self:GetOwnerKey()
    if Key <= 0 or self.CoinsPerSecond <= 0 or self.DisplayIncome then return end
    local Income = { OwnerKey = Key, Start = UGCGameSystem.GetTimeSeconds(self), Paid = 0 }
    self.DisplayIncome = Income
    self.IncomeTextData = string.format("%d:%s", Key, GameData.FormatTreasureIncome(self.CoinsPerSecond))
    Income.Timer = UGCTimerUtility.CreateLuaTimer(SettlementSeconds, function()
        if UGCObjectUtility.IsObjectValid(self) and self.DisplayIncome == Income and self:IsPlaced() then
            SettleIncome(self, Income)
        end
    end, true)
end

function BP_Treasure_Base:StopIncome()
    if not UGCGameSystem.IsServer() then return end
    local Income = self.DisplayIncome
    if not Income then return end
    self.DisplayIncome = nil
    self.IncomeTextData = ""
    if Income.Timer then UGCTimerUtility.RemoveLuaTimer(Income.Timer) end
    SettleIncome(self, Income)
end

function BP_Treasure_Base:StopResultRetry()
    if UGCGameSystem.IsServer() then return end
    if self.ResultRetryTimer then
        UGCTimerUtility.RemoveLuaTimer(self.ResultRetryTimer)
        self.ResultRetryTimer = nil
    end
end

-- 状态与外观可能分批到达，先填充实际数据再显示，避免闪出设计器示例。
function BP_Treasure_Base:RefreshAuthenticateResult()
    if UGCGameSystem.IsServer() then return end
    local Component = self.Widget
    if not UE.IsValid(Component) then return end
    local TypeID = self.TreasureAppearance and tonumber(self.TreasureAppearance.TypeID)
    if self.TreasureState == self.STATE_SHOWCASE and TypeID then
        local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
        local Config = Index and Index.ByType[TypeID]
        local Widget = UGCWidgetUtility.GetWidgetComponentUserWidget(Component)
        if Config and UE.IsValid(Widget) and Widget.SetResult and Widget:SetResult(Config, self.TreasureAppearance) then
            self:StopResultRetry()
            UGCActorComponentUtility.SetComponentVisible(Component, true)
            return
        end
        -- 世界空间控件有时晚于初始复制创建。
        if not self.ResultRetryTimer and (self.ResultRetryCount or 0) < StealXConfig.Treasure.ResultRetryLimit then
            self.ResultRetryCount = (self.ResultRetryCount or 0) + 1
            self.ResultRetryTimer = UGCTimerUtility.CreateLuaTimer(StealXConfig.Treasure.ResultRetryInterval, function()
                if not UE.IsValid(self) then return end
                self.ResultRetryTimer = nil
                self:RefreshAuthenticateResult()
            end, false)
        elseif not self.ResultRetryTimer then
            ugcprint("[BP_Treasure_Base] 鉴定结果控件或配置未就绪 TypeID=" .. tostring(TypeID))
        end
    else
        self:StopResultRetry()
        self.ResultRetryCount = nil
    end
    UGCActorComponentUtility.SetComponentVisible(Component, false)
end

-- 复制属性可能分批到达。只刷新表现，客户端不改动服务器复制的世界坐标。
function BP_Treasure_Base:RefreshPresentation()
    if UE.IsValid(self.TreasureRegistry) then self.TreasureRegistry:UpdateHeldTreasure(self) end
    self:ApplyTreasureScale(self.TreasureScale)
    if not UGCGameSystem.IsServer() then self:RefreshAuthenticateResult() end
    if not self:IsHeld() and not self:IsPlaced() then return end
    self:SetActorHiddenInGame(false)
    local Root = UGCActorComponentUtility.GetRootComponent(self)
    if Root and UGCObjectUtility.IsObjectValid(Root) then
        Root:SetHiddenInGame(false, false)
        Root:SetVisibility(true, false, false)
    end
    local Mesh = self.StaticMesh
    if Mesh and UGCObjectUtility.IsObjectValid(Mesh) then
        Mesh:SetHiddenInGame(false, false)
        Mesh:SetVisibility(true, false, false)
    end
end

function BP_Treasure_Base:OnRep_TreasureState()
    if UGCGameSystem.IsServer() then return end
    if self.VisitTargetChanged then
        self.VisitTargetChanged:Broadcast(self:IsPlaced(), self.DisplayTableName)
    end
    self:RefreshPresentation()
end

function BP_Treasure_Base:OnRep_HolderKey()
    if UGCGameSystem.IsServer() then return end
    self:RefreshPresentation()
end

-- 等待附着和移动复制落地，再看网格实际位置与近期渲染记录。
local function LogDisplay(Treasure, Name)
    local Mesh = Treasure.StaticMesh
    if not Mesh or not UGCObjectUtility.IsObjectValid(Mesh) then return end
    local Parent = Treasure:GetAttachParentActor()
    local Center, Extent = Mesh:GetBoundsOirgin(), Mesh:GetBoundsBoxExtent()
    if not Center or not Extent then return end
    local Rendered = "server"
    if not UGCGameSystem.IsServer() then
        Rendered = tostring(Treasure:WasRecentlyRendered(StealXConfig.Treasure.RecentRenderWindow))
    end
    ugcprint(string.format("[BP_Treasure_Base] 展台=%s 父=%s 网格底面=(%.1f,%.1f,%.1f) 可见=%s 近期渲染=%s",
        Name, Parent and UGCObjectUtility.GetObjectName(Parent) or "nil",
        Center.X, Center.Y, Center.Z - Extent.Z, tostring(Mesh:IsVisible()), Rendered))
end

function BP_Treasure_Base:OnRep_DisplayTableName()
    if UGCGameSystem.IsServer() then return end
    self:CancelDisplayCheck()
    local Name = self.DisplayTableName
    if self.VisitTargetChanged then
        self.VisitTargetChanged:Broadcast(self:IsPlaced(), Name)
    end
    if Name and Name ~= "" then
        self.DisplayCheck = UGCTimerUtility.CreateLuaTimer(StealXConfig.Treasure.DisplayCheckDelay, function()
            if not UGCObjectUtility.IsObjectValid(self) then return end
            self.DisplayCheck = nil
            if self:IsPlaced() and self.DisplayTableName == Name then
                LogDisplay(self, Name)
            end
        end, false)
    end
end

function BP_Treasure_Base:CancelDisplayCheck()
    if UGCGameSystem.IsServer() then return end
    if self.DisplayCheck then
        UGCTimerUtility.RemoveLuaTimer(self.DisplayCheck)
        self.DisplayCheck = nil
    end
end

-- 仅释放仍属于自己的槽位，防止旧宝物销毁时清掉新展品。
function BP_Treasure_Base:ReleaseDisplay()
    if not UGCGameSystem.IsServer() then return end
    self:StopIncome()
    local Table = self.DisplayTable
    if Table and UGCObjectUtility.IsObjectValid(Table) and Table.DisplayedTreasure == self then
        Table.DisplayedTreasure = nil
    end
    self.DisplayTable = nil
    self.DisplayTableName = ""
end

-- 销毁时可能已解除附着，记录成功抱起的角色，放置和销毁只扣一次。
function BP_Treasure_Base:ReleaseCarryPose()
    if not UGCGameSystem.IsServer() then return end
    -- 换抱会先绑定新宝物，旧对象销毁时不能清掉新宝物的收回按钮。
    local PC = self.BagHolderController
    self.BagHolderController = nil
    if UE.IsValid(PC) and PC.HeldBagTreasureActor == self then
        PC.HeldBagTreasureActor = nil
        PC.HeldBagTreasure = { Slot = 0 }
    end
    local Pawn = self.CarryPawn
    self.CarryPawn = nil
    if Pawn and UGCObjectUtility.IsObjectValid(Pawn) then
        Pawn:ChangeHeldTreasureCount(-1)
    end
end

-- 从背包抱出和从展台取回都走这里，只有当前玩家本人存档里的成品可以收回。
function BP_Treasure_Base:BindHeldBagTreasure(Key)
    if not UGCGameSystem.IsServer() then return end
    local Entry = self.ArchiveEntry
    local State = self.ArchiveState
    if not Entry or Entry.TableID ~= 0 or not UE.IsValid(State) then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(Key)
    if not UE.IsValid(PC) or UGCGameSystem.GetPlayerStateByPlayerController(PC) ~= State then return end
    for Slot, Item in ipairs(State.TreasureBag or {}) do
        if Item == Entry then
            self.BagHolderController = PC
            PC.HeldBagTreasureActor = self
            PC.HeldBagTreasure = { Slot = Slot, TypeID = Item.TypeID, Scale = Item.Scale, Variant = GameData.TreasureVariant(Item), MutationMask = Item.MutationMask or 0 }
            return
        end
    end
end

-- 展台取回必须与当前占用者一致。
function BP_Treasure_Base:PickUpByPawn(Pawn, Table)
    if not UGCGameSystem.IsServer() then return false end
    if not Pawn or not UGCObjectUtility.IsObjectValid(Pawn) or self:IsHeld() then return false end
    if Table then
        if not UGCObjectUtility.IsObjectValid(Table) or self.DisplayTable ~= Table
            or Table.DisplayedTreasure ~= self then return false end
    elseif self:IsPlaced() then
        return false
    end

    local Key = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)) or 0
    local Pos = UGCActorComponentUtility.GetActorLocation(Pawn)
    if Key == 0 or not Pos then return false end

    -- 先到头顶，再保持世界变换附着，保留已有携带高度。
    local OldPos = UGCActorComponentUtility.GetActorLocation(self)
    if Table then
        local Root = UGCActorComponentUtility.GetRootComponent(self)
        if not Root then return false end
        UGCActorComponentUtility.DetachFromParent(Root, true, false)
        if self:GetAttachParentActor() then return false end
    end
    UGCActorComponentUtility.SetActorLocation(self, Vector.New(Pos.X, Pos.Y, Pos.Z + self.CarryOffsetZ))
    local Keep = EAttachmentRule.KeepWorld
    UGCActorComponentUtility.AttachToActor(self, Pawn, Keep, Keep, Keep, "")
    if self:GetAttachParentActor() ~= Pawn then
        if OldPos then UGCActorComponentUtility.SetActorLocation(self, OldPos) end
        if Table then
            UGCActorComponentUtility.AttachToActor(self, Table, Keep, Keep, Keep, "")
        end
        ugcprint("[BP_Treasure_Base] 抱起失败，未附着到角色")
        return false
    end

    if Table and not self:SaveDisplayTableID(0) then
        UGCActorComponentUtility.DetachFromParent(UGCActorComponentUtility.GetRootComponent(self), true, false)
        if OldPos then UGCActorComponentUtility.SetActorLocation(self, OldPos) end
        UGCActorComponentUtility.AttachToActor(self, Table, Keep, Keep, Keep, "")
        return false
    end
    self:ReleaseDisplay()
    self.HolderKey = Key
    self.TreasureState = self.STATE_HELD
    self.CarryPawn = Pawn
    self:BindHeldBagTreasure(Key)
    Pawn:ChangeHeldTreasureCount(1)
    self:RefreshPresentation()
    return true
end

function BP_Treasure_Base:SaveDisplayTableID(TableID, bPlacing)
    if not UGCGameSystem.IsServer() then return false end
    if not self.ArchiveEntry then return true end
    if self.ArchiveEntry.Actor == self and UE.IsValid(self.ArchiveState)
        and self.ArchiveState:SaveTreasureDisplay(self.ArchiveEntry, TableID, bPlacing) then return true end
    ugcprint("[BP_Treasure_Base] 展台写档失败 OwnerKey=" .. tostring(self.OwnerKey) .. " TableID=" .. tostring(TableID))
    return false
end

-- 先验证双方网格，再解除附着。旋转和缩放生效后，用世界包围盒底面中心对齐台面。
function BP_Treasure_Base:PlaceOnTable(Table, Top, bRestoring)
    if not UGCGameSystem.IsServer() then return false end
    if bRestoring then
        if self.TreasureState ~= self.STATE_FREE or not self.ArchiveEntry then return false end
    elseif not self:IsHeld() then
        return false
    end
    if not Table or not UGCObjectUtility.IsObjectValid(Table)
        or (Table.DisplayedTreasure and UGCObjectUtility.IsObjectValid(Table.DisplayedTreasure)) then return false end

    -- 最终落台前由服务端复核。正常摆放取当前持有者，恢复展品时取存档主人。
    local Key = bRestoring and self:GetOwnerKey() or self.HolderKey
    if not Key or Key <= 0 then return false end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(Key)
    if not UE.IsValid(PC) or not UE.IsValid(PC.YX_DisplayTableComponent) then return false end
    local Displays = PC.YX_DisplayTableComponent
    local Territory = Displays:GetPlacementTerritory()
    if not Territory or not Territory:HasDisplayTable(Table) then
        ugcprint("[BP_Treasure_Base] 拒绝摆放到未绑定到自己基地的展台 PlayerKey=" .. tostring(Key)
            .. " TableID=" .. tostring(GameData.GetDisplayTableID(Table)))
        return false
    end

    local Name = UGCObjectUtility.GetObjectName(Table)
    local Rotation = UGCActorComponentUtility.GetActorRotation(Table)
    local Root = UGCActorComponentUtility.GetRootComponent(self)
    local Mesh = self.StaticMesh
    if not Top or not Name or Name == "" or not Rotation or not Root
        or not Mesh or not UGCObjectUtility.IsObjectValid(Mesh) then
        ugcprint("[BP_Treasure_Base] 展台或宝物组件不可用，保留手持")
        return false
    end
    local Pawn = self:GetAttachParentActor()
    local Pos = UGCActorComponentUtility.GetActorLocation(self)
    local OldRotation = UGCActorComponentUtility.GetActorRotation(self)
    if (not bRestoring and not Pawn) or not Pos or not OldRotation then return false end
    local Extent = Mesh:GetBoundsBoxExtent()
    if not Extent or Extent.Z <= 0 or not Mesh:GetBoundsOirgin() then
        ugcprint("[BP_Treasure_Base] 宝物包围盒无效，保留手持")
        return false
    end

    UGCActorComponentUtility.DetachFromParent(Root, true, false)
    if self:GetAttachParentActor() then
        ugcprint("[BP_Treasure_Base] 解除附着失败，保留手持")
        return false
    end
    UGCActorComponentUtility.SetActorRotation(self, Rotation)
    self:ApplyTreasureScale(self.TreasureScale)
    local Center = Mesh:GetBoundsOirgin()
    Extent = Mesh:GetBoundsBoxExtent()
    if not Center or not Extent or Extent.Z <= 0 then
        UGCActorComponentUtility.SetActorRotation(self, OldRotation)
        local Keep = EAttachmentRule.KeepWorld
        if Pawn then UGCActorComponentUtility.AttachToActor(self, Pawn, Keep, Keep, Keep, "") end
        ugcprint("[BP_Treasure_Base] 旋转后包围盒无效，取消摆放")
        return false
    end
    local Target = Vector.New(Top.X - (Center.X - Pos.X), Top.Y - (Center.Y - Pos.Y),
        Top.Z - (Center.Z - Pos.Z - Extent.Z))
    UGCActorComponentUtility.SetActorLocation(self, Target)

    -- 和抱持时一样保持世界变换，最终父对象改为展台。附着失败时不写入占用。
    local Keep = EAttachmentRule.KeepWorld
    UGCActorComponentUtility.AttachToActor(self, Table, Keep, Keep, Keep, "")
    if self:GetAttachParentActor() ~= Table then
        UGCActorComponentUtility.SetActorLocation(self, Pos)
        UGCActorComponentUtility.SetActorRotation(self, OldRotation)
        if Pawn then UGCActorComponentUtility.AttachToActor(self, Pawn, Keep, Keep, Keep, "") end
        ugcprint("[BP_Treasure_Base] 无法附着到展台，取消摆放")
        return false
    end

    -- 对象名只供当前对局的附着检查。未编号的临时展台在重登时按背包物品处理。
    local TableID = GameData.GetDisplayTableID(Table)
    if not bRestoring and not self:SaveDisplayTableID(TableID, true) then
        UGCActorComponentUtility.DetachFromParent(Root, true, false)
        UGCActorComponentUtility.SetActorLocation(self, Pos)
        UGCActorComponentUtility.SetActorRotation(self, OldRotation)
        UGCActorComponentUtility.AttachToActor(self, Pawn, Keep, Keep, Keep, "")
        return false
    end
    Table.DisplayedTreasure = self
    self.DisplayTable = Table
    self.DisplayTableName = Name
    self.HolderKey = 0
    self.TreasureState = self.STATE_PLACED
    self:ReleaseCarryPose()
    self:RefreshPresentation()
    LogDisplay(self, Name)
    self:StartIncome()
    return true
end

return BP_Treasure_Base
