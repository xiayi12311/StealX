---@class YXDumbbellTrainingComponent_C:ActorComponent
--Edit Below--
local YXDumbbellTrainingComponent = {}

local ActorTag = "TrainingBarPickup"
local HandSocket = "item_lSocket"
local ArmSlot = "PostAO_LeftRightArm"
local UpperBodySlot = "PostAO_UpBody"
local SpeedAttribute = "UGCGeneralMoveSpeedScale"
local WalkSpeedCm = 180
local DefaultWalkScaleCap = 0.25
local HolsterSettleSeconds = 0.25
local HolsterTimeoutSeconds = 1.5
local SprintTagName = "PawnState.Action.Sprint"
local WeaponSwitchTagName = "PawnState.Action.SwitchWeapon"
local BlendTime = 0.06
local TransitionBlend = 0.025
-- 覆盖一次 33 ms 的表现轮询，在起手尚有权重时接入下一段。
local StartLead = 0.055
local StartBlendOut = 0.12
local JoinBlend = 0.045
local AnimationRetryInterval = 0.2

-- 专服不依赖动画包，三个阶段按左手动作的源时间计。替换素材后按阶段长度适配播放速率。
local StartSeconds, LoopSeconds, EndSeconds = 64 / 30, 2, 0.5

-- 仅供本模块使用。只缓存候选实例，距离、占用和最近项每次重新判断。
function YXDumbbellTrainingComponent:FindProp(Pawn)
    local Now = UGCGameSystem.GetTimeSeconds(Pawn)
    if not self.Candidates or Now >= (self.NextSearch or 0) then
        self.NextSearch = Now + 1
        local Candidates = {}
        for _, Prop in ipairs(UGCActorComponentUtility.GetAllActorsWithTag(Pawn, ActorTag) or {}) do
            if UE.IsValid(Prop) and Prop.PickupDistance then
                Candidates[#Candidates + 1] = Prop
            end
        end
        self.Candidates = Candidates
    end
    local From = Pawn:K2_GetActorLocation()
    local Nearest, Best
    for _, Prop in ipairs(self.Candidates) do
        if UE.IsValid(Prop) and (Prop.TrainingData or "") == "" then
            local To = Prop:K2_GetActorLocation()
            local X, Y, Z = From.X - To.X, From.Y - To.Y, From.Z - To.Z
            local Squared = X * X + Y * Y + Z * Z
            local Range = Prop.PickupDistance
            if Range > 0 and Squared <= Range * Range and (not Best or Squared < Best) then
                Nearest, Best = Prop, Squared
            end
        end
    end
    return Nearest
end

-- 仅供本模块使用。搬运、爬绳和现有训练都有自己的动画或移动状态。
function YXDumbbellTrainingComponent.CanUse(Pawn)
    if not Pawn:IsAlive() or Pawn:NeedsCarryPose() then return false end
    local climbing = Pawn.YXRopeClimbingComponent
    if UE.IsValid(climbing) and climbing:IsUsingRope() then return false end
    local State = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    return UE.IsValid(State) and not State.bRunningMachine and State.StrengthTrainingState ~= "active"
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

-- 仅供本模块使用。客户端提示和专服拾取使用同一套位置和占用判定。
function YXDumbbellTrainingComponent:GetPickupProp(Pawn)
    if self:IsTraining() then return nil, "already_holding" end
    if not UE.IsValid(Pawn) or not YXDumbbellTrainingComponent.CanUse(Pawn) then return nil, "pawn_busy" end
    local State = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    if not UE.IsValid(State) or not State.PlayerStrength or State.PlayerStrength == "" then return nil, "loading" end
    local Prop = self:FindProp(Pawn)
    if not UE.IsValid(Prop) then return nil, "no_free_bar_in_range" end
    return Prop
end

function YXDumbbellTrainingComponent:GetInteractionMode()
    local Active = self.Session or self.Visual
    if Active then
        if Active.StopAfter or (Active.PendingUntil and UGCGameSystem.GetTimeSeconds(self:GetOwner()) < Active.PendingUntil) then
            return "bar_stopping"
        end
        return "bar_active"
    end
    if self.Holster then return "bar_stopping" end
    local Prop = self:GetPickupProp(self:GetOwner())
    if UE.IsValid(Prop) then return "bar_ready" end
end

-- 点击当帧隐藏按钮。未收到确认时允许重试，旧请求无法结束新一轮训练。
function YXDumbbellTrainingComponent:BeginPutDown()
    local Active = self.Session or self.Visual
    if not Active or Active.StopAfter then return end
    Active.PendingUntil = UGCGameSystem.GetTimeSeconds(self:GetOwner()) + 2
    return Active.Serial
end

-- 仅供本模块使用。由放置点公布占用者和时间，-1 表示尚未请求收尾。
function YXDumbbellTrainingComponent.Publish(Session)
    if not UGCGameSystem.IsServer() then return end
    local Prop = Session.Prop
    Prop.TrainingData = string.format("%d,%d,%.6f,%.6f,%d", Session.Key, Session.Serial, Session.Start, Session.Rate, Session.StopAfter or -1)
    UnrealNetwork.RepLazyProperty(Prop, "TrainingData")
    Prop:ForceNetUpdate()
end

-- 仅供本模块使用。只在实际收到拾取请求后记录结果。
function YXDumbbellTrainingComponent.LogPickup(Result, Reason)
    if not UGCGameSystem.IsServer() then return end
    ugcprint("[OLA] type=event module=TrainingBar side=server event=pickup result=" .. Result .. " reason=" .. Reason)
end

function YXDumbbellTrainingComponent:TryStartTraining()
    if not UGCGameSystem.IsServer() then return end
    local Pawn = self:GetOwner()
    if not UE.IsValid(Pawn) or self:IsTraining() then return end
    local Now = UGCGameSystem.GetTimeSeconds(Pawn)
    if Now < (self.NextRequest or 0) then return end
    self.NextRequest = Now + 0.25
    self:StartWhenReady(Pawn)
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

-- 仅供本模块使用。收起手持物后再按当前位置复核。
function YXDumbbellTrainingComponent:StartWhenReady(Pawn)
    if not UGCGameSystem.IsServer() then return end
    local Prop, Reason = self:GetPickupProp(Pawn)
    if not UE.IsValid(Prop) then
        YXDumbbellTrainingComponent.LogPickup("rejected", Reason)
        return
    end
    if not UE.IsValid(Prop.RootComponent) or not UE.IsValid(Pawn.Mesh) then
        YXDumbbellTrainingComponent.LogPickup("rejected", "attachment_component_unavailable")
        return
    end
    if YXDumbbellTrainingComponent.HasEquippedWeapon(Pawn) then
        local Now = UGCGameSystem.GetTimeSeconds(Pawn)
        self.Holster = { ReadyAt = Now + HolsterSettleSeconds, ExpiresAt = Now + HolsterTimeoutSeconds }
        UGCWeaponManagerSystem.SwitchWeaponBySlot(Pawn, ESurviveWeaponPropSlot.SWPS_None, false)
        YXDumbbellTrainingComponent.LogPickup("pending", "holstering_weapon")
        return
    end

    local State = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    local Key = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn))
    if not UE.IsValid(State) or not State.bStrengthLoaded or not Key or Key <= 0 then return end
    local GameState = UGCGameSystem.GetGameState()
    local SprintTag = UGCGameplayTagSystem.RequestGameplayTag(SprintTagName)
    local SwitchTag = UGCGameplayTagSystem.RequestGameplayTag(WeaponSwitchTagName)
    if not UE.IsValid(GameState) or SprintTag == nil or SwitchTag == nil
        or not UGCGameplayTagSystem.IsValidTag(SprintTag) or not UGCGameplayTagSystem.IsValidTag(SwitchTag) then
        YXDumbbellTrainingComponent.LogPickup("rejected", "game_state_or_action_tag_unavailable")
        return
    end

    -- 沿用角色现有的速度属性，按移动组件当前上限折算临时步速。
    local MoveScale = UGCAttributeSystem.GetGameAttributeValue(Pawn, SpeedAttribute) or 1
    local Movement = Pawn:GetCharacterMovementComponent()
    local MaxSpeed = UE.IsValid(Movement) and Movement:GetMaxSpeed() or 0
    local ScaleCap = MaxSpeed > 0 and MoveScale * WalkSpeedCm / MaxSpeed or DefaultWalkScaleCap
    local Modifier = UGCAttributeSystem.AddGameAttributeOperation(Pawn, SpeedAttribute, EAttrOperator.Set,
        math.min(MoveScale, ScaleCap, DefaultWalkScaleCap))
    if Modifier == nil or Modifier == "" then
        YXDumbbellTrainingComponent.LogPickup("rejected", "walk_limit_failed")
        return
    end

    UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, SprintTag, true, true)
    UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, SwitchTag, true, true)
    self.NextSerial = (self.NextSerial or 0) + 1
    -- 增量与存档使用同一套十进制字符串运算，避免大数经过浮点转换。
    local Amount = BigNumber.Normalize(Prop.StrengthAmount)
    if not Amount or Amount == "0" then Amount = "1" end
    local Session = {
        Prop = Prop, State = State, Key = Key, Serial = self.NextSerial, Modifier = Modifier,
        SprintTag = SprintTag, SwitchTag = SwitchTag,
        Start = GameState:GetServerWorldTimeSeconds(), Rate = math.max(0.1, math.min(4, Prop.PlaybackRate)),
        Interval = math.max(0.1, Prop.StrengthInterval), Amount = Amount,
        Paid = 0,
    }
    self.Session = Session
    Prop.TrainingComponent = self
    YXDumbbellTrainingComponent.Publish(Session)
    YXDumbbellTrainingComponent.LogPickup("accepted", "started")
end

function YXDumbbellTrainingComponent:RequestStopTraining(Serial)
    if not UGCGameSystem.IsServer() then return end
    local Session = self.Session
    if not Session or Session.Serial ~= Serial or Session.StopAfter or not UE.IsValid(Session.Prop) then return end
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) then return end
    local Elapsed = (GameState:GetServerWorldTimeSeconds() - Session.Start) * Session.Rate
    Session.StopAfter = math.max(0, math.ceil((Elapsed - StartSeconds) / LoopSeconds))
    YXDumbbellTrainingComponent.Publish(Session)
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
    if UE.IsValid(Prop) and Prop.TrainingComponent == self then
        Prop.TrainingComponent = nil
        Prop.TrainingData = ""
        UnrealNetwork.RepLazyProperty(Prop, "TrainingData")
        Prop:ForceNetUpdate()
    end
    local Pawn = self:GetOwner()
    if UE.IsValid(Pawn) then
        UGCAttributeSystem.RemoveGameAttributeOperation(Pawn, Session.Modifier)
        UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Session.SprintTag, false, false)
        UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Session.SwitchTag, false, false)
    end
    if Session.Paid > 0 and UE.IsValid(Session.State) then Session.State:SaveStrength() end
end

-- 仅供本模块使用。专服按起手结束后的有效秒数结算，收尾不计时，慢帧跨过的间隔补齐。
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
            self:StartWhenReady(Pawn)
            if not self:IsTraining() then self:FinishTraining() end
        end
        return
    end
    local Session = self.Session
    if not Session or not UE.IsValid(Session.Prop) or Session.Prop.TrainingComponent ~= self
        or not UE.IsValid(Session.State) or YXDumbbellTrainingComponent.HasEquippedWeapon(Pawn) then
        self:FinishTraining()
        return
    end
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) then return end
    local Seconds = GameState:GetServerWorldTimeSeconds() - Session.Start - StartSeconds / Session.Rate
    local Limit = Session.StopAfter and Session.StopAfter * LoopSeconds / Session.Rate
    local Active = Limit and math.min(Seconds, Limit) or Seconds
    local Count = math.floor((Active + 0.000001) / Session.Interval)
    while Session.Paid < Count do
        if not Session.State:AddStrength(Session.Amount) then
            self:FinishTraining()
            return
        end
        Session.Paid = Session.Paid + 1
        local Controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(Pawn)
        if UE.IsValid(Controller) and UE.IsValid(Controller.YXRunningMachineComponent) then
            Controller.YXRunningMachineComponent:NotifyStep(Session.Amount, true)
        end
    end
    if Limit and Seconds >= Limit + EndSeconds / Session.Rate then self:FinishTraining() end
end

function YXDumbbellTrainingComponent:ReleaseVisual(Prop)
    if UGCGameSystem.IsServer() then return end
    local Visual = self.Visual
    if not Visual or Visual.Prop ~= Prop then return end
    if UE.IsValid(Visual.Instance) and UE.IsValid(Visual.Montage) then
        Visual.Instance:Montage_Stop(BlendTime, Visual.Montage)
    end
    self.Visual = nil
    if UE.IsValid(Prop) then Prop:RestoreModel() end
end

-- 仅供本模块使用。每次拾取只在接入时校时，之后用本地单调进度，禁止从循环退回起手。
function YXDumbbellTrainingComponent.PhaseAt(Prop, Visual, Elapsed)
    local Lead = StartLead * Visual.Rate
    if Elapsed < StartSeconds - Lead then
        return "start", Prop.StartAnimation, StartSeconds, Elapsed, 1
    end
    -- 预混合期间从下一段首帧开始，收尾仍按专服指定的循环边界判断。
    local Offset = math.max(0, Elapsed - StartSeconds)
    if Visual.StopAfter and Offset >= Visual.StopAfter * LoopSeconds then
        Offset = Offset - Visual.StopAfter * LoopSeconds
        if Offset < EndSeconds then return "end", Prop.EndAnimation, EndSeconds, Offset, 1 end
        return "done"
    end
    return "loop", Prop.LoopAnimation, LoopSeconds, Offset % LoopSeconds, 9999
end

function YXDumbbellTrainingComponent:ApplyTrainingState(Prop, Data)
    if UGCGameSystem.IsServer() then return end
    local Pawn = self:GetOwner()
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(Pawn) or not UE.IsValid(GameState) then return end
    local Now = UGCGameSystem.GetTimeSeconds(Pawn)
    local Visual = self.Visual
    if Visual and Visual.Prop ~= Prop and Visual.Start >= Data.Start then return end
    if not Visual or Visual.Prop ~= Prop or Visual.Serial ~= Data.Serial or Visual.Start ~= Data.Start then
        if Visual then self:ReleaseVisual(Visual.Prop) end
        local Age = math.max(0, GameState:GetServerWorldTimeSeconds() - Data.Start)
        Visual = { Prop = Prop, Serial = Data.Serial, Start = Data.Start, Rate = Data.Rate,
            LocalStart = Now - Age, Elapsed = 0 }
        self.Visual = Visual
    end
    Visual.StopAfter = Visual.StopAfter or Data.StopAfter
    Visual.Elapsed = math.max(Visual.Elapsed, (Now - Visual.LocalStart) * Visual.Rate)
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
        Model:SetVisibility(true, false)
    end
    local Phase, Animation, Duration, Offset, Repeats = YXDumbbellTrainingComponent.PhaseAt(Prop, Visual, Visual.Elapsed)
    local Instance = Pawn.Mesh:GetAnimInstance()
    if Visual.Phase == Phase and Visual.Instance == Instance then return end
    if Phase == "done" or not UE.IsValid(Instance) or not UE.IsValid(Animation) then
        if (Phase == "done" or Phase == "end") and Visual.Phase == "loop" and UE.IsValid(Visual.Instance) and UE.IsValid(Visual.Montage) then
            Visual.Instance:Montage_Stop(BlendTime, Visual.Montage)
            Visual.Montage = nil
        end
        return
    end
    if Now < (Visual.RetryAt or 0) then return end
    -- 同槽切换交给蒙太奇混合，避免先停旧动作时短暂露出基础姿势。
    local BlendIn = Visual.Phase == "start" and JoinBlend or (Visual.Phase and TransitionBlend or BlendTime)
    local BlendOut = Phase == "start" and StartBlendOut or (Phase == "end" and BlendTime or TransitionBlend)
    local OutTrigger = Phase == "start" and 0 or -1
    local Scale = Animation:GetPlayLength() / Duration
    local Rate, Position = Scale * Visual.Rate, Scale * Offset
    local Slot = ArmSlot
    local Montage = Instance:PlaySlotAnimationAsDynamicMontage(Animation, Slot, BlendIn, BlendOut, Rate, Repeats, OutTrigger, Position)
    if not UE.IsValid(Montage) then
        Slot = UpperBodySlot
        Montage = Instance:PlaySlotAnimationAsDynamicMontage(Animation, Slot, BlendIn, BlendOut, Rate, Repeats, OutTrigger, Position)
    end
    if UE.IsValid(Montage) then
        if Visual.Instance ~= Instance and UE.IsValid(Visual.Instance) and UE.IsValid(Visual.Montage) then
            Visual.Instance:Montage_Stop(BlendTime, Visual.Montage)
        end
        Visual.Phase, Visual.Instance, Visual.Montage = Phase, Instance, Montage
        Visual.RetryAt = nil
        ugcprint("[OLA] type=event module=TrainingBar side=client event=playback result=started phase=" .. Phase
            .. " slot=" .. Slot .. " serial=" .. Visual.Serial)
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
    self.Candidates = nil
    YXDumbbellTrainingComponent.SuperClass.ReceiveEndPlay(self)
end

return YXDumbbellTrainingComponent
