---@class YXDumbbellTrainingComponent_C:ActorComponent
--Edit Below--
local YXDumbbellTrainingComponent = {}

local HandSocket = "item_lSocket"
local SpeedAttribute = "UGCGeneralMoveSpeedScale"
local WalkSpeedCm = 180
local DefaultWalkScaleCap = 0.25
-- 只接管双臂，保留原版移动姿势的前倾与躯干转动。双臂槽未生效时再回退到上身槽。
local CurlSlots = { "PostAO_LeftRightArm", "PostAO_UpBody", "PreAO_UpBody" }
local MoveBlend = 0.14
local MoveStartSpeed, MoveStopSpeed = 18, 6
local HolsterSettleSeconds = 0.25
local HolsterTimeoutSeconds = 1.5
local BlockedStateTagNames = {
    "PawnState.Pose.Crouch", "PawnState.Pose.Prone", "PawnState.Action.Vault",
}
local BlendTime = 0.06
-- 拔出武器时立刻让出动作槽。仅淡出举铃的权重，不推迟换武器或攻击。
local WeaponBlendOut = 0.16
-- 普通收尾先接住弯举末帧，再逐渐把双臂交还给待机。
local EndBlendIn, EndBlendOut = 0.10, 0.18
local TransitionBlend = 0.025
-- 覆盖一次 33 ms 的表现轮询，在起手尚有权重时接入下一段。
local StartLead = 0.055
local StartBlendOut = 0.12
local JoinBlend = 0.045
local AnimationRetryInterval = 0.2

-- 收益只使用服务端经过的秒数。保留原来常速训练的起算时间，独立于素材和播放倍率。
local RewardDelaySeconds = 2.133333
-- 以下仅供客户端表现。低点前后各 0.15 秒内请求收起，直接接入收尾。
local StowTolerance = 0.15
local StartSeconds, LoopSeconds, EndSeconds = 64 / 30, 2, 0.5
-- 当前左手素材的零基帧号。按左肘弯曲角匹配起手帧与移动循环帧，后半段沿用相同的放低动作。
local StartToLoopFrames = { {0, 0}, {4, 0}, {8, 9}, {12, 13.5}, {20, 19}, {24, 22}, {34, 30}, {64, 60} }
-- BicepCurl_L_Walk 每轮包含三次右臂摆动。每次摆臂的第 12/20 帧对齐左脚向前越过右脚。
local ArmPeriod, LeftPassPhase = LoopSeconds / 3, 0.60
-- 每次采样最多持续 1.6 秒。只在采样窗口中读取脚骨，小误差分摊到后续 0.65 秒。
local GaitWindow, CorrectionSeconds = 1.6, 0.65
local IgnoreShift, BlendShift = 0.015, 0.11

-- 仅供本模块使用。搬运、爬绳和现有训练都有自己的动画或移动状态。
function YXDumbbellTrainingComponent.CanUse(Pawn)
    if not Pawn:IsAlive() or Pawn:NeedsCarryPose() then return false end
    -- 返程绳逻辑关闭，保留旧代码。
    -- local climbing = Pawn.YXRopeClimbingComponent
    -- if UE.IsValid(climbing) and climbing:IsUsingRope() then return false end
    local State = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    return UE.IsValid(State) and State.StrengthTrainingState ~= "active"
end

-- 仅供本模块使用。通过原生武器槽判定空手，背包里可以有武器。
function YXDumbbellTrainingComponent.HasEquippedWeapon(Pawn)
    local Slot = UGCWeaponManagerSystem.GetCurrentWeaponSlot(Pawn)
    if Slot ~= nil then return Slot ~= ESurviveWeaponPropSlot.SWPS_None end
    return UE.IsValid(UGCWeaponManagerSystem.GetCurrentWeapon(Pawn))
end

function YXDumbbellTrainingComponent:IsTraining()
    return self.Session ~= nil or self.Holster ~= nil or self.Visual ~= nil
end

-- 收铲期间拦截迟到的首击。重新装备后立刻允许挥击，不等待训练模型销毁消息。
function YXDumbbellTrainingComponent:BlocksShovelSwing()
    return self.Holster ~= nil or (self:IsTraining() and not YXDumbbellTrainingComponent.HasEquippedWeapon(self:GetOwner()))
end

-- 仅供本模块使用。专服只接受来自实际背包物品的配置，等级从玩家存档读取。
function YXDumbbellTrainingComponent.ReadTraining(Pawn, Item)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(Item) or not UE.IsValid(Item.TrainingTable) or not UE.IsValid(Item.TrainingClass) then
        return nil, "missing_item_config"
    end
    local State = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    if not UE.IsValid(State) or not State.bStrengthLoaded then return nil, "loading" end
    local Level = State.DumbbellLevel or 1
    local Row = UGCGameSystem.GetDataTableDataByRowName(Item.TrainingTable, string.format("Lv%d", Level))
    if not Row or Row.Level ~= Level then return nil, "missing_level" end
    local Amount = BigNumber.ParseConfig(Row.BaseStrength)
    if not Amount or Amount == "0" then return nil, "invalid_strength" end
    return {
        Class = Item.TrainingClass, ItemID = Item.ItemID, Level = Level, Amount = Amount,
        Rate = math.max(0.1, math.min(4, tonumber(Row.PlaybackRate) or 1)),
    }
end

function YXDumbbellTrainingComponent:GetInteractionMode()
    local Active = self.Session or self.Visual
    if Active then
        if Active.bStopping or (Active.PendingUntil and UGCGameSystem.GetTimeSeconds(self:GetOwner()) < Active.PendingUntil) then
            return "bar_stopping"
        end
        return "bar_active"
    end
    if self.Holster then return "bar_stopping" end
end

-- 点击当帧隐藏按钮。未收到确认时允许重试，旧请求无法结束新一轮训练。
function YXDumbbellTrainingComponent:RequestStow(Controller)
    if self:GetInteractionMode() ~= "bar_active" then return false end
    local Pawn = self:GetOwner()
    local Serial = self:BeginPutDown()
    if not Serial then return false end
    if UGCGameSystem.IsServer() then
        Pawn:RPC_PutDownTrainingBar(Serial)
    else
        UnrealNetwork.CallUnrealRPC(Controller, Pawn, "RPC_PutDownTrainingBar", Serial)
    end
    return true
end

function YXDumbbellTrainingComponent:BeginPutDown()
    local Active = self.Session or self.Visual
    if not Active or Active.bStopping then return end
    local Pawn = self:GetOwner()
    local Now = UGCGameSystem.GetTimeSeconds(Pawn)
    if Active.PendingUntil and Now < Active.PendingUntil then return end
    Active.PendingUntil = Now + 2
    if Active == self.Visual then
        -- 按点击时的动作决定收尾，避免等待专服回复时跨过最低点。
        Active.Elapsed = math.max(Active.Elapsed, (Now - Active.LocalStart) * Active.Rate)
        YXDumbbellTrainingComponent.PlanStow(Pawn, Active)
    end
    return Active.Serial
end

-- 仅供本模块使用。按下收起时和等待收尾期间都允许起跑打断。保留训练序号直到专服确认。
function YXDumbbellTrainingComponent.FadeRunningStow(Pawn, Visual)
    if UGCGameSystem.IsServer() then return end
    if not Visual.bRunning and not YXDumbbellTrainingComponent.IsGroundRunning(Pawn, Visual) then return end
    Visual.bStowingImmediately = true
    local Prop = Visual.Prop
    if UE.IsValid(Prop) and UE.IsValid(Prop.BarModel) then Prop.BarModel:SetVisibility(false, false) end
    if Visual.bRunning then
        YXDumbbellTrainingComponent.RefreshRunningPose(Pawn)
    elseif UE.IsValid(Visual.Instance) and UE.IsValid(Visual.Montage) then
        Visual.Instance:Montage_Stop(Visual.GroundBlendOut, Visual.Montage)
        Visual.Instance, Visual.Montage = nil, nil
    end
end

-- 仅供本模块使用。末字段仅表示是否收起，-1 表示训练中，0 表示已停止收益并等待收尾。
function YXDumbbellTrainingComponent.Publish(Session)
    if not UGCGameSystem.IsServer() then return end
    local Prop = Session.Prop
    Prop.TrainingData = string.format("%d,%d,%.6f,%.6f,%d", Session.Key, Session.Serial, Session.Start, Session.Rate, Session.bStopping and 0 or -1)
    UnrealNetwork.RepLazyProperty(Prop, "TrainingData")
    Prop:ForceNetUpdate()
end

-- 仅供本模块使用。只在收到物品使用请求后记录结果。
function YXDumbbellTrainingComponent.LogPickup(Result, Reason)
    if not UGCGameSystem.IsServer() then return end
    ugcprint("[OLA] type=event module=TrainingBar side=server event=pickup result=" .. Result .. " reason=" .. Reason)
end

function YXDumbbellTrainingComponent:TryStartTraining(Item)
    if not UGCGameSystem.IsServer() then return end
    local Pawn = self:GetOwner()
    if not UE.IsValid(Pawn) or Pawn:IsActionRestricted() or self:IsTraining() then return end
    local Now = UGCGameSystem.GetTimeSeconds(Pawn)
    if Now < (self.NextRequest or 0) then return end
    self.NextRequest = Now + 0.25
    local Config, Reason = YXDumbbellTrainingComponent.ReadTraining(Pawn, Item)
    if not Config then
        YXDumbbellTrainingComponent.LogPickup("rejected", Reason)
        return
    end
    self:StartWhenReady(Pawn, Config)
    if not self:IsTraining() then return end
    local Timer
    Timer = UGCTimerUtility.CreateLuaTimer(0.033, function()
        if UE.IsValid(self) and self.ServerTimer == Timer then self:AdvanceTraining() end
    end, true, nil, 0.033, false, false)
    if not Timer then
        self:FinishTraining()
        return
    end
    self.ServerTimer = Timer
end

-- 跑步机已经锁住移动。上机时摘掉哑铃限速，下机后按新面板速度重新限速。
function YXDumbbellTrainingComponent:UpdateWalkLimit(bRunning)
    if not UGCGameSystem.IsServer() then return end
    local Session = self.Session
    if not Session then return end
    local Pawn = self:GetOwner()
    if not UE.IsValid(Pawn) then return end
    if bRunning or Session.bAllowGroundRun then
        if Session.Modifier then
            UGCAttributeSystem.RemoveGameAttributeOperation(Pawn, Session.Modifier)
            Session.Modifier = nil
        end
        return
    end
    if Session.Modifier then return end
    if not Pawn:IsAlive() then
        self:FinishTraining()
        return
    end
    local MoveScale = UGCAttributeSystem.GetGameAttributeValue(Pawn, SpeedAttribute) or 1
    local Movement = Pawn:GetCharacterMovementComponent()
    local MaxSpeed = UE.IsValid(Movement) and Movement:GetMaxSpeed() or 0
    local ScaleCap = MaxSpeed > 0 and MoveScale * WalkSpeedCm / MaxSpeed or DefaultWalkScaleCap
    local Modifier = UGCAttributeSystem.AddGameAttributeOperation(Pawn, SpeedAttribute, EAttrOperator.Set,
        math.min(MoveScale, ScaleCap, DefaultWalkScaleCap))
    if Modifier == nil or Modifier == "" then
        self:FinishTraining()
        YXDumbbellTrainingComponent.LogPickup("rejected", "walk_limit_failed")
        return
    end
    Session.Modifier = Modifier
end

-- 仅供本模块使用。切换为空手后再次检查背包、角色和训练状态。
function YXDumbbellTrainingComponent:StartWhenReady(Pawn, Config)
    if not UGCGameSystem.IsServer() then return end
    if not YXDumbbellTrainingComponent.CanUse(Pawn) or not UE.IsValid(Pawn.Mesh) then
        YXDumbbellTrainingComponent.LogPickup("rejected", "pawn_busy")
        return
    end
    -- 收武器前和收好后都查一次姿态，避免把蹲趴中的玩家强制拉起。
    if Pawn:IsCrouching() or Pawn:IsProning() then
        YXDumbbellTrainingComponent.LogPickup("rejected", "crouched_or_prone")
        return
    end
    if (UGCBackpackSystemV2.GetItemCountV2(Pawn, Config.ItemID) or 0) < 1 then
        YXDumbbellTrainingComponent.LogPickup("rejected", "missing_item")
        return
    end
    if YXDumbbellTrainingComponent.HasEquippedWeapon(Pawn) then
        local Now = UGCGameSystem.GetTimeSeconds(Pawn)
        self.Holster = { ReadyAt = Now + HolsterSettleSeconds, ExpiresAt = Now + HolsterTimeoutSeconds, Config = Config }
        -- 先使旧挥击和挥空补判失效，再请求收武器。仍等空手确认后才生成模型。
        Pawn.ShovelInterruptSerial = (Pawn.ShovelInterruptSerial or 0) + 1
        local Controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(Pawn)
        if UE.IsValid(Controller) then Controller:InterruptShovelSwing(Pawn) end
        UGCWeaponManagerSystem.SwitchWeaponBySlot(Pawn, ESurviveWeaponPropSlot.SWPS_None, false)
        YXDumbbellTrainingComponent.LogPickup("pending", "holstering_weapon")
        return
    end

    local State = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    local Key = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn))
    if not UE.IsValid(State) or not State.bStrengthLoaded or not Key or Key <= 0 then return end
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) then
        YXDumbbellTrainingComponent.LogPickup("rejected", "game_state_unavailable")
        return
    end
    -- 每人只生成自己的表现 Actor。物品本身始终留在背包。
    if not UE.IsValid(Config.Class) then return end
    local Prop = UGCActorComponentUtility.SpawnActor(Pawn, Config.Class, Pawn:K2_GetActorLocation(),
        Rotator.New(0, 0, 0), Vector.New(1, 1, 1), Pawn)
    if not UE.IsValid(Prop) or not UE.IsValid(Prop.BarModel) then
        if UE.IsValid(Prop) then Prop:K2_DestroyActor() end
        YXDumbbellTrainingComponent.LogPickup("rejected", "model_unavailable")
        return
    end

    -- 平地跑步开关来自本轮生成的 BP_Dumbbell，不改共享的限制列表。
    local bAllowGroundRun = Prop.bAllowGroundRun ~= false
    local BlockedTags = {}
    local Count = #BlockedStateTagNames + (bAllowGroundRun and 0 or 1)
    for Index = 1, Count do
        local Name = BlockedStateTagNames[Index] or "PawnState.Action.Sprint"
        local Tag = UGCGameplayTagSystem.RequestGameplayTag(Name)
        if Tag == nil or not UGCGameplayTagSystem.IsValidTag(Tag) then
            Prop:K2_DestroyActor()
            YXDumbbellTrainingComponent.LogPickup("rejected", "action_tag_unavailable")
            return
        end
        BlockedTags[Index] = Tag
    end

    -- 训练至收尾结束期间持有各一层禁用计数，不影响搬运等其他系统的限制。
    for _, Tag in ipairs(BlockedTags) do
        UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Tag, true, true)
    end
    self.NextSerial = (self.NextSerial or 0) + 1
    local Session = {
        Prop = Prop, State = State, Key = Key, Serial = self.NextSerial,
        BlockedTags = BlockedTags, bAllowGroundRun = bAllowGroundRun,
        Start = GameState:GetServerWorldTimeSeconds(), Rate = Config.Rate, Amount = Config.Amount,
        Paid = 0,
    }
    self.Session = Session
    Prop.TrainingComponent = self
    self:UpdateWalkLimit(State.bRunningMachine)
    if self.Session ~= Session then return end
    YXDumbbellTrainingComponent.Publish(Session)
    ugcprint("[OLA] type=event module=TrainingBar side=server event=pickup result=accepted reason=started level="
        .. Config.Level .. " base=" .. Config.Amount .. " rate=" .. Config.Rate .. " serial=" .. Session.Serial)
end

function YXDumbbellTrainingComponent:RequestStopTraining(Serial)
    if not UGCGameSystem.IsServer() then return end
    local Session = self.Session
    if not Session or Session.Serial ~= Serial or Session.bStopping then return end
    -- 结清专服收到请求时已满的整秒，之后只保留模型和姿态限制。
    self:AdvanceTraining()
    if self.Session ~= Session then return end
    local Pawn = self:GetOwner()
    if Session.State.bRunningMachine or YXDumbbellTrainingComponent.IsGroundRunning(Pawn, Session) then
        self:FinishTraining()
        return
    end
    Session.bStopping = true
    -- 只用于丢失回执时回收。慢速素材预留更长时间，客户端不按此时间调整播放速度。
    Session.CleanupAt = UGCGameSystem.GetTimeSeconds(Pawn) + math.max(4, 1 + 3 / Session.Rate)
    if Session.Paid > 0 then Session.State:SaveStrength() end
    YXDumbbellTrainingComponent.Publish(Session)
end

-- 仅接受本次已停止收益的训练回执，客户端不能指定结算秒数或力量值。
function YXDumbbellTrainingComponent:ConfirmStow(Serial)
    if not UGCGameSystem.IsServer() then return end
    local Session = self.Session
    if Session and Session.bStopping and Session.Serial == Serial then self:FinishTraining() end
end

function YXDumbbellTrainingComponent:FinishTraining()
    if not UGCGameSystem.IsServer() then return end
    if self.ServerTimer then
        UGCTimerUtility.RemoveLuaTimer(self.ServerTimer)
        self.ServerTimer = nil
    end
    self.Holster = nil
    local Session = self.Session
    if not Session then return end
    self.Session = nil
    local Prop = Session.Prop
    Session.Prop = nil
    if UE.IsValid(Prop) and Prop.TrainingComponent == self then
        Prop.TrainingComponent = nil
        Prop:K2_DestroyActor()
    end
    local Pawn = self:GetOwner()
    if UE.IsValid(Pawn) then
        if Session.Modifier then UGCAttributeSystem.RemoveGameAttributeOperation(Pawn, Session.Modifier) end
        for _, Tag in ipairs(Session.BlockedTags) do
            UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Tag, false, false)
        end
    end
    if not Session.bStopping and Session.Paid > 0 and UE.IsValid(Session.State) then Session.State:SaveStrength() end
end

-- 仅供本模块使用。专服按起训等待后的整秒结算，慢帧跨过的间隔补齐。
function YXDumbbellTrainingComponent:AdvanceTraining()
    if not UGCGameSystem.IsServer() then return end
    local Pawn = self:GetOwner()
    if not UE.IsValid(Pawn) or not YXDumbbellTrainingComponent.CanUse(Pawn) then
        self:FinishTraining()
        return
    end
    local Holster = self.Holster
    if Holster then
        local Now = UGCGameSystem.GetTimeSeconds(Pawn)
        if Now >= Holster.ExpiresAt then
            self:FinishTraining()
        elseif Now >= Holster.ReadyAt and not YXDumbbellTrainingComponent.HasEquippedWeapon(Pawn) then
            self.Holster = nil
            self:StartWhenReady(Pawn, Holster.Config)
            if not self:IsTraining() then self:FinishTraining() end
        end
        return
    end
    local Session = self.Session
    if not Session or not UE.IsValid(Session.Prop) or Session.Prop.TrainingComponent ~= self
        or not UE.IsValid(Session.State) then
        self:FinishTraining()
        return
    end
    -- 换武器与手动收起分开。切换时只结算已经练满的整秒，不再等待循环结束。
    local bSwitchedWeapon = YXDumbbellTrainingComponent.HasEquippedWeapon(Pawn)
    if Session.bStopping then
        if bSwitchedWeapon or Session.State.bRunningMachine or UGCGameSystem.GetTimeSeconds(Pawn) >= Session.CleanupAt
            or YXDumbbellTrainingComponent.IsGroundRunning(Pawn, Session) then
            self:FinishTraining()
        end
        return
    end
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) then
        if bSwitchedWeapon then self:FinishTraining() end
        return
    end
    local Seconds = GameState:GetServerWorldTimeSeconds() - Session.Start - RewardDelaySeconds
    local Count = math.max(0, math.floor(Seconds + 0.000001))
    if Session.Paid < Count then
        local State = Session.State
        local Base = BigNumber.MultiplyInt(Session.Amount, Count - Session.Paid)
        local Amount, Remainder = BigNumber.MultiplyRatio(Base, State:GetDumbbellRateBP(), State.DumbbellRemainder)
        if not Amount or not State:AddStrength(Amount) then
            self:FinishTraining()
            return
        end
        State.DumbbellRemainder = Remainder
        Session.Paid = Count
        local Controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(Pawn)
        if UE.IsValid(Controller) and UE.IsValid(Controller.YXRunningMachineComponent) then
            Controller.YXRunningMachineComponent:NotifyStep(Amount, true)
        end
    end
    if bSwitchedWeapon then self:FinishTraining() end
end

-- 跑步机负责整身单节点动画。平地举铃优先使用双臂槽，普通移动仍由原动画蓝图控制。
function YXDumbbellTrainingComponent:GetRunningAnimation()
    if UGCGameSystem.IsServer() then return end
    local Visual = self.Visual
    if not Visual or Visual.EndAt or Visual.bStowingImmediately or not UE.IsValid(Visual.Prop) then return end
    return Visual.Prop.RunningAnimation
end

-- 仅供本模块使用。客户端动作可独立变速，弯举进度只用于表现。
function YXDumbbellTrainingComponent.LoopPosition(Visual)
    local Clock = Visual.GroundClock
    if Clock then return (Clock.Offset + (Visual.Elapsed - Clock.At) * Clock.Rate) % LoopSeconds end
    return math.max(0, Visual.Elapsed - StartSeconds) % LoopSeconds
end

-- 从普通举铃上机时沿用弯举进度。先上机再拿哑铃时由跑步机对齐脚步。
function YXDumbbellTrainingComponent:EnterRunningPose()
    if UGCGameSystem.IsServer() then return end
    local Visual = self.Visual
    if not Visual then return end
    Visual.bRunning = true
    local Position
    if Visual.Phase == "rejoin" then
        Position = LoopSeconds - math.max(0, Visual.RejoinAt - Visual.Elapsed) * Visual.RejoinRate
    elseif Visual.Phase == "loop" then
        Position = YXDumbbellTrainingComponent.LoopPosition(Visual)
    elseif Visual.Phase == "start" then
        Position = Visual.Elapsed / StartSeconds * LoopSeconds
    end
    Visual.Gait, Visual.GroundClock, Visual.PlayingClock = nil, nil, nil
    Visual.RunBlendOut = nil
    Visual.RejoinAt, Visual.RejoinRate = nil, nil
    Visual.Instance, Visual.Montage, Visual.Phase = nil, nil, nil
    return Position
end

-- 离开跑步机时只调整客户端弯举相位，专服的力量计时保持不变。
function YXDumbbellTrainingComponent:LeaveRunningPose(Position)
    if UGCGameSystem.IsServer() then return end
    local Visual = self.Visual
    if not Visual or not Visual.bRunning then return end
    Visual.bRunning = nil
    local Elapsed = Visual.Elapsed
    local Cycle = math.max(0, math.ceil((Elapsed - StartSeconds) / LoopSeconds))
    local Boundary = StartSeconds + Cycle * LoopSeconds
    local Remaining = Boundary - Elapsed
    if Remaining > 0 then
        Visual.RejoinAt = Boundary
        -- 极端相位差通过混合接入，避免瞬间加速或长时间停在最低点。
        local Rate = (LoopSeconds - Position % LoopSeconds) / Remaining
        Visual.RejoinRate = math.max(0.4, math.min(2, Rate))
    end
end

-- 仅供本模块使用。其他玩家的表现也由本地控制器持有的跑步机组件播放。
function YXDumbbellTrainingComponent.RefreshRunningPose(Pawn)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local Runner = UE.IsValid(PC) and PC.YXRunningMachineComponent or nil
    if UE.IsValid(Runner) and Runner:IsPawnRunning(Pawn) then
        Runner:ApplyRunningAnim(Pawn, true)
    end
end

function YXDumbbellTrainingComponent:ReleaseVisual(Prop, BlendOut)
    if UGCGameSystem.IsServer() then return end
    local Visual = self.Visual
    if not Visual or Visual.Prop ~= Prop then return end
    if UE.IsValid(Visual.Instance) and UE.IsValid(Visual.Montage) then
        -- 销毁消息可能先于装备同步。没有收到收尾指令的中断也从当前姿势淡出。
        local Duration = BlendOut or (Visual.Phase == "end" and EndBlendOut)
            or (Visual.bStopping and BlendTime) or (Visual.bWalking and Visual.GroundBlendOut) or WeaponBlendOut
        Visual.Instance:Montage_Stop(Duration, Visual.Montage)
    end
    self.Visual = nil
    if Visual.bRunning then YXDumbbellTrainingComponent.RefreshRunningPose(self:GetOwner()) end
    if UE.IsValid(Prop) and UE.IsValid(Prop.BarModel) then Prop.BarModel:SetVisibility(false, false) end
end

-- 仅供本模块使用。每次训练只在接入时校时，之后用本地单调进度，禁止从循环退回起手。
function YXDumbbellTrainingComponent.PhaseAt(Prop, Visual, Elapsed)
    local Lead = StartLead * Visual.Rate
    if Visual.EndAt then
        local Remaining = Visual.EndAt - Elapsed
        if Remaining <= 0 then
            if -Remaining >= EndSeconds then return "done" end
            return "end", Prop.EndAnimation, EndSeconds, -Remaining, 1
        end
        if Visual.Phase == "start" then
            return "start", Prop.StartAnimation, StartSeconds, math.max(0, StartSeconds - Remaining), 1
        end
        if Visual.Phase ~= "rejoin" then
            return "loop", Prop.LoopAnimation, LoopSeconds, math.max(0, LoopSeconds - Remaining), 9999
        end
    end
    if Visual.RejoinAt and Elapsed < Visual.RejoinAt then
        local Position = LoopSeconds - (Visual.RejoinAt - Elapsed) * Visual.RejoinRate
        return "rejoin", Prop.LoopAnimation, LoopSeconds, math.max(0, Position), 1, Visual.RejoinRate
    end
    -- 跑动中拿出哑铃会直接建立平地循环时钟。即使立刻停步，也不回放起手。
    if not Visual.GroundClock and Elapsed < StartSeconds - Lead then
        return "start", Prop.StartAnimation, StartSeconds, Elapsed, 1
    end
    local Offset = math.max(0, Elapsed - StartSeconds)
    return "loop", Prop.LoopAnimation, LoopSeconds, Offset % LoopSeconds, 9999
end

-- 仅供本模块使用。按实际水平速度区分移动和站立，避免依赖冲刺状态标签。
function YXDumbbellTrainingComponent.IsWalking(Pawn, bWasWalking)
    local Movement = Pawn:GetCharacterMovementComponent()
    if not UE.IsValid(Movement) or not Movement:IsMovingOnGround() then return false end
    local Velocity = Pawn:GetVelocity()
    local Threshold = bWasWalking and MoveStopSpeed or MoveStartSpeed
    return Velocity.X * Velocity.X + Velocity.Y * Velocity.Y >= Threshold * Threshold, Velocity
end

-- 仅供本模块使用。起手切换和主动收起共用同一跑步判定，慢走和腾空时沿用普通流程。
function YXDumbbellTrainingComponent.IsGroundRunning(Pawn, Active)
    if not Active.bAllowGroundRun or not UE.IsValid(Pawn) then return false end
    local bMoving, Velocity = YXDumbbellTrainingComponent.IsWalking(Pawn, false)
    return bMoving and Velocity.X * Velocity.X + Velocity.Y * Velocity.Y > WalkSpeedCm * WalkSpeedCm
end

-- 仅供本模块使用。将当前片段的实际播放位置换算到训练的源时间，循环取模由调用方处理。
function YXDumbbellTrainingComponent.ClipPosition(Visual, Animation, Duration)
    if UGCGameSystem.IsServer() then return end
    local Instance, Montage = Visual.Instance, Visual.Montage
    if not UE.IsValid(Instance) or not UE.IsValid(Montage) or not Instance.Montage_GetPosition
        or not Instance:Montage_IsPlaying(Montage) or not UE.IsValid(Animation) then return end
    local Position = Instance:Montage_GetPosition(Montage)
    local Length = Animation:GetPlayLength()
    if Position and Position >= 0 and Length > 0 then return Position / Length * Duration end
end

-- 仅供本模块使用。持有者在点击时确定收尾时机，旁观者收到停止状态后按本机姿势衔接。
function YXDumbbellTrainingComponent.PlanStow(Pawn, Visual)
    if UGCGameSystem.IsServer() then return end
    if Visual.bStowingImmediately then return end
    YXDumbbellTrainingComponent.FadeRunningStow(Pawn, Visual)
    if Visual.bStowingImmediately or Visual.EndAt then return end
    local Prop, Elapsed = Visual.Prop, Visual.Elapsed
    if not UE.IsValid(Prop) or not Visual.Phase then
        -- 首份快照已在收起时不补播起手。
        Visual.bStowingImmediately = true
        return
    end
    local Remaining
    if Visual.Phase == "start" then
        local Position = YXDumbbellTrainingComponent.ClipPosition(Visual, Prop.StartAnimation, StartSeconds)
        Remaining = math.max(0, StartSeconds - (Position or Elapsed))
    elseif Visual.Phase == "rejoin" then
        -- 刚下跑步机，沿用正在播放的过渡，不再二次调速。
        Remaining = math.max(0, Visual.RejoinAt - Elapsed)
    else
        local Clip = Visual.bWalking and Prop.WalkingAnimation or Prop.LoopAnimation
        local Position = YXDumbbellTrainingComponent.ClipPosition(Visual, Clip, LoopSeconds)
            or YXDumbbellTrainingComponent.LoopPosition(Visual)
        Position = Position % LoopSeconds
        Remaining = LoopSeconds - Position
        if Position <= StowTolerance or Remaining <= StowTolerance then Remaining = 0 end
        -- 退出步态校正。站立循环保持原蒙太奇，移动片段变速过才需要恢复素材常速。
        Visual.Gait = nil
        if Visual.bWalking and Visual.GroundClock and Visual.GroundClock.Rate ~= 1 then
            Visual.GroundClock = { At = Elapsed, Offset = Position, Rate = 1 }
        end
    end
    Visual.EndAt = Elapsed + Remaining
    ugcprint(string.format("[OLA] type=event module=TrainingBar side=client event=stow serial=%d phase=%s remaining=%.4f rate=%.4f",
        Visual.Serial, Visual.Phase, Remaining / Visual.Rate, Visual.Rate))
end

-- 仅供本模块使用。只有持有者确认表现结束。等待专服删除模型期间不再显示或重播。
function YXDumbbellTrainingComponent.CompleteStow(Pawn, Visual)
    if UGCGameSystem.IsServer() then return end
    Visual.bStowingImmediately = true
    local Model = Visual.Prop.BarModel
    if UE.IsValid(Model) and Model:IsVisible() then Model:SetVisibility(false, false) end
    if not Visual.bStopping or Visual.bReported or UGCGameSystem.GetLocalPlayerPawn() ~= Pawn then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if UE.IsValid(PC) then
        Visual.bReported = true
        UnrealNetwork.CallUnrealRPC(PC, Pawn, "RPC_FinishDumbbellStow", Visual.Serial)
    end
end

-- 仅供本模块使用。起手中途开跑时，以正在播放的起手进度映射到同方向的弯举姿势。
function YXDumbbellTrainingComponent.StartLoopOffset(Visual)
    if UGCGameSystem.IsServer() then return end
    local Time = YXDumbbellTrainingComponent.ClipPosition(Visual, Visual.Prop.StartAnimation, StartSeconds) or Visual.Elapsed
    local Frame = Time * 30
    for Index = 2, #StartToLoopFrames do
        local A, B = StartToLoopFrames[Index - 1], StartToLoopFrames[Index]
        if Frame <= B[1] then
            local Alpha = (Frame - A[1]) / (B[1] - A[1])
            return (A[2] + Alpha * (B[2] - A[2])) / 30 % LoopSeconds
        end
    end
    return 0
end

-- 仅供本模块使用。起跑后测两次同向交叉间的周期。插值到过零时刻，避免按 33 ms 轮询间隔取整。
function YXDumbbellTrainingComponent.SampleStride(Mesh, Gait, Velocity, Now)
    if UGCGameSystem.IsServer() then return end
    local Left, Right = Mesh:GetSocketLocation("foot_l"), Mesh:GetSocketLocation("foot_r")
    local Speed = math.sqrt(Velocity.X * Velocity.X + Velocity.Y * Velocity.Y)
    local Distance = ((Left.X - Right.X) * Velocity.X + (Left.Y - Right.Y) * Velocity.Y) / Speed
    local Last, Time = Gait.Distance, Gait.Time
    Gait.Distance, Gait.Time = Distance, Now
    if not Time or Now - Time > 0.12 then
        Gait.Side, Gait.First, Gait.Half = nil, nil, nil
    end
    -- 两脚先分开至少 8 cm 才接受下次交叉，过滤原地抖动。
    local Side = Gait.Side
    if math.abs(Distance) >= 8 then Gait.Side = Distance > 0 and 1 or -1 end
    if not Side or Side * Distance > 0 or Side * Last <= 0 then return end
    if Gait.Side == Side then Gait.Side = nil end
    local Cross = Time + (Now - Time) * Last / (Last - Distance)
    if not Gait.First or (Gait.FirstSide == Side and not Gait.Half) then
        Gait.First, Gait.FirstSide, Gait.Half = Cross, Side, nil
    elseif Side ~= Gait.FirstSide then
        Gait.Half = Cross
    else
        local Period = Cross - Gait.First
        local Half = Gait.Half - Gait.First
        Gait.First, Gait.Half = Cross, nil
        if Period >= 0.38 and Period <= 0.9 and math.abs(Half / Period - 0.5) < 0.15 then
            local Phase = LeftPassPhase + (Side > 0 and 0.5 or 0) + (Now - Cross) / Period
            return Period, Phase
        end
    end
end

-- 仅供本模块使用。循环蒙太奇的进度可能跨越多轮，先折回当前片段，再换成弯举源时间。
function YXDumbbellTrainingComponent.GroundPosition(Visual)
    if UGCGameSystem.IsServer() then return end
    if Visual.bWalking then
        local Position = YXDumbbellTrainingComponent.ClipPosition(Visual, Visual.Prop.WalkingAnimation, LoopSeconds)
        if Position then return Position % LoopSeconds end
    end
    return YXDumbbellTrainingComponent.LoopPosition(Visual)
end

-- 仅供本模块使用。直接调速时保持当前蒙太奇，换槽、丢失实例或不支持调速时走原来的混合切换。
function YXDumbbellTrainingComponent.SetGroundRate(Visual, Instance, Offset, Rate)
    if UGCGameSystem.IsServer() then return false end
    if not Visual.bWalking or Visual.Instance ~= Instance or not Instance.Montage_SetPlayRate
        or not UE.IsValid(Visual.Montage) or not Instance:Montage_IsPlaying(Visual.Montage) then return false end
    local Scale = Visual.Prop.WalkingAnimation:GetPlayLength() / LoopSeconds
    Instance:Montage_SetPlayRate(Visual.Montage, Scale * Rate)
    Visual.GroundClock = { At = Visual.Elapsed, Offset = Offset, Rate = Rate / Visual.Rate }
    Visual.PlayingClock = Visual.GroundClock
    return true
end

-- 仅供本模块使用。等起跑过渡结束后测一个完整周期，长跑时按配置间隔重新测量。
function YXDumbbellTrainingComponent.UpdateGroundGait(Pawn, Visual, Instance, Velocity, Now)
    if UGCGameSystem.IsServer() then return end
    local Clock, Gait = Visual.GroundClock, Visual.Gait
    if not Velocity then
        Visual.Gait = nil
        -- 短跑还没完成采样或恰好是常速时，动画进度也可能与本地计时不同。只在停步时读一次。
        if Visual.bWalking then
            local Position = YXDumbbellTrainingComponent.GroundPosition(Visual)
            Visual.GroundClock = { At = Visual.Elapsed, Offset = Position, Rate = 1 }
        end
        return
    end
    if Clock and Clock.RestoreAt then
        if Now < Clock.RestoreAt then return end
        local Position = YXDumbbellTrainingComponent.GroundPosition(Visual)
        if not YXDumbbellTrainingComponent.SetGroundRate(Visual, Instance, Position, Clock.BaseRate) then
            Visual.GroundClock = { At = Visual.Elapsed, Offset = Position, Rate = Clock.BaseRate / Visual.Rate }
        end
    end
    if not Gait then
        Gait = { Start = Now + Visual.GaitDelay }
        Visual.Gait = Gait
    elseif Gait.bDone then
        if Visual.GaitInterval <= 0 or Now - Gait.Start < Visual.GaitInterval then return end
        Gait = { Start = Now }
        Visual.Gait = Gait
    end
    if Now < Gait.Start then return end
    if Now - Gait.Start > GaitWindow then
        Gait.bDone = true
        ugcprint("[OLA] type=event module=TrainingBar side=client event=ground_gait result=timeout serial=" .. Visual.Serial)
        return
    end
    local Period, Phase = YXDumbbellTrainingComponent.SampleStride(Pawn.Mesh, Gait, Velocity, Now)
    if not Period then return end
    Gait.bDone = true
    local Offset = YXDumbbellTrainingComponent.GroundPosition(Visual)
    local Rate = ArmPeriod / Period
    -- 右臂每轮摆三次，取最近的同相位置。小误差微调速率，大误差才交叉混合。
    local Shift = ((Phase - Offset / ArmPeriod + 0.5) % 1 - 0.5) * ArmPeriod
    local Delta = math.abs(Shift) > IgnoreShift and Shift / CorrectionSeconds or 0
    local Mode = "blend"
    if math.abs(Shift) <= BlendShift and YXDumbbellTrainingComponent.SetGroundRate(Visual, Instance, Offset, Rate + Delta) then
        Mode = "rate"
        if Delta ~= 0 then
            Visual.GroundClock.RestoreAt = Now + CorrectionSeconds
            Visual.GroundClock.BaseRate = Rate
        end
    else
        Visual.GroundClock = { At = Visual.Elapsed, Offset = (Offset + Shift) % LoopSeconds, Rate = Rate / Visual.Rate }
    end
    ugcprint(string.format("[OLA] type=event module=TrainingBar side=client event=ground_gait result=locked serial=%d period=%.4f rate=%.4f shift=%.4f mode=%s",
        Visual.Serial, Period, Rate, Shift, Mode))
end

-- 仅供本模块使用。蒙太奇仍在播放时也可能被基础姿势覆盖。
-- 只在本机弯举接近最高点时检查左肘，连续两次仍伸直才尝试下一个上身槽。
function YXDumbbellTrainingComponent.CheckCurlPose(Pawn, Visual, Offset, Now)
    if UGCGameSystem.IsServer() then return true end
    if Visual.SlotIndex >= #CurlSlots or Now < Visual.CheckPoseAt then return true end
    if Offset < 0.4 * LoopSeconds or Offset > 0.6 * LoopSeconds then return true end
    Visual.CheckPoseAt = Now + 0.08
    if Pawn ~= UGCGameSystem.GetLocalPlayerPawn() then return true end
    local Mesh = Pawn.Mesh
    local Shoulder = Mesh:GetSocketLocation("upperarm_l")
    local Elbow = Mesh:GetSocketLocation("lowerarm_l")
    local Wrist = Mesh:GetSocketLocation("hand_l")
    -- 弯举顶点约 50 度，普通待机约 140 度。点积非负表示已弯到 90 度以内。
    local Dot = (Shoulder.X - Elbow.X) * (Wrist.X - Elbow.X)
        + (Shoulder.Y - Elbow.Y) * (Wrist.Y - Elbow.Y)
        + (Shoulder.Z - Elbow.Z) * (Wrist.Z - Elbow.Z)
    if Dot >= 0 then
        Visual.bMissedCurl = nil
        Visual.CheckPoseAt = Now + 0.5 * LoopSeconds / Visual.Rate
        return true
    end
    if not Visual.bMissedCurl then
        Visual.bMissedCurl = true
        return true
    end
    return false
end

function YXDumbbellTrainingComponent:ApplyTrainingState(Prop, Data)
    if UGCGameSystem.IsServer() then return end
    local Pawn = self:GetOwner()
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(Pawn) or not UE.IsValid(GameState) then return end
    local Now = UGCGameSystem.GetTimeSeconds(Pawn)
    local Visual = self.Visual
    if Visual and Visual.Prop ~= Prop and Visual.Start >= Data.Start then return end
    -- 装备同步先到时，立即隐藏手里的哑铃。旧训练快照不能在拔铲后重播弯举。
    if YXDumbbellTrainingComponent.HasEquippedWeapon(Pawn) then
        self:ReleaseVisual(Prop, WeaponBlendOut)
        return
    end
    if not Visual or Visual.Prop ~= Prop or Visual.Serial ~= Data.Serial or Visual.Start ~= Data.Start then
        if Visual then self:ReleaseVisual(Visual.Prop) end
        local Age = math.max(0, GameState:GetServerWorldTimeSeconds() - Data.Start)
        Visual = { Prop = Prop, Serial = Data.Serial, Start = Data.Start, Rate = Data.Rate,
            LocalStart = Now - Age, Elapsed = 0, bAllowGroundRun = Prop.bAllowGroundRun ~= false,
            GroundBlendOut = math.max(0, Prop.GroundRunBlendOut or 0.18),
            GaitDelay = math.max(0, Prop.GroundGaitDelay or 0.35),
            GaitInterval = Prop.bEnableGroundGaitCorrection == false and 0 or (Prop.GroundGaitInterval or 3) }
        self.Visual = Visual
    end
    Visual.bStopping = Visual.bStopping or Data.bStopping
    Visual.Elapsed = math.max(Visual.Elapsed, (Now - Visual.LocalStart) * Visual.Rate)
    if not Visual.bStopping and Visual.PendingUntil and Now >= Visual.PendingUntil then
        -- 请求未确认时恢复正常播放并允许重试。
        Visual.PendingUntil, Visual.EndAt = nil, nil
        Visual.bStowingImmediately, Visual.bCheckedRunner = nil, nil
    end
    if Visual.bStopping or Visual.PendingUntil then
        YXDumbbellTrainingComponent.PlanStow(Pawn, Visual)
        if Visual.bStowingImmediately then
            YXDumbbellTrainingComponent.CompleteStow(Pawn, Visual)
            return
        end
    end
    local Model = Prop.BarModel
    if not UE.IsValid(Model) then return end
    if not UE.IsValid(Pawn.Mesh) then
        Model:SetVisibility(false, false)
        return
    end
    if Model:GetAttachParent() ~= Pawn.Mesh then
        local Snap = EAttachmentRule.SnapToTarget
        if not Model:K2_AttachToComponent(Pawn.Mesh, HandSocket, Snap, Snap, EAttachmentRule.KeepWorld, false) then
            Model:SetVisibility(false, false)
            return
        end
        -- 杆的长轴沿模型 X，先对齐掌心，再接受蓝图的握持修正。
        local Base = UGCMathUtility.MakeRotFromX(Vector.New(-0.0994, -0.0634, 0.9930))
        Model:K2_SetRelativeRotation(UGCMathUtility.ComposeRotators(Prop.GripRotation, Base), false, nil, true)
        Model:K2_SetRelativeLocation(Prop.GripOffset, false, nil, true)
    end
    if not Visual.bCheckedRunner then
        Visual.bCheckedRunner = true
        YXDumbbellTrainingComponent.RefreshRunningPose(Pawn)
    end
    if not Model:IsVisible() then Model:SetVisibility(true, false) end
    if Visual.bRunning then return end
    -- 允许静止起手中途转入跑步。只接管客户端表现，不提前发放力量或重置计时。
    if (not Visual.Phase or Visual.Phase == "start") and not Visual.GroundClock and not Visual.RejoinAt
        and not Visual.EndAt and Visual.Elapsed < StartSeconds and Prop.bSkipGroundRunStart ~= false
        and UE.IsValid(Prop.WalkingAnimation) and YXDumbbellTrainingComponent.IsGroundRunning(Pawn, Visual) then
        local Offset = Visual.Phase == "start" and YXDumbbellTrainingComponent.StartLoopOffset(Visual) or Visual.Elapsed % LoopSeconds
        Visual.GroundClock = { At = Visual.Elapsed, Offset = Offset, Rate = 1 }
        Visual.RunBlendOut = Visual.GroundBlendOut
    end
    local Instance = Pawn.Mesh:GetAnimInstance()
    local Phase, Animation, Duration, Offset, Repeats, RateScale = YXDumbbellTrainingComponent.PhaseAt(Prop, Visual, Visual.Elapsed)
    if Phase == "done" or not UE.IsValid(Instance) or not UE.IsValid(Animation) then
        if (Phase == "done" or Phase == "end") and (Visual.Phase == "loop" or Visual.Phase == "rejoin")
            and UE.IsValid(Visual.Instance) and UE.IsValid(Visual.Montage) then
            Visual.Instance:Montage_Stop(EndBlendOut, Visual.Montage)
            Visual.Montage = nil
        end
        if Phase == "done" then YXDumbbellTrainingComponent.CompleteStow(Pawn, Visual) end
        return
    end
    if Now < (Visual.RetryAt or 0) then return end
    local bWalking, Velocity = false, nil
    if Phase == "loop" and UE.IsValid(Prop.WalkingAnimation) then
        bWalking, Velocity = YXDumbbellTrainingComponent.IsWalking(Pawn, Visual.bWalking)
    end
    if Visual.bAllowGroundRun and Phase == "loop" and not Visual.EndAt then
        YXDumbbellTrainingComponent.UpdateGroundGait(Pawn, Visual, Instance, bWalking and Velocity or nil, Now)
        if Visual.GroundClock then
            Offset = YXDumbbellTrainingComponent.LoopPosition(Visual)
            RateScale = Visual.GroundClock.Rate
        end
    end
    if bWalking then Animation = Prop.WalkingAnimation end
    local bSameInstance = Visual.Instance == Instance
    local SlotIndex = bSameInstance and Visual.SlotIndex or 1
    if bSameInstance and Visual.Phase == Phase and Visual.bWalking == bWalking
        and Visual.PlayingClock == Visual.GroundClock then
        if Phase ~= "loop" then return end
        local bPlaying = UE.IsValid(Visual.Montage)
        if bPlaying and Now >= Visual.CheckPlayingAt then
            bPlaying = Instance:Montage_IsPlaying(Visual.Montage)
            Visual.CheckPlayingAt = Now + AnimationRetryInterval
        end
        if bPlaying then
            if YXDumbbellTrainingComponent.CheckCurlPose(Pawn, Visual, Offset, Now) then return end
            SlotIndex = SlotIndex + 1
        end
    end
    -- 同槽切换交给蒙太奇混合，避免先停旧动作时短暂露出基础姿势。
    local BlendIn = Visual.Phase == "start" and JoinBlend or (Visual.Phase and TransitionBlend or BlendTime)
    if (Phase == "loop" or Phase == "rejoin") and Visual.Phase == "loop" then BlendIn = MoveBlend end
    local BlendOut = Phase == "start" and StartBlendOut or TransitionBlend
    if Phase == "end" then
        -- 高倍速或晚到时留出混入和混出的空间，避免两段混合相互覆盖。
        local HalfRemaining = (Duration - Offset) / Visual.Rate * 0.5
        BlendIn = math.min(EndBlendIn, HalfRemaining)
        BlendOut = math.min(EndBlendOut, HalfRemaining)
    end
    if Visual.RunBlendOut then
        if bWalking then
            if not Visual.Phase or Visual.Phase == "start" then
                BlendIn = math.max(0, Prop.GroundRunBlendIn or 0.25)
            end
            BlendOut = Visual.RunBlendOut
        elseif Phase == "loop" or Phase == "rejoin" then
            -- 无限循环一般由下一段同槽动作顶替，退出混合由新动作的混入时长决定。
            BlendIn = Visual.RunBlendOut
        end
    end
    local OutTrigger = Phase == "start" and 0 or -1
    local Scale = Animation:GetPlayLength() / Duration
    local Rate, Position = Scale * Visual.Rate * (RateScale or 1), Scale * Offset
    local Slot, Montage
    for Index = SlotIndex, #CurlSlots do
        Slot = CurlSlots[Index]
        Montage = Instance:PlaySlotAnimationAsDynamicMontage(Animation, Slot, BlendIn, BlendOut, Rate, Repeats, OutTrigger, Position)
        if UE.IsValid(Montage) then
            SlotIndex = Index
            break
        end
    end
    if UE.IsValid(Montage) then
        if (not bSameInstance or Visual.SlotIndex ~= SlotIndex)
            and UE.IsValid(Visual.Instance) and UE.IsValid(Visual.Montage) then
            Visual.Instance:Montage_Stop(BlendTime, Visual.Montage)
        end
        if not bWalking then Visual.RunBlendOut = nil end
        Visual.PlayingClock = Visual.GroundClock
        Visual.bWalking, Visual.SlotIndex, Visual.bMissedCurl = bWalking, SlotIndex, nil
        Visual.CheckPlayingAt, Visual.CheckPoseAt = Now + AnimationRetryInterval, Now + math.max(BlendIn, MoveBlend) + 0.06
        Visual.Phase, Visual.Instance, Visual.Montage = Phase, Instance, Montage
        Visual.RetryAt = nil
        ugcprint("[OLA] type=event module=TrainingBar side=client event=playback result=started phase=" .. Phase
            .. " slot=" .. Slot .. " walking=" .. tostring(bWalking) .. " serial=" .. Visual.Serial)
    else
        Visual.RetryAt = Now + AnimationRetryInterval
    end
end

function YXDumbbellTrainingComponent:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        self:FinishTraining()
    elseif self.Visual then
        self:ReleaseVisual(self.Visual.Prop)
    end
    YXDumbbellTrainingComponent.SuperClass.ReceiveEndPlay(self)
end

return YXDumbbellTrainingComponent
