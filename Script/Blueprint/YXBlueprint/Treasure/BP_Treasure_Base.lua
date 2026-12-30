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

local IncomeTextInterval = 1  -- 金币飘字重播及距离检查间隔（秒）。只影响显示，不改变金币结算。
local ResultRetryInterval = 0.1  -- 鉴定结果界面等待同步数据时，两次重试之间的间隔（秒）。
local ResultRetryLimit = 10  -- 鉴定结果界面最多重试次数（次，非负整数），0 表示不重试。
local DisplayCheckDelay = 3  -- 客户端收到展台名称后，延迟多久记录附着和渲染检查日志（秒）。
local RecentRenderWindow = 0.5  -- 记录日志时向前回看的时间窗口（秒），用于判断展品最近是否渲染过。

local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

-- 归属玩家 Key（鉴定者，0 = 未知）：仅服务端写入，不参与复制
BP_Treasure_Base.OwnerKey = 0
BP_Treasure_Base.CoinsPerSecond = "0"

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
BP_Treasure_Base.STATE_COFFIN_DROP = 4
BP_Treasure_Base.STATE_COLLECTING = 5

function BP_Treasure_Base:IsCoffinDrop()
    return self.TreasureState == self.STATE_COFFIN_DROP
end

-- 当前状态（复制属性）
BP_Treasure_Base.TreasureState = 0
-- 持有者玩家 Key（0 = 无人持有；复制属性）
BP_Treasure_Base.HolderKey = 0
-- 被抱在头顶时相对角色原点的 Z 偏移（角色原点在胶囊体中心，原点上方约 130 是头顶）
BP_Treasure_Base.CarryOffsetZ = 100

-- 展台名称仅用于核对复制后的附着目标，空串表示未陈列。
BP_Treasure_Base.DisplayTableName = ""

local SettlementSeconds = StealXConfig.Treasure.SettlementSeconds
local IncomeTextHeight = 220  -- 飘字起点相对展品原点的竖直偏移（厘米），正值向上。
local IncomeTextRange = 2000 -- 厘米，只控制客户端金币飘字
local IncomeTextScale = 1.0  -- 金币飘字的基础缩放（倍）。1 为原始大小，还会随镜头距离缩放。
local IncomeTextColor = { R = 1, G = 0.65, B = 0.02, A = 1 }
BP_Treasure_Base.IncomeTextData = ""

--- 停止金币飘字刷新并释放现有标签。
---@param Actor BP_Treasure_Base_C 成品宝物实例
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

--- 解析所属玩家和金额，启动本机收益飘字。
---@param Data string 由玩家标识和每秒收益组成的同步文本
function BP_Treasure_Base:ApplyIncomeText(Data)
    if UGCGameSystem.IsServer() then return end
    StopIncomeText(self)
    local Owner, Amount = (Data or ""):match("^(%d+):(%d+)$")
    if not Owner then return end
    local OwnerKey = tonumber(Owner)
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UGCObjectUtility.IsObjectValid(PC) or UGCGameSystem.GetPlayerKeyByPlayerController(PC) ~= OwnerKey then return end
    local Text = "+" .. GameData.FormatCoins(Amount) .. "金币"
    self.IncomeTextTimer = UGCTimerUtility.CreateLuaTimer(IncomeTextInterval, function()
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

--- 广播新的展品收益显示数据。
function BP_Treasure_Base:OnRep_IncomeTextData()
    if UGCGameSystem.IsServer() then return end
    if self.IncomeTextChanged then self.IncomeTextChanged:Broadcast(self.IncomeTextData) end
end

-- 同步属性可能先于 BeginPlay 到达，登记时补齐当前手持和材质状态。
--- 将成品及已有持有状态登记到本局索引。
--- 执行端：双端可用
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
    self.RegistryRetry = UGCTimerUtility.CreateLuaTimer(GameData.TreasureRegistryRetry, function()
        if not UE.IsValid(self) or not self.RegistryRetry then return end
        self.RegistryRetry = nil
        self:TryRegisterFinishedTreasure()
    end, false)
end

--- 初始化成品外观、手持索引和收益显示。
--- 执行端：双端可用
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

--- 注销成品并清理展台、收益及特效资源。
--- 执行端：双端可用
function BP_Treasure_Base:ReceiveEndPlay()
    if self.CollectTimer then
        UGCTimerUtility.RemoveLuaTimer(self.CollectTimer)
        self.CollectTimer = nil
    end
    if not UGCGameSystem.IsServer() then self:StopDropBurst() end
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
---@return string 同步属性名 TreasureAppearance
---@return string 同步属性名 TreasureScale
---@return string 同步属性名 TreasureState
---@return string 同步属性名 HolderKey
---@return string 同步属性名 DisplayTableName
---@return string 同步属性名 IncomeTextData
function BP_Treasure_Base:GetReplicatedProperties()
    return "TreasureAppearance", "TreasureScale", "TreasureState", "HolderKey",
        "DisplayTableName", "IncomeTextData"
end

--- 声明本类可用的服务端 RPC（当前没有）
--- 执行端：双端可用（引擎在类注册时调用）
function BP_Treasure_Base:GetAvailableServerRPCs()
    return
end

--- 设置成品的同步外观数据。
--- 执行端：仅服务端
---@param TypeID number 宝物类型编号
---@param Hidden number 隐藏款标志，1 表示隐藏款
---@param TraitMask number 天然词条位掩码
---@param MutationMask number 后天变异位掩码
---@param Burst table|nil 开棺时从落点指回棺材的偏移和服务端起始时间
function BP_Treasure_Base:SetTreasureAppearance(TypeID, Hidden, TraitMask, MutationMask, Burst)
    if not UGCGameSystem.IsServer() then return end
    self.TreasureAppearance = { TypeID = TypeID, Hidden = Hidden, TraitMask = TraitMask or 0, MutationMask = MutationMask or 0, Income = self.CoinsPerSecond, Burst = Burst }
    self:ApplyTreasureAppearance()
end

--- 停止旋转、材质过渡、彩虹和变异特效。
--- 执行端：仅客户端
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

--- 根据天然词条和后天变异应用材质与特效。
--- 执行端：仅客户端
---@param TraitMask number 天然词条位掩码
---@param MutationMask number 后天变异位掩码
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
        local ID = GameData.GetTraitMaterial(TraitMask)
        if ID > 0 then
            bDirectMaterial = Transition:PlayByID(ID)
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

--- 按同步的外观信息刷新网格和词条表现。
--- 执行端：双端可用（双端设置模型，客户端额外应用词条特效）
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

--- 收到外观变化后刷新模型与鉴定结果。
--- 执行端：仅客户端
function BP_Treasure_Base:OnRep_TreasureAppearance()
    if UGCGameSystem.IsServer() then return end
    self:ApplyTreasureAppearance()
    self:RefreshPresentation()
end

-- ⭐ 外观缩放：沿用原始宝物的 XYZ 统一缩放 ⭐

--- 写入缩放值并立即在本端生效；没配或填了 0/负数按 1（缩放 0 会让宝物隐形、碰撞退化）
--- 执行端：仅服务端
---@param Scale number 缩放值
---@return boolean 是否完成服务端设置与缩放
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
---@return boolean 应用完成时返回 true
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
---@return number 归属玩家 Key，0 表示未知
function BP_Treasure_Base:GetOwnerKey()
    return tonumber(self.OwnerKey) or 0
end

-- ⭐ 携带 / 陈列（状态由服务端推进，走复制属性同步）⭐
-- 宝物不能随手放下：唯一的去处是展台（交互按钮「展示」）

--- 判断成品是否处于手持状态。
--- 执行端：双端可用
---@return boolean 成品是否处于手持状态
function BP_Treasure_Base:IsHeld()
    return self.TreasureState == self.STATE_HELD
end

--- 判断成品是否已摆上展台。
--- 执行端：双端可用
---@return boolean 成品是否已摆上展台
function BP_Treasure_Base:IsPlaced()
    return self.TreasureState == self.STATE_PLACED
end

--- 同时核对手持状态和持有者标识。
--- 执行端：双端可用
---@param PlayerKey number 玩家标识
---@return boolean 指定玩家是否正持有该成品
function BP_Treasure_Base:IsHeldByKey(PlayerKey)
    local Holder = tonumber(self.HolderKey) or 0
    return self:IsHeld() and Holder ~= 0 and Holder == tonumber(PlayerKey)
end

--- 按累计展示秒数补发尚未到账的金币。
---@param Treasure BP_Treasure_Base_C 成品宝物实例
---@param Income table 记录起算时间和已结算金额的收益数据
local function SettleIncome(Treasure, Income)
    if not UGCGameSystem.IsServer() then return end
    -- 只推进已到账的整秒数，避免长时间展示导致累计乘积溢出。
    local Seconds = math.floor(UGCGameSystem.GetTimeSeconds(Treasure) - Income.Start)
    local Pending = Seconds - Income.PaidSeconds
    if Pending <= 0 then return end
    local Due = BigNumber.MultiplyInt(Treasure.CoinsPerSecond, Pending)
    local State = UGCGameSystem.GetPlayerStateByPlayerKey(Income.OwnerKey)
    if Due and UE.IsValid(State) and State:AddCoins(Due) then
        Income.PaidSeconds = Seconds
    elseif Treasure.DisplayIncome ~= Income then
        ugcprint("[BP_Treasure_Base] 展示结束仍有金币未到账 OwnerKey=" .. tostring(Income.OwnerKey)
            .. " 数量=" .. tostring(Due or "超过48位"))
    end
end

--- 启动单件展品的收益结算与飘字同步。
function BP_Treasure_Base:StartIncome()
    if not UGCGameSystem.IsServer() then return end
    local Key = self:GetOwnerKey()
    if Key <= 0 or not BigNumber.IsAtLeast(self.CoinsPerSecond, "1") or self.DisplayIncome then return end
    local Income = { OwnerKey = Key, Start = UGCGameSystem.GetTimeSeconds(self), PaidSeconds = 0 }
    self.DisplayIncome = Income
    self.IncomeTextData = string.format("%d:%s", Key, self.CoinsPerSecond)
    Income.Timer = UGCTimerUtility.CreateLuaTimer(SettlementSeconds, function()
        if UGCObjectUtility.IsObjectValid(self) and self.DisplayIncome == Income and self:IsPlaced() then
            SettleIncome(self, Income)
        end
    end, true)
end

--- 停止定期发放并补结算已产生的收益。
function BP_Treasure_Base:StopIncome()
    if not UGCGameSystem.IsServer() then return end
    local Income = self.DisplayIncome
    if not Income then return end
    self.DisplayIncome = nil
    self.IncomeTextData = ""
    if Income.Timer then UGCTimerUtility.RemoveLuaTimer(Income.Timer) end
    SettleIncome(self, Income)
end

--- 取消鉴定结果控件的延迟刷新。
--- 执行端：仅客户端
function BP_Treasure_Base:StopResultRetry()
    if UGCGameSystem.IsServer() then return end
    if self.ResultRetryTimer then
        UGCTimerUtility.RemoveLuaTimer(self.ResultRetryTimer)
        self.ResultRetryTimer = nil
    end
end

--- 客户端。仅本机最近的开棺掉落物可以显示详情，重试与属性同步也遵循该状态。
function BP_Treasure_Base:SetCoffinResultFocused(bFocused)
    if UGCGameSystem.IsServer() then return end
    self.bCoffinResultFocused = bFocused
    self:RefreshAuthenticateResult()
end

-- 状态与外观可能分批到达，先填充实际数据再显示，避免闪出设计器示例。
--- 填充鉴定结果控件，数据未齐时限次重试。
--- 执行端：仅客户端
function BP_Treasure_Base:RefreshAuthenticateResult()
    if UGCGameSystem.IsServer() then return end
    local Component = self.Widget
    if not UE.IsValid(Component) then return end
    local TypeID = self.TreasureAppearance and tonumber(self.TreasureAppearance.TypeID)
    local bShowDrop = self.bCoffinResultFocused and self:IsCoffinDrop()
    if (self.TreasureState == self.STATE_SHOWCASE or bShowDrop) and TypeID then
        local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
        local Config = Index and Index.ByType[TypeID]
        local Widget = UGCWidgetUtility.GetWidgetComponentUserWidget(Component)
        if Config and UE.IsValid(Widget) and Widget.SetResult and Widget:SetResult(Config, self.TreasureAppearance) then
            self:StopResultRetry()
            UGCActorComponentUtility.SetComponentVisible(Component, true)
            return
        end
        -- 世界空间控件有时晚于初始复制创建。
        if not self.ResultRetryTimer and (self.ResultRetryCount or 0) < ResultRetryLimit then
            self.ResultRetryCount = (self.ResultRetryCount or 0) + 1
            self.ResultRetryTimer = UGCTimerUtility.CreateLuaTimer(ResultRetryInterval, function()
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

function BP_Treasure_Base:StopDropBurst()
    if UGCGameSystem.IsServer() then return end
    local Flight = self.DropFlight
    self.DropFlight = nil
    if Flight and UE.IsValid(Flight.PC) then Flight.PC:SetCoffinVisual(self, nil) end
end

local DropFlightSeconds = 0.65

---客户端。用本地帧间隔推进，避免服务器时钟校正导致轨迹跳跃。
function BP_Treasure_Base:TickDropBurst(DeltaTime)
    if UGCGameSystem.IsServer() then return false end
    local Flight = self.DropFlight
    if not Flight or not self:IsCoffinDrop() or not UE.IsValid(self.StaticMesh) then
        self.DropFlight = nil
        return false
    end
    Flight.Elapsed = Flight.Elapsed + DeltaTime
    local T = math.min(1, Flight.Elapsed / DropFlightSeconds)
    local Rest, Burst = Flight.Rest, Flight.Burst
    local K = (1 - T) / math.max(0.001, self.TreasureScale or 1)
    self.StaticMesh:K2_SetRelativeLocation(Vector.New(Rest.X + Burst.X * K, Rest.Y + Burst.Y * K,
        Rest.Z + (65 + 380 * T) * K), false, nil, true)
    if T >= 1 then self.DropFlight = nil end
    return T < 1
end

---客户端。仅首次收到抛出数据时读取服务器时间，后续尺寸同步只更新落点。
function BP_Treasure_Base:PlayDropBurst(Rest)
    if not UGCGameSystem.IsServer() then
        local Burst = self.TreasureAppearance and self.TreasureAppearance.Burst
        if not Burst or not Burst.Start then return false end
        if self.LastBurstStart == Burst.Start then
            if not self.DropFlight then return false end
            self.DropFlight.Rest = Rest
            return self:TickDropBurst(0)
        end
        local State = UGCGameSystem.GetGameState()
        local PC = UGCGameSystem.GetLocalPlayerController()
        if not UE.IsValid(State) or not UE.IsValid(PC) then return false end
        self:StopDropBurst()
        self.LastBurstStart = Burst.Start
        if State:GetServerWorldTimeSeconds() - Burst.Start >= DropFlightSeconds then return false end
        self.DropFlight = { PC = PC, Rest = Rest, Burst = Burst, Elapsed = 0 }
        PC:SetCoffinVisual(self, self.TickDropBurst)
        return self:TickDropBurst(0)
    end
    return false
end

-- 复制属性可能分批到达。只刷新表现，客户端不改动服务器复制的世界坐标。
--- 同步手持索引、尺寸和模型可见性。
--- 执行端：双端可用
local CollectSeconds = 0.55

---服务端先退出公共拾取列表，只保留短暂的飞行表现。
function BP_Treasure_Base:FlyToCollector(Key, Order)
    if not UGCGameSystem.IsServer() then return end
    local Delay = 0.1 + (Order - 1) * 0.12
    local Appearance = {}
    for K, V in pairs(self.TreasureAppearance) do Appearance[K] = V end
    Appearance.Burst = nil
    Appearance.Collect = { Key = Key, Start = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds() + Delay }
    self.TreasureState = self.STATE_COLLECTING
    self.TreasureAppearance = Appearance
    self:RefreshPresentation()
    self.CollectTimer = UGCTimerUtility.CreateLuaTimer(Delay + CollectSeconds + 0.25, function()
        if not UE.IsValid(self) then return end
        self.CollectTimer = nil
        UGCActorComponentUtility.DestroyActor(self)
    end, false)
end

---客户端逐帧追踪开棺玩家，途中移动也能落到人物身上。
function BP_Treasure_Base:TickCollectFlight(DeltaTime)
    if UGCGameSystem.IsServer() then return false end
    local Flight = self.DropFlight
    if not Flight or not Flight.Collect or not UE.IsValid(self.StaticMesh) then return false end
    Flight.Elapsed = Flight.Elapsed + DeltaTime
    if Flight.Elapsed < 0 then return true end
    local T = math.min(1, Flight.Elapsed / CollectSeconds)
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(Flight.Collect.Key)
    local Target = UE.IsValid(Pawn) and UGCActorComponentUtility.GetActorLocation(Pawn)
    if Target then
        local From = Flight.From
        self.StaticMesh:K2_SetWorldLocation(Vector.New(From.X + (Target.X - From.X) * T,
            From.Y + (Target.Y - From.Y) * T, From.Z + (Target.Z - From.Z) * T + 480 * T * (1 - T)), false, nil, true)
    end
    if T < 1 then return true end
    self.DropFlight = nil
    self:SetActorHiddenInGame(true)
    return false
end

function BP_Treasure_Base:PlayCollectFlight()
    if UGCGameSystem.IsServer() then return end
    local Collect = self.TreasureAppearance and self.TreasureAppearance.Collect
    if not Collect or self.LastCollectStart == Collect.Start or not UE.IsValid(self.StaticMesh) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local State = UGCGameSystem.GetGameState()
    if not UE.IsValid(PC) or not UE.IsValid(State) then return end
    self:StopDropBurst()
    self.LastCollectStart = Collect.Start
    self.DropFlight = { PC = PC, Collect = Collect, From = self.StaticMesh:K2_GetComponentLocation(),
        Elapsed = State:GetServerWorldTimeSeconds() - Collect.Start }
    PC:SetCoffinVisual(self, self.TickCollectFlight)
end

function BP_Treasure_Base:RefreshPresentation()
    if UE.IsValid(self.TreasureRegistry) then self.TreasureRegistry:UpdateHeldTreasure(self) end
    self:ApplyTreasureScale(self.TreasureScale)
    if not UGCGameSystem.IsServer() then self:RefreshAuthenticateResult() end
    if self.TreasureState == self.STATE_COLLECTING then
        if not UGCGameSystem.IsServer() then self:PlayCollectFlight() end
        return
    end
    if self:IsCoffinDrop() then
        local Mesh = UE.IsValid(self.StaticMesh) and self.StaticMesh.StaticMesh
        local Box = UE.IsValid(Mesh) and Mesh:GetBoundingBox()
        if Box and Box.Min and Box.Max then
            local Rest = Vector.New(-(Box.Min.X + Box.Max.X) / 2, -(Box.Min.Y + Box.Max.Y) / 2, -Box.Min.Z)
            if UGCGameSystem.IsServer() or not self:PlayDropBurst(Rest) then
                self.StaticMesh:K2_SetRelativeLocation(Rest, false, nil, true)
            end
        end
    elseif not self:IsHeld() and not self:IsPlaced() then return end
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

--- 通知游客展品状态变化并刷新本机表现。
--- 执行端：仅客户端
function BP_Treasure_Base:OnRep_TreasureState()
    if UGCGameSystem.IsServer() then return end
    if self.VisitTargetChanged then
        self.VisitTargetChanged:Broadcast(self:IsPlaced(), self.DisplayTableName)
    end
    self:RefreshPresentation()
end

--- 持有者同步后更新手持索引和显示。
--- 执行端：仅客户端
function BP_Treasure_Base:OnRep_HolderKey()
    if UGCGameSystem.IsServer() then return end
    self:RefreshPresentation()
end

-- 等待附着和移动复制落地，再看网格实际位置与近期渲染记录。
--- 记录展品附着目标、底面位置和渲染状态。
--- 执行端：双端可用
---@param Treasure BP_Treasure_Base_C 成品宝物实例
---@param Name string 展台名称
local function LogDisplay(Treasure, Name)
    local Mesh = Treasure.StaticMesh
    if not Mesh or not UGCObjectUtility.IsObjectValid(Mesh) then return end
    local Parent = Treasure:GetAttachParentActor()
    local Center, Extent = Mesh:GetBoundsOirgin(), Mesh:GetBoundsBoxExtent()
    if not Center or not Extent then return end
    local Rendered = "server"
    if not UGCGameSystem.IsServer() then
        Rendered = tostring(Treasure:WasRecentlyRendered(RecentRenderWindow))
    end
    ugcprint(string.format("[BP_Treasure_Base] 展台=%s 父=%s 网格底面=(%.1f,%.1f,%.1f) 可见=%s 近期渲染=%s",
        Name, Parent and UGCObjectUtility.GetObjectName(Parent) or "nil",
        Center.X, Center.Y, Center.Z - Extent.Z, tostring(Mesh:IsVisible()), Rendered))
end

--- 展台名称变化后通知游客并安排附着检查。
--- 执行端：仅客户端
function BP_Treasure_Base:OnRep_DisplayTableName()
    if UGCGameSystem.IsServer() then return end
    self:CancelDisplayCheck()
    local Name = self.DisplayTableName
    if self.VisitTargetChanged then
        self.VisitTargetChanged:Broadcast(self:IsPlaced(), Name)
    end
    if Name and Name ~= "" then
        self.DisplayCheck = UGCTimerUtility.CreateLuaTimer(DisplayCheckDelay, function()
            if not UGCObjectUtility.IsObjectValid(self) then return end
            self.DisplayCheck = nil
            if self:IsPlaced() and self.DisplayTableName == Name then
                LogDisplay(self, Name)
            end
        end, false)
    end
end

--- 取消待执行的展台检查。
--- 执行端：仅客户端
function BP_Treasure_Base:CancelDisplayCheck()
    if UGCGameSystem.IsServer() then return end
    if self.DisplayCheck then
        UGCTimerUtility.RemoveLuaTimer(self.DisplayCheck)
        self.DisplayCheck = nil
    end
end

-- 仅释放仍属于自己的槽位，防止旧宝物销毁时清掉新展品。
--- 停止收益并释放仍指向本件成品的展台。
--- 执行端：仅服务端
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
--- 撤销本件成品对角色搬运姿势的占用。
--- 执行端：仅服务端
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
--- 查找对应存档条目并绑定持有者背包格。
--- 执行端：仅服务端
---@param Key number 持有者的玩家标识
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
--- 尝试将成品附着到角色并更新存档。
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn_C 目标玩家角色
---@param Table AActor|nil 取下成品的来源展台，从背包拿出时可为空
---@return boolean 是否成功拿起成品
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
            UGCActorComponentUtility.AttachToActor(self, Table.DisplayAnchor or Table, Keep, Keep, Keep, "")
        end
        ugcprint("[BP_Treasure_Base] 抱起失败，未附着到角色")
        return false
    end

    if Table and not self:SaveDisplayTableID(0) then
        UGCActorComponentUtility.DetachFromParent(UGCActorComponentUtility.GetRootComponent(self), true, false)
        if OldPos then UGCActorComponentUtility.SetActorLocation(self, OldPos) end
        UGCActorComponentUtility.AttachToActor(self, Table.DisplayAnchor or Table, Keep, Keep, Keep, "")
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

--- 保存成品对应的展台编号。
---@param TableID number 展台编号，0 表示未摆放
---@param bPlacing boolean 是否正在摆上展台
---@return boolean 是否成功写入展示状态
function BP_Treasure_Base:SaveDisplayTableID(TableID, bPlacing)
    if not UGCGameSystem.IsServer() then return false end
    if not self.ArchiveEntry then return true end
    if self.ArchiveEntry.Actor == self and UE.IsValid(self.ArchiveState)
        and self.ArchiveState:SaveTreasureDisplay(self.ArchiveEntry, TableID, bPlacing) then return true end
    ugcprint("[BP_Treasure_Base] 展台写档失败 OwnerKey=" .. tostring(self.OwnerKey) .. " TableID=" .. tostring(TableID))
    return false
end

-- 回滚时同时恢复世界变换和父对象，避免沿用新布局的相对坐标。
function BP_Treasure_Base:RestoreDisplayTransform(Previous)
    if not UGCGameSystem.IsServer() then return end
    local Actors = UGCActorComponentUtility
    if self:GetAttachParentActor() then Actors.DetachFromParent(Previous.Root, true, false) end
    Actors.SetActorRotation(self, Previous.Rotation)
    Actors.SetActorLocation(self, Previous.Location)
    if UE.IsValid(Previous.Parent) then
        local Keep = EAttachmentRule.KeepWorld
        Actors.AttachToActor(self, Previous.Parent, Keep, Keep, Keep, "")
        if self:GetAttachParentActor() ~= Previous.Parent then
            ugcprint("[BP_Treasure_Base] 还原附着失败 OwnerKey=" .. tostring(self.OwnerKey))
        end
    end
end

-- 摆放、重登和升级共用。用宝物世界包围盒底面中心对齐台面后，按世界变换附着。
function BP_Treasure_Base:AlignToDisplay(Table, Top)
    if not UGCGameSystem.IsServer() then return nil end
    local Actors = UGCActorComponentUtility
    local Anchor = Table.DisplayAnchor or Table
    local Mesh = self.StaticMesh
    if not Top or not UE.IsValid(Anchor) or not UE.IsValid(Mesh) then return nil end
    local Rotation = Actors.GetActorRotation(Table)
    local Previous = {
        Root = Actors.GetRootComponent(self), Parent = self:GetAttachParentActor(),
        Location = Actors.GetActorLocation(self), Rotation = Actors.GetActorRotation(self),
    }
    if not Rotation or not Previous.Root or not Previous.Location or not Previous.Rotation then return nil end
    Actors.DetachFromParent(Previous.Root, true, false)
    if self:GetAttachParentActor() then return nil end
    Actors.SetActorRotation(self, Rotation)
    self:ApplyTreasureScale(self.TreasureScale)
    local Pos = Actors.GetActorLocation(self)
    local Center, Extent = Mesh:GetBoundsOirgin(), Mesh:GetBoundsBoxExtent()
    if not Pos or not Center or not Extent or Extent.Z <= 0 then
        self:RestoreDisplayTransform(Previous)
        return nil
    end
    local Target = Vector.New(Top.X - (Center.X - Pos.X), Top.Y - (Center.Y - Pos.Y),
        Top.Z - (Center.Z - Pos.Z - Extent.Z))
    Actors.SetActorLocation(self, Target)
    local Keep = EAttachmentRule.KeepWorld
    Actors.AttachToActor(self, Anchor, Keep, Keep, Keep, "")
    if self:GetAttachParentActor() ~= Anchor then
        self:RestoreDisplayTransform(Previous)
        ugcprint("[BP_Treasure_Base] 展品附着失败 TableID=" .. tostring(GameData.GetDisplayTableID(Table)))
        return nil
    end
    return Previous
end

--- 将成品摆到指定台面并开始计算收益。
--- 执行端：仅服务端
---@param Table AActor 领地展台实例
---@param Top FVector 目标世界坐标（厘米）
---@param bRestoring boolean|nil 是否从存档恢复摆放
---@return boolean 摆放及必要的存档更新是否成功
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

    local Name = GameData.GetDisplayName(Table)
    if not Name or Name == "" or (not bRestoring and not self:GetAttachParentActor()) then return false end
    local Previous = self:AlignToDisplay(Table, Top)
    if not Previous then return false end
    local TableID = GameData.GetDisplayTableID(Table)
    if not bRestoring and not self:SaveDisplayTableID(TableID, true) then
        self:RestoreDisplayTransform(Previous)
        return false
    end
    self:FinishDisplay(Table, Name)
    return true
end

-- 单件和批量摆放都在附着、存档成功后才切换展台占用并开始结算。
function BP_Treasure_Base:FinishDisplay(Table, Name)
    if not UGCGameSystem.IsServer() then return end
    Table.DisplayedTreasure = self
    self.DisplayTable = Table
    self.DisplayTableName = Name
    self.HolderKey = 0
    self.TreasureState = self.STATE_PLACED
    self:ReleaseCarryPose()
    self:RefreshPresentation()
    LogDisplay(self, Name)
    self:StartIncome()
end

return BP_Treasure_Base
