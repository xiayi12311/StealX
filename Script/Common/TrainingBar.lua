local TrainingBar = {}

local ActorTag = "TrainingBarPickup"
local HandSocket = "item_lSocket"
local AnimationKey = "TrainingBarLeft"
local ArmSlot = "PostAO_LeftRightArm"
local UpperBodySlot = "PostAO_UpBody"
-- 左手动画为 30 FPS、140 帧，Linux 专服调试包不含该动画资产。
local PickupDuration = 139 / 30
local SpeedAttribute = "UGCGeneralMoveSpeedScale"
local WalkSpeedCm = 180
local DefaultWalkScaleCap = 0.25
local HolsterSettleSeconds = 0.25
local HolsterTimeoutSeconds = 1.5
local SprintTagName = "PawnState.Action.Sprint"
local WeaponSwitchTagName = "PawnState.Action.SwitchWeapon"
local PickupDistance = 225
local BlendTime = 0.15
local AnimationRetryInterval = 0.2

-- 仅供本模块使用。占位杆存在于关卡中，缓存引用失效时再按标签查找。
function TrainingBar.FindProp(Pawn)
    if UE.IsValid(Pawn.TrainingBarProp) then return Pawn.TrainingBarProp end
    Pawn.TrainingBarProp = nil
    local Now = UGCGameSystem.GetTimeSeconds(Pawn)
    if Now < (Pawn.TrainingBarNextSearch or 0) then return end
    Pawn.TrainingBarNextSearch = Now + 1
    for _, Actor in ipairs(UGCActorComponentUtility.GetAllActorsWithTag(Pawn, ActorTag) or {}) do
        if UE.IsValid(Actor) then
            Pawn.TrainingBarProp = Actor
            return Actor
        end
    end
end

-- 仅供本模块使用。搬运、爬绳和现有训练都有自己的动画或移动状态。
function TrainingBar.CanUse(Pawn)
    if not Pawn:IsAlive() or Pawn.bCarryingEgg or (Pawn.RopeAnimState or 0) ~= 0 then return false end
    local State = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    return UE.IsValid(State) and not State.bRunningMachine and State.StrengthTrainingState ~= "active"
end

-- 仅供本模块使用。通过原生武器槽判定空手，背包里可以有武器。
function TrainingBar.HasEquippedWeapon(Pawn)
    local Slot = UGCWeaponManagerSystem.GetCurrentWeaponSlot(Pawn)
    if Slot ~= nil then return Slot ~= ESurviveWeaponPropSlot.SWPS_None end
    return UE.IsValid(UGCWeaponManagerSystem.GetCurrentWeapon(Pawn))
end

function TrainingBar.GetPickupProp(Pawn)
    if (Pawn.TrainingBarStartTime or 0) > 0 then return nil, "already_holding" end
    if not TrainingBar.CanUse(Pawn) then return nil, "pawn_busy" end
    local Prop = TrainingBar.FindProp(Pawn)
    if not UE.IsValid(Prop) then return nil, "prop_unavailable" end
    if UE.IsValid(Prop:GetOwner()) then return nil, "prop_owned" end
    local From, To = Pawn:K2_GetActorLocation(), Prop:K2_GetActorLocation()
    local X, Y, Z = From.X - To.X, From.Y - To.Y, From.Z - To.Z
    if X * X + Y * Y + Z * Z > PickupDistance * PickupDistance then return nil, "out_of_range" end
    return Prop
end

-- 仅供本模块使用。只在实际收到拾取请求后记录结果。
function TrainingBar.LogPickup(Result, Reason)
    if not UGCGameSystem.IsServer() then return end
    ugcprint("[OLA] type=event module=TrainingBar side=server event=pickup result=" .. Result .. " reason=" .. Reason)
end

function TrainingBar.PickUp(Pawn)
    if not UGCGameSystem.IsServer() then return end
    if Pawn.TrainingBarHolster then return end
    local Prop, Reason = TrainingBar.GetPickupProp(Pawn)
    if not UE.IsValid(Prop) then
        TrainingBar.LogPickup("rejected", Reason)
        return
    end
    if not UE.IsValid(Prop.RootComponent) or not UE.IsValid(Pawn.Mesh) then
        TrainingBar.LogPickup("rejected", "attachment_component_unavailable")
        return
    end
    if TrainingBar.HasEquippedWeapon(Pawn) then
        local Now = UGCGameSystem.GetTimeSeconds(Pawn)
        Pawn.TrainingBarHolster = { ReadyAt = Now + HolsterSettleSeconds, ExpiresAt = Now + HolsterTimeoutSeconds }
        UGCWeaponManagerSystem.SwitchWeaponBySlot(Pawn, ESurviveWeaponPropSlot.SWPS_None, false)
        TrainingBar.LogPickup("pending", "holstering_weapon")
        return
    end

    local GameState = UGCGameSystem.GetGameState()
    local SprintTag = UGCGameplayTagSystem.RequestGameplayTag(SprintTagName)
    local SwitchTag = UGCGameplayTagSystem.RequestGameplayTag(WeaponSwitchTagName)
    if not UE.IsValid(GameState) or SprintTag == nil or SwitchTag == nil
        or not UGCGameplayTagSystem.IsValidTag(SprintTag) or not UGCGameplayTagSystem.IsValidTag(SwitchTag) then
        TrainingBar.LogPickup("rejected", "game_state_or_action_tag_unavailable")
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
        TrainingBar.LogPickup("rejected", "walk_limit_failed")
        return
    end

    local GroundTransform = UGCActorComponentUtility.GetActorTransform(Prop)
    local Snap = EAttachmentRule.SnapToTarget
    -- 专服同步挂点名，客户端用已加载的角色骨架解析实际位置。
    local bAttached = Prop.RootComponent:K2_AttachToComponent(Pawn.Mesh, HandSocket, Snap, Snap, EAttachmentRule.KeepWorld, false)
    if not bAttached then
        UGCAttributeSystem.RemoveGameAttributeOperation(Pawn, Modifier)
        TrainingBar.LogPickup("rejected", "attach_failed")
        return
    end
    -- 杆身沿模型 X 轴。将它对齐到 item_lSocket 局部空间中食指根指向小指根的方向。
    local GripRotation = UGCMathUtility.MakeRotFromX(Vector.New(-0.0994, -0.0634, 0.9930))
    Prop.RootComponent:K2_SetRelativeRotation(GripRotation, false, nil, true)
    Prop:SetOwner(Pawn)
    UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, SprintTag, true, true)
    UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, SwitchTag, true, true)
    Pawn.TrainingBarSession = {
        Prop = Prop, Transform = GroundTransform, Modifier = Modifier, SprintTag = SprintTag, SwitchTag = SwitchTag,
    }
    Pawn.TrainingBarStartTime = math.max(0.001, GameState:GetServerWorldTimeSeconds())
    local Session = Pawn.TrainingBarSession
    Pawn.TrainingBarTimer = UGCTimerUtility.CreateLuaTimer(PickupDuration, function()
        if not UE.IsValid(Pawn) or Pawn.TrainingBarSession ~= Session then return end
        Pawn.TrainingBarTimer = nil
        TrainingBar.Finish(Pawn)
    end, false, nil, PickupDuration, false, false)
    if not Pawn.TrainingBarTimer then
        TrainingBar.Finish(Pawn)
        TrainingBar.LogPickup("rejected", "timer_unavailable")
        return
    end
    TrainingBar.LogPickup("accepted", "attached")
end

function TrainingBar.Finish(Pawn)
    if not UGCGameSystem.IsServer() then return end
    Pawn.TrainingBarHolster = nil
    local Session = Pawn.TrainingBarSession
    if not Session then return end
    Pawn.TrainingBarSession = nil
    Pawn.TrainingBarStartTime = 0
    if Pawn.TrainingBarTimer then
        UGCTimerUtility.RemoveLuaTimer(Pawn.TrainingBarTimer)
        Pawn.TrainingBarTimer = nil
    end
    UGCAttributeSystem.RemoveGameAttributeOperation(Pawn, Session.Modifier)
    UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Session.SprintTag, false, false)
    UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Session.SwitchTag, false, false)

    local Prop = Session.Prop
    if not UE.IsValid(Prop) or Prop:GetOwner() ~= Pawn then return end
    if UE.IsValid(Prop.RootComponent) then
        local Keep = EDetachmentRule.KeepWorld
        Prop.RootComponent:K2_DetachFromComponent(Keep, Keep, Keep, false)
    end
    UGCActorComponentUtility.SetActorTransform(Prop, Session.Transform)
    Prop:SetOwner(nil)
end

function TrainingBar.StopAnimation(Pawn)
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(Pawn.TrainingBarAnimInstance) and UE.IsValid(Pawn.TrainingBarMontage) then
        Pawn.TrainingBarAnimInstance:Montage_Stop(BlendTime, Pawn.TrainingBarMontage)
    end
    Pawn.TrainingBarMontage = nil
    Pawn.TrainingBarAnimInstance = nil
    Pawn.TrainingBarPresentedTime = nil
    Pawn.TrainingBarRetry = nil
end

function TrainingBar.UpdateAnimation(Pawn)
    if UGCGameSystem.IsServer() then return end
    local StartedAt = Pawn.TrainingBarStartTime or 0
    local Retry = Pawn.TrainingBarRetry
    if not Retry and StartedAt == (Pawn.TrainingBarPresentedTime or 0) then return end
    if not Retry or Retry.StartedAt ~= StartedAt then
        TrainingBar.StopAnimation(Pawn)
        if StartedAt == 0 then return end
        Retry = {StartedAt = StartedAt, NextAt = 0}
        Pawn.TrainingBarRetry = Retry
    end

    -- 同一次拾取只在动作有效期内重试，每次都按服务端时间补齐播放进度。
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) then return end
    local Now = GameState:GetServerWorldTimeSeconds()
    if Now < Retry.NextAt then return end
    Retry.NextAt = Now + AnimationRetryInterval
    local Position = math.max(0, Now - StartedAt)
    local Animation = Pawn.ExtraAnimList and Pawn.ExtraAnimList:Get(AnimationKey)
    if Position >= PickupDuration or (UE.IsValid(Animation) and Position >= Animation:GetPlayLength()) then
        Pawn.TrainingBarRetry = nil
        Pawn.TrainingBarPresentedTime = StartedAt
        return
    end
    if not UE.IsValid(Animation) or not UE.IsValid(Pawn.Mesh) then return end
    local Instance = Pawn.Mesh:GetAnimInstance()
    if not UE.IsValid(Instance) then return end
    -- 优先使用双臂槽，缺少该槽的角色回退到已有的上身槽。
    local Slot = ArmSlot
    local Montage = Instance:PlaySlotAnimationAsDynamicMontage(Animation, Slot, BlendTime, BlendTime, 1, 1, -1, Position)
    if not UE.IsValid(Montage) then
        Slot = UpperBodySlot
        Montage = Instance:PlaySlotAnimationAsDynamicMontage(Animation, Slot, BlendTime, BlendTime, 1, 1, -1, Position)
    end
    if UE.IsValid(Montage) then
        Pawn.TrainingBarRetry = nil
        Pawn.TrainingBarPresentedTime = StartedAt
        Pawn.TrainingBarAnimInstance = Instance
        Pawn.TrainingBarMontage = Montage
        ugcprint("[OLA] type=event module=TrainingBar side=client event=playback result=started slot=" .. Slot)
    elseif not Retry.bReported then
        Retry.bReported = true
        ugcprint("[OLA] type=event module=TrainingBar side=client event=playback result=retry reason=montage_not_started")
    end
end

function TrainingBar.Tick(Pawn)
    if UGCGameSystem.IsServer() then
        local Holster = Pawn.TrainingBarHolster
        if Holster then
            local Now = UGCGameSystem.GetTimeSeconds(Pawn)
            if not TrainingBar.CanUse(Pawn) or Now >= Holster.ExpiresAt then
                Pawn.TrainingBarHolster = nil
                TrainingBar.LogPickup("rejected", "holster_interrupted_or_timed_out")
            elseif Now >= Holster.ReadyAt and not TrainingBar.HasEquippedWeapon(Pawn) then
                Pawn.TrainingBarHolster = nil
                TrainingBar.PickUp(Pawn)
            end
        elseif Pawn.TrainingBarSession and (not TrainingBar.CanUse(Pawn) or TrainingBar.HasEquippedWeapon(Pawn)) then
            TrainingBar.Finish(Pawn)
        end
        return
    end
    TrainingBar.UpdateAnimation(Pawn)
end

return TrainingBar
