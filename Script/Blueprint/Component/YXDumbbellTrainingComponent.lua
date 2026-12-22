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
    "PawnState.Action.Sprint",
    "PawnState.Pose.Crouch", "PawnState.Pose.Prone", "PawnState.Action.Vault",
}
local BlendTime = 0.06
-- 拔出武器时立刻让出动作槽。仅淡出举铃的权重，不推迟换武器或攻击。
local WeaponBlendOut = 0.16
-- 只控制普通收起进入放下动作时的混合，起手接循环仍用原来的时长。
local EndBlendIn = 0.10
local TransitionBlend = 0.025
-- 覆盖一次 33 ms 的表现轮询，在起手尚有权重时接入下一段。
local StartLead = 0.055
local StartBlendOut = 0.12
local JoinBlend = 0.045
local AnimationRetryInterval = 0.2

-- 专服不依赖动画包，三个阶段按左手动作的源时间计。替换素材后按阶段长度适配播放速率。
local StartSeconds, LoopSeconds, EndSeconds = 64 / 30, 2, 0.5

-- 仅供本模块使用。搬运、爬绳和现有训练都有自己的动画或移动状态。
function YXDumbbellTrainingComponent.CanUse(Pawn)
    if not Pawn:IsAlive() or Pawn:NeedsCarryPose() then return false end
    local climbing = Pawn.YXRopeClimbingComponent
    if UE.IsValid(climbing) and climbing:IsUsingRope() then return false end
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
        if Active.StopAfter or (Active.PendingUntil and UGCGameSystem.GetTimeSeconds(self:GetOwner()) < Active.PendingUntil) then
            return "bar_stopping"
        end
        return "bar_active"
    end
    if self.Holster then return "bar_stopping" end
end

-- 点击当帧隐藏按钮。未收到确认时允许重试，旧请求无法结束新一轮训练。
function YXDumbbellTrainingComponent:BeginPutDown()
    local Active = self.Session or self.Visual
    if not Active or Active.StopAfter then return end
    Active.PendingUntil = UGCGameSystem.GetTimeSeconds(self:GetOwner()) + 2
    if Active.bRunning then
        -- 本地先切回同一脚步的普通跑，保留本次训练记录等待专服确认。
        Active.bStowingOnMachine = true
        local Prop = Active.Prop
        if UE.IsValid(Prop) and UE.IsValid(Prop.BarModel) then Prop.BarModel:SetVisibility(false, false) end
        YXDumbbellTrainingComponent.RefreshRunningPose(self:GetOwner())
    end
    return Active.Serial
end

-- 仅供本模块使用。临时模型同步训练者和时间，-1 表示尚未请求收尾。
function YXDumbbellTrainingComponent.Publish(Session)
    if not UGCGameSystem.IsServer() then return end
    local Prop = Session.Prop
    Prop.TrainingData = string.format("%d,%d,%.6f,%.6f,%d", Session.Key, Session.Serial, Session.Start, Session.Rate, Session.StopAfter or -1)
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
    if bRunning then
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
    local BlockedTags = {}
    for Index, Name in ipairs(BlockedStateTagNames) do
        local Tag = UGCGameplayTagSystem.RequestGameplayTag(Name)
        if Tag == nil or not UGCGameplayTagSystem.IsValidTag(Tag) then
            YXDumbbellTrainingComponent.LogPickup("rejected", "action_tag_unavailable")
            return
        end
        BlockedTags[Index] = Tag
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

    -- 训练至收尾结束期间持有各一层禁用计数，不影响搬运等其他系统的限制。
    for _, Tag in ipairs(BlockedTags) do
        UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Tag, true, true)
    end
    self.NextSerial = (self.NextSerial or 0) + 1
    local Session = {
        Prop = Prop, State = State, Key = Key, Serial = self.NextSerial,
        BlockedTags = BlockedTags,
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
    if not Session or Session.Serial ~= Serial or Session.StopAfter or not UE.IsValid(Session.Prop) then return end
    if UE.IsValid(Session.State) and Session.State.bRunningMachine then
        -- 跑步举铃没有单独的收尾段。补结算已练满的秒数，立即结束举铃。
        self:AdvanceTraining()
        if self.Session == Session then self:FinishTraining() end
        return
    end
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
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) then
        if bSwitchedWeapon then self:FinishTraining() end
        return
    end
    local Seconds = GameState:GetServerWorldTimeSeconds() - Session.Start - StartSeconds / Session.Rate
    local Limit = Session.StopAfter and Session.StopAfter * LoopSeconds / Session.Rate
    local Active = Limit and math.min(Seconds, Limit) or Seconds
    -- 动画倍率只影响动作长短。按实际训练秒数合并慢帧补发，万分比余量跟随玩家。
    local Count = math.floor(Active + 0.000001)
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
    if bSwitchedWeapon or (Limit and Seconds >= Limit + EndSeconds / Session.Rate) then
        self:FinishTraining()
    end
end

-- 跑步机负责整身单节点动画。平地举铃优先使用双臂槽，普通移动仍由原动画蓝图控制。
function YXDumbbellTrainingComponent:GetRunningAnimation()
    if UGCGameSystem.IsServer() then return end
    local Visual = self.Visual
    if not Visual or Visual.bStowingOnMachine or not UE.IsValid(Visual.Prop) then return end
    return Visual.Prop.RunningAnimation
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
        Position = (Visual.Elapsed - StartSeconds) % LoopSeconds
    elseif Visual.Phase == "start" then
        Position = Visual.Elapsed / StartSeconds * LoopSeconds
    end
    Visual.RejoinAt, Visual.RejoinRate = nil, nil
    Visual.Instance, Visual.Montage, Visual.Phase = nil, nil, nil
    return Position
end

-- 离开跑步机时只调整客户端弯举相位，专服的力量计时和收尾序号保持不变。
function YXDumbbellTrainingComponent:LeaveRunningPose(Position)
    if UGCGameSystem.IsServer() then return end
    local Visual = self.Visual
    if not Visual or not Visual.bRunning then return end
    Visual.bRunning = nil
    -- 只校正下机后的这一段。倒推到下个专服循环边界，避免把永久相位差带入收尾。
    local Elapsed = Visual.Elapsed
    local Cycle = math.max(0, math.ceil((Elapsed - StartSeconds) / LoopSeconds))
    if Visual.StopAfter then Cycle = math.min(Cycle, Visual.StopAfter) end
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
        local Duration = BlendOut or (Visual.StopAfter and BlendTime or WeaponBlendOut)
        Visual.Instance:Montage_Stop(Duration, Visual.Montage)
    end
    self.Visual = nil
    if Visual.bRunning then YXDumbbellTrainingComponent.RefreshRunningPose(self:GetOwner()) end
    if UE.IsValid(Prop) and UE.IsValid(Prop.BarModel) then Prop.BarModel:SetVisibility(false, false) end
end

-- 仅供本模块使用。每次训练只在接入时校时，之后用本地单调进度，禁止从循环退回起手。
function YXDumbbellTrainingComponent.PhaseAt(Prop, Visual, Elapsed)
    local Lead = StartLead * Visual.Rate
    if Visual.RejoinAt and Elapsed < Visual.RejoinAt then
        local Position = LoopSeconds - (Visual.RejoinAt - Elapsed) * Visual.RejoinRate
        return "rejoin", Prop.LoopAnimation, LoopSeconds, math.max(0, Position), 1, Visual.RejoinRate
    end
    if Elapsed < StartSeconds - (Visual.StopAfter == 0 and 0 or Lead) then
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

-- 仅供本模块使用。平地切换只更换循环素材，起手、下机衔接和收尾仍按原时序执行。
function YXDumbbellTrainingComponent.IsWalking(Pawn, bWasWalking)
    local Movement = Pawn:GetCharacterMovementComponent()
    if not UE.IsValid(Movement) or not Movement:IsMovingOnGround() then return false end
    local Velocity = Pawn:GetVelocity()
    local Threshold = bWasWalking and MoveStopSpeed or MoveStartSpeed
    return Velocity.X * Velocity.X + Velocity.Y * Velocity.Y >= Threshold * Threshold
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
            LocalStart = Now - Age, Elapsed = 0 }
        self.Visual = Visual
    end
    Visual.StopAfter = Visual.StopAfter or Data.StopAfter
    Visual.Elapsed = math.max(Visual.Elapsed, (Now - Visual.LocalStart) * Visual.Rate)
    if Visual.bStowingOnMachine then
        -- 忽略仍在途的训练状态。请求超时后与收起按钮一起恢复。
        if Now < Visual.PendingUntil or Visual.StopAfter then return end
        Visual.bStowingOnMachine, Visual.bCheckedRunner = nil, nil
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
    if not Model:IsVisible() then Model:SetVisibility(true, false) end
    if not Visual.bCheckedRunner then
        Visual.bCheckedRunner = true
        YXDumbbellTrainingComponent.RefreshRunningPose(Pawn)
    end
    if Visual.bRunning then return end
    local Phase, Animation, Duration, Offset, Repeats, RejoinRate = YXDumbbellTrainingComponent.PhaseAt(Prop, Visual, Visual.Elapsed)
    local Instance = Pawn.Mesh:GetAnimInstance()
    if Phase == "done" or not UE.IsValid(Instance) or not UE.IsValid(Animation) then
        if (Phase == "done" or Phase == "end") and (Visual.Phase == "loop" or Visual.Phase == "rejoin")
            and UE.IsValid(Visual.Instance) and UE.IsValid(Visual.Montage) then
            Visual.Instance:Montage_Stop(BlendTime, Visual.Montage)
            Visual.Montage = nil
        end
        return
    end
    if Now < (Visual.RetryAt or 0) then return end
    -- 平地举铃只允许慢走，保留双臂动画和移动切换。以后开放平地跑步时，需让右臂摆动跟随步频。
    -- RunningAnimation 仍用于跑步机，按跑步机原有的倍速播放。
    local bWalking = Phase == "loop" and UE.IsValid(Prop.WalkingAnimation)
        and YXDumbbellTrainingComponent.IsWalking(Pawn, Visual.bWalking)
    if bWalking then Animation = Prop.WalkingAnimation end
    local bSameInstance = Visual.Instance == Instance
    local SlotIndex = bSameInstance and Visual.SlotIndex or 1
    if bSameInstance and Visual.Phase == Phase and Visual.bWalking == bWalking then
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
    if Phase == "loop" and Visual.Phase == "loop" then BlendIn = MoveBlend end
    if Phase == "end" then
        -- 倍速和迟到的同步都会缩短剩余时间，至少留一半给收尾本身。
        BlendIn = math.min(EndBlendIn, (Duration - Offset) / Visual.Rate * 0.5)
    end
    local BlendOut = Phase == "start" and StartBlendOut or (Phase == "end" and BlendTime or TransitionBlend)
    local OutTrigger = Phase == "start" and 0 or -1
    local Scale = Animation:GetPlayLength() / Duration
    local Rate, Position = Scale * Visual.Rate * (RejoinRate or 1), Scale * Offset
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
        Visual.bWalking, Visual.SlotIndex, Visual.bMissedCurl = bWalking, SlotIndex, nil
        Visual.CheckPlayingAt, Visual.CheckPoseAt = Now + AnimationRetryInterval, Now + MoveBlend + 0.06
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
