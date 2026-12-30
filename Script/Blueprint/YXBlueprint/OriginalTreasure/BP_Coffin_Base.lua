---@class BP_Coffin_Base_C:BP_OriginalTreasure_Base_C
---@field CoffinStrong UActorSequenceComponent
---@field CoffinKnock UActorSequenceComponent
---@field CoffinLight UActorSequenceComponent
---@field LidMesh UStaticMeshComponent
---@field CoffinLight UActorSequenceComponent
---@field CoffinKnock UActorSequenceComponent
---@field CoffinStrong UActorSequenceComponent
---@field CoffinID int32
--Edit Below--
local BP_Coffin_Base = {}
local Base = require("Script.Blueprint.YXBlueprint.OriginalTreasure.BP_OriginalTreasure_Base")
BP_Coffin_Base = setmetatable({}, {__index = Base})
BP_Coffin_Base.__index = Base

BP_Coffin_Base.bIsCoffin = true
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local Rules = UGCGameSystem.UGCRequire("Script.YX_StealXConfig").Coffin

---服务端。棺材使用独立表和原尺寸，不参与宝物尺寸、隐藏款与词条抽取。
function BP_Coffin_Base:LoadConfig(SavedScale, TypeID)
    if not UGCGameSystem.IsServer() then return false end
    local ID = TypeID or -self.CoffinID
    local Row = GameData.GetCoffinConfig(ID)
    if not Row or Row.AppraisalTime < 0 then return false end
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    if not Index or not Index.ByArea[Row.AreaID] or ((Rules.RewardWeights[5] or 0) > 0
        and #GameData.GetCoffinRarePool(Row, Index) == 0) then
        ugcprint("[BP_Coffin_Base] 区域奖励池或保底列表为空 CoffinID=" .. Row.CoffinID)
        return false
    end
    if not self:ApplyOriginalTreasureMesh(Row) then return false end
    self.Config, self.TypeID, self.CoffinID = Row, ID, Row.CoffinID
    self.OriginalTreasureAppearanceTypeID = ID
    self.Hidden, self.TraitMask = 0, 0
    self:SetOriginalTreasureScale(1)
    return true
end

---双端。保留蓝图的根节点层级，避免客户端异步生成时重新挂接棺盖。
function BP_Coffin_Base:ApplyOriginalTreasureMesh(Row)
    Row = Row or GameData.GetCoffinConfig(self.OriginalTreasureAppearanceTypeID)
    if not Row or not UE.IsValid(Row.CoffinMesh) or not UE.IsValid(self.StaticMesh) then return false end
    self.StaticMesh:SetStaticMesh(Row.CoffinMesh)
    self:AlignMeshToPivot(Row.CoffinMesh)
    if not UGCGameSystem.IsServer() then
        self.bHasCoffinLid = UE.IsValid(self.LidMesh) and UE.IsValid(Row.LidMesh)
        if UE.IsValid(self.LidMesh) then
            self.LidMesh:SetCollisionEnabled(0)
            self.LidMesh:SetHiddenInGame(not self.bHasCoffinLid, false)
            if self.bHasCoffinLid then
                self.LidMesh:SetStaticMesh(Row.LidMesh)
                self:SyncCoffinLid()
            end
        end
        self:RefreshCoffinMotion()
    end
    return true
end

---客户端。抱起动画会把棺身移到手部插槽，棺盖只跟随世界变换。
function BP_Coffin_Base:SyncCoffinLid()
    if UGCGameSystem.IsServer() then return end
    if not self.bHasCoffinLid or not UE.IsValid(self.LidMesh) or not UE.IsValid(self.StaticMesh) then return end
    self.LidMesh:K2_SetWorldTransform(self.StaticMesh:K2_GetComponentToWorld(), false, nil, true)
end

function BP_Coffin_Base:CanReceiveMutation()
    return false
end

function BP_Coffin_Base:CalcIncubateTime()
    if not UGCGameSystem.IsServer() then return end
    return self.Config.AppraisalTime
end

---客户端。棺身由 ActorSequence 驱动，独立棺盖跟随棺身并叠加向上跳动。
function BP_Coffin_Base:TickCoffinLid(DeltaTime)
    if UGCGameSystem.IsServer() then return false end
    if not self.bHasCoffinLid or not self.MotionStage or not UE.IsValid(self.LidMesh)
        or not UE.IsValid(self.StaticMesh) then return false end
    self:SyncCoffinLid()
    if self.MotionStage > 1 then
        self.LidTime = self.LidTime + DeltaTime
        local Lift = (self.MotionStage == 2 and 3 or 9) * (1 + 0.7 * math.sin(self.LidTime * (6 + 4 * self.MotionStage)))
        local Pos = self.StaticMesh:K2_GetComponentLocation()
        self.LidMesh:K2_SetWorldLocation(Vector.New(Pos.X, Pos.Y, Pos.Z + Lift), false, nil, true)
    end
    return true
end

---客户端。序列在蓝图中设为循环，只在阶段变化或重新进入可见范围时启动。
function BP_Coffin_Base:SetCoffinStage(Stage)
    if not UGCGameSystem.IsServer() then
        if self.MotionStage == Stage then return end
        if UE.IsValid(self.MotionSequence) then self.MotionSequence:StopPlay() end
        self.MotionSequence, self.MotionStage, self.NextKnock = nil, nil, nil
        if UE.IsValid(self.GoldFX) then self.GoldFX:K2_DestroyComponent(self.GoldFX) end
        self.GoldFX, self.NextGold = nil, nil
        if UE.IsValid(self.LidController) then self.LidController:SetCoffinVisual(self, nil) end
        self.LidController = nil
        if self.bHasCoffinLid then self:SyncCoffinLid() end
        if not Stage then return end
        local Sequence = ({ self.CoffinLight, self.CoffinKnock, self.CoffinStrong })[Stage]
        if not UE.IsValid(Sequence) then return end
        self.MotionStage, self.MotionSequence = Stage, Sequence
        Sequence:StartPlay(0, true)
        if self.bHasCoffinLid then
            self.LidTime = 0
            self.LidController = UGCGameSystem.GetLocalPlayerController()
            if UE.IsValid(self.LidController) then self.LidController:SetCoffinVisual(self, self.TickCoffinLid) end
        end
    end
end

---客户端。表现由同步状态与剩余鉴定量驱动，重连也能恢复当前阶段。
function BP_Coffin_Base:StopCoffinMotion()
    if UGCGameSystem.IsServer() then return end
    if self.MotionTimer then
        UGCTimerUtility.RemoveLuaTimer(self.MotionTimer)
        self.MotionTimer = nil
    end
    self:SetCoffinStage(nil)
end

function BP_Coffin_Base:RefreshCoffinMotion()
    if UGCGameSystem.IsServer() then return end
    if not self:IsIncubating() and not self:IsHatched() then
        self:StopCoffinMotion()
        return
    end
    -- 鉴定完成仍处于第三阶段，保留正在播放的序列和金光。
    if not self.MotionTimer then self:ScheduleCoffinMotion(0.05) end
end

---客户端。远处降低检查频率，避免对每个已鉴定棺材持续做逐帧计算。
function BP_Coffin_Base:ScheduleCoffinMotion(Delay)
    if UGCGameSystem.IsServer() then return end
    self.MotionTimer = UGCTimerUtility.CreateLuaTimer(Delay, function()
        if not UE.IsValid(self) or not self.MotionTimer then return end
        self.MotionTimer = nil
        local bNear = self:UpdateCoffinMotion()
        if not UE.IsValid(self) then return end
        if not bNear then self:SetCoffinStage(nil) end
        if self:IsIncubating() or self:IsHatched() then
            self:ScheduleCoffinMotion(bNear and 0.1 or 0.5)
        end
    end, false)
end

function BP_Coffin_Base:UpdateCoffinMotion()
    if not UGCGameSystem.IsServer() then
        local Pawn = UGCGameSystem.GetLocalPlayerPawn()
        local State = UGCGameSystem.GetGameState()
        if not UE.IsValid(Pawn) or not UE.IsValid(State) or not UE.IsValid(self.StaticMesh)
            or not self.GroundMeshOffset then return end
        local Pos = UGCActorComponentUtility.GetActorLocation(Pawn)
        if not Pos or not self:IsLocalPawnNearOriginalTreasure(Pos) then return false end
        local Now = State:GetServerWorldTimeSeconds()
        local Clock = self.IncubateClock
        local Progress = 1
        if self:IsIncubating() then
            if not Clock or not Clock.Total or not Clock.FinishAt then return end
            local Work = GameData.AppraisalWork(Clock.FinishAt, Clock.NightEnd, Now)
            Progress = 1 - math.min(1, Work / math.max(Clock.Total, 0.01))
        end
        local Stage = Progress < 0.33 and 1 or Progress < 0.67 and 2 or 3
        self:SetCoffinStage(Stage)
        local Offset = self.GroundMeshOffset
        if Stage == 2 and Now >= (self.NextKnock or 0) then
            self.NextKnock = Now + 0.5
            local Sound = GameData.LoadTreasureAsset(Rules.KnockSound)
            if UE.IsValid(Sound) then
                UGCSoundManagerSystem.PlaySoundAtLocation(Sound, self:K2_GetActorLocation(), Rotator.New(0, 0, 0))
            end
        end
        if Stage == 3 and not UE.IsValid(self.GoldFX) and Now >= (self.NextGold or 0) then
            self.NextGold = Now + 1
            local FX = GameData.LoadTreasureAsset(Rules.GoldEffect)
            if UE.IsValid(FX) then
                local Height = self.DropMeshHalfSize and self.DropMeshHalfSize.Z * 2 or 0
                self.GoldFX = UGCGameSystem.SpawnEmitterAttached(FX, self.StaticMesh, "",
                    Vector.New(-Offset.X, -Offset.Y, Height - Offset.Z), Rotator.New(0, 0, 0),
                    Vector.New(1, 1, 1), (EAttachLocation and EAttachLocation.KeepRelativeOffset) or 0, true)
            end
        end
        return true
    end
end

---服务端。五件档固定留一件从本区保底名单中等概率抽取。
function BP_Coffin_Base:RollRewards()
    if not UGCGameSystem.IsServer() then return end
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    local Area = self.Config.AreaID
    local Pool = Index and Index.ByArea[Area]
    if not Pool or #Pool == 0 then return end
    local Counts, Total = {}, 0
    for N = 2, 5 do
        local Weight = Rules.RewardWeights[N] or 0
        if Weight > 0 then
            Total = Total + Weight
            Counts[#Counts + 1] = { Limit = Total, Count = N }
        end
    end
    local Choice = GameData.PickTreasureEntry(Counts)
    if not Choice then return end
    local Rare = GameData.GetCoffinRarePool(self.Config, Index)
    if #Rare == 0 and (Rules.RewardWeights[5] or 0) > 0 then return end
    local Rewards = {}
    for I = 1, Choice.Count do
        local Pick = GameData.PickTreasureEntry(I == 5 and Rare or Pool)
        local Scale, Hidden = GameData.RollTreasureAttributes(Pick.Row)
        Rewards[I] = { TypeID = Pick.TypeID, Scale = Scale, Hidden = Hidden,
            TraitMask = GameData.RollTreasureTraits(), MutationMask = 0, TableID = 0 }
    end
    return Rewards
end

---服务端。控制器已筛选距离和主人，先写档再公开掉落。
function BP_Coffin_Base:CompleteAuthentication()
    if not UGCGameSystem.IsServer() then return false end
    if self.bOpening or not self:IsHatched() or not self.AppraisalEntry then return false end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(self.IncubateOwnerKey)
    local State = UE.IsValid(PC) and UGCGameSystem.GetPlayerStateByPlayerController(PC)
    if not UE.IsValid(State) or PC:IsTrapped() then return false end
    self.bOpening = true
    local Rewards = self:RollRewards()
    if not Rewards or not State:OpenCoffin(self, Rewards) then
        self.bOpening = false
        ugcprint("[BP_Coffin_Base] 开启失败，保留棺材 CoffinID=" .. self.CoffinID .. " Key=" .. self.IncubateOwnerKey)
        if UE.IsValid(PC.YXWidgetMangerComponent) then
            PC.YXWidgetMangerComponent:ShowTipsUI_Server(Rewards and "开棺失败，请稍后重试" or "区域宝物或保底配置无效")
        end
        return false
    end
    UGCActorComponentUtility.DestroyActor(self)
    return true
end

return BP_Coffin_Base
