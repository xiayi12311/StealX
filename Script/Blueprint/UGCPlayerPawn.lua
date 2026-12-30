---@class UGCPlayerPawn_C:BP_UGCPlayerPawn_C
---@field YXRopeClimbingComponent YXRopeClimbingComponent_C
---@field YXDumbbellTrainingComponent YXDumbbellTrainingComponent_C
---@field StealBlendSpace UBlendSpace
---@field ExtraAnimList ULuaMapHelper<FString, UAnimSequence>
--Edit Below--
local UGCPlayerPawn = {
    -- 第三人称转身速度（度/秒）；第一人称角色 Yaw 硬跟镜头，不使用该速率
    MoveOrientRotationRate = 720,
    RunningMachineYaw = -1, -- 负值表示未上机，0 是有效朝向
    HeldTreasureCount = 0,
    HeldMutationSerial = 0,
    RunningTrackID = 0, -- 只同步外观 ID，收益由专服查表。
    RopeTerrainId = 0, -- 专服确认进入的体素，0 表示地表。
    RopeAnimState = 0, -- 0 脱离，1 悬停，2 升降，3 绳顶腾空上升（仅姿势）
}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")
local AreaBase = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.NewPlayerGuide")
local WorldGuideCompletion = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideCompletion")

local CarryBlendThreshold = 5  -- 搬运动画重新采样的速度变化阈值（厘米/秒）。调大可减少小幅动作变化。
local CarrySideSpeed = 360  -- 搬运动画左右横移的采样速度上限（厘米/秒，填正值），左右共用。
local CarryBackSpeed = 373  -- 搬运动画后退的采样速度上限（厘米/秒，填正值），代码自动取负方向。
local CarryForwardSpeed = 480  -- 搬运动画前进的采样速度上限（厘米/秒），抱着宝物上跑步机时固定使用该值。
local MutationStoneOffsetZ = -7  -- 手持变异石模型相对挂点的竖直偏移（厘米）。负值下移，正值上移。
local OrientationCheckFrames = 10  -- 未上机时检查角色朝向及手持变异石状态的间隔（帧，正整数）。上机时仍每帧对齐。



-- 铲子击退暂用守卫当前的参数，和挖掘等级、力量无关。
local shovelStaggerDuration = 0.5
local shovelHitBack = {HorizontalSpeed=700, VerticalSpeed=500, HorizontalFriction=0.1, Duration=1, Priority=0}
local staggerStates = {"PawnState.Action.Jump", "PawnState.Action.MeleeAttack",
    "PawnState.Gun.GunFire", "PawnState.Action.Sprint", "PawnState.Action.Vault"}

-- 入厅事件按碰撞盒重叠触发。保留中心点判断，覆盖刚生成或传送后重叠尚未刷新的时刻。
function UGCPlayerPawn:HasLobbyProtection(location)
    if not UGCGameSystem.IsServer() then return false end
    location = location or self:K2_GetActorLocation()
    for _, area in ipairs(AreaBase:GetLobbyAreaList()) do
        local box = area.Box
        if UE.IsValid(box) and box.IsOverlappingActor and box:IsOverlappingActor(self) then return true end
        if area:IsPointInside(location) then return true end
    end
    return false
end

function UGCPlayerPawn:IsActionRestricted()
    return self.ShovelStagger~=nil or self.TrapHolder~=nil
end

-- 仅服务端调用。锁与位置校正发到目标客户端，避免本机移动预测将玩家拉回。
function UGCPlayerPawn:BeginTrapHold(trap,pc,point)
    if not UGCGameSystem.IsServer() then return end
    self.TrapHolder,self.TrapController = trap,pc
    self.ShovelInterruptSerial=(self.ShovelInterruptSerial or 0)+1
    local bar,runner=self.YXDumbbellTrainingComponent,pc.YXRunningMachineComponent
    if UE.IsValid(bar) and bar:IsTraining() then bar:FinishTraining() end
    if UE.IsValid(runner) and runner.ActivePawn==self then runner:StopRunning("trap") end
    self.TrapTags={}
    for _,name in ipairs(staggerStates) do
        local tag=UGCGameplayTagSystem.RequestGameplayTag(name)
        if tag and UGCGameplayTagSystem.IsValidTag(tag) then
            self.TrapTags[#self.TrapTags+1]=tag
            UGCPersistEffectSystem.SetDynamicStateDisabled(self,tag,true,true)
        end
    end
    UGCPlayerControllerSystem.TeleportTo(pc,point.X,point.Y,point.Z)
    self.TrapCenter=point
    UnrealNetwork.CallUnrealRPC(pc,pc,"RPC_TrapHold",self,true,point.X,point.Y,point.Z)
end

function UGCPlayerPawn:EndTrapHold()
    if not UGCGameSystem.IsServer() then return end
    if not self.TrapHolder then return end
    local pc=self.TrapController
    self.TrapHolder,self.TrapController,self.TrapCenter=nil,nil,nil
    for _,tag in ipairs(self.TrapTags or {}) do
        UGCPersistEffectSystem.SetDynamicStateDisabled(self,tag,false,false)
    end
    self.TrapTags=nil
    if UE.IsValid(pc) then UnrealNetwork.CallUnrealRPC(pc,pc,"RPC_TrapHold",self,false,0,0,0) end
end

-- 本机停止连挥，专服独立拦截起手、命中和挥空补判。
function UGCPlayerPawn:IsShovelSwingBlocked()
    local rope = self.YXRopeClimbingComponent
    local training = self.YXDumbbellTrainingComponent
    return self:IsActionRestricted() or (UE.IsValid(rope) and rope:IsUsingRope())
        or (UE.IsValid(training) and training:BlocksShovelSwing())
end

-- 筛选目标时排除大厅玩家，实际受击和爬绳脱困后再核验双方当前位置。
function UGCPlayerPawn:CanReceiveShovelHit(attacker)
    if not UGCGameSystem.IsServer() then return false end
    if self.TrapHolder or self:HasLobbyProtection() then return false end
    if attacker and (not UE.IsValid(attacker) or attacker:HasLobbyProtection()) then return false end
    local pc = UGCGameSystem.GetPlayerControllerByPlayerPawn(self)
    return UE.IsValid(pc) and UGCGameSystem.GetPlayerPawnByPlayerController(pc) == self
        and not pc:IsGameplayPawnDead(self) and not UGCPlayerPawnSystem.GetIsInvincible(self)
end

-- 仅供本角色使用。多次受击只续期，死亡和销毁也只释放本次持有的锁。
function UGCPlayerPawn:EndShovelStagger()
    if not UGCGameSystem.IsServer() then return end
    local state = self.ShovelStagger
    if not state then return end
    self.ShovelStagger = nil
    for _, tag in ipairs(state.tags) do
        UGCPersistEffectSystem.SetDynamicStateDisabled(self, tag, false, false)
    end
    if UE.IsValid(state.pc) and state.pc.ShovelStaggerOwner == self then
        state.pc.ShovelStaggerOwner = nil
        local game = UGCGameSystem.GetGameState()
        if UE.IsValid(game) and UE.IsValid(game.YX_RPCComponent) then
            game.YX_RPCComponent:SendToClient(state.pc, "S2C_SetControlLock", false, "Shovel")
        end
    end
end

-- 仅供本角色使用。服务端限制动作，客户端只屏蔽移动输入，保留击飞速度。
function UGCPlayerPawn:BeginShovelStagger(pc)
    if not UGCGameSystem.IsServer() then return end
    self.ShovelInterruptSerial = (self.ShovelInterruptSerial or 0) + 1
    local state = self.ShovelStagger
    if state and state.pc ~= pc then
        self:EndShovelStagger()
        state = nil
    end
    if not state then
        state = {pc=pc, tags={}}
        self.ShovelStagger = state
        pc.ShovelStaggerOwner = self
        for _, name in ipairs(staggerStates) do
            local tag = UGCGameplayTagSystem.RequestGameplayTag(name)
            if tag and UGCGameplayTagSystem.IsValidTag(tag) then
                state.tags[#state.tags+1] = tag
                UGCPersistEffectSystem.SetDynamicStateDisabled(self, tag, true, true)
            end
        end
        local game = UGCGameSystem.GetGameState()
        if UE.IsValid(game) and UE.IsValid(game.YX_RPCComponent) then
            game.YX_RPCComponent:SendToClient(pc, "S2C_SetControlLock", true, "Shovel")
        end
    end
    state.endsAt = UGCGameSystem.GetTimeSeconds(self) + shovelStaggerDuration
end

function UGCPlayerPawn:ReceiveShovelHit(attacker)
    if not UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(attacker) or self == attacker or not self:CanReceiveShovelHit(attacker) then return false end
    local pc = UGCGameSystem.GetPlayerControllerByPlayerPawn(self)
    local origin, source = self:K2_GetActorLocation(), attacker:K2_GetActorLocation()
    local dx, dy = origin.X-source.X, origin.Y-source.Y
    local distance = math.sqrt(dx*dx + dy*dy)
    local direction = distance > 0.01 and Vector.New(dx/distance,dy/distance,0) or attacker:GetActorForwardVector()

    -- 在任何击飞、传送或脱困前按命中时位置掉宝，入包保护由宝物自身判断。
    if UE.IsValid(pc.YXOriginalTreasureComponent) then
        pc.YXOriginalTreasureComponent:ForceDropOriginalTreasure(self, origin)
    end
    local training, runner = self.YXDumbbellTrainingComponent, pc.YXRunningMachineComponent
    if UE.IsValid(training) and training:IsTraining() then training:FinishTraining() end
    if UE.IsValid(runner) and runner.ActivePawn == self then runner:StopRunning("shovel_hit") end
    self:BeginShovelStagger(pc)
    local function launch()
        if UE.IsValid(self) and UE.IsValid(pc) and UGCGameSystem.GetPlayerPawnByPlayerController(pc) == self
            and self:CanReceiveShovelHit(attacker) then
            UGCGameplayTaskSystem.PlayerPawn.HitBack.NewTask(pc, self, direction, shovelHitBack)
        end
    end
    local rope = self.YXRopeClimbingComponent
    if not UE.IsValid(rope) or not rope:InterruptClimbing(launch) then launch() end
    return true
end

function UGCPlayerPawn:ReceiveBeginPlay()
    UGCPlayerPawn.SuperClass.ReceiveBeginPlay(self)

    -- 移动朝向模式：左摇杆定角色朝向，右摇杆只转镜头（全局生效，双端都要设）
    self:InitMoveOrientationMode()

    -- 玩家对地表特殊体积常驻忽略，双端都要设。
    local gameState = UGCGameSystem.GetGameState()
    if UE.IsValid(gameState) then
        gameState:SetPawnIgnoreSpecialVolume(self, true)
    end

    if UGCGameSystem.IsServer() then
        self:InitInServer()
    else
        self:OnRep_HeldMutationSerial()
        NewGuide.OnPawnReady(self)
    end

    if not UGCGameSystem.IsServer() then
        self.RunningTrackChanged = UGCDelegateUtility.CreateLuaDelegate()
        self.RunningTrackChanged:Add(self.RefreshRunningTrail, self)
        self:RefreshRunningTrail()
    end
    self:InitCarryAnim()

    UGCAttributeSystem.AddGameAttributeChangedDelegate(self, "UGCGeneralMoveSpeedScale", function()
        local Value = UGCAttributeSystem.GetGameAttributeValue(self, "UGCGeneralMoveSpeedScale") or 0
        self.STCharacterMovement.MaxAcceleration = StealXConfig.RunningMachine.BaseAcceleration * Value
    end)
end

-- 转向镜头左侧或右侧，不转动镜头；第一人称保持原生跟随。
function UGCPlayerPawn:UpdateRopeFacing(controller,turn,dt)
    if turn == 0 or self.bUseControllerRotationYaw then return end
    local rotation = UGCActorComponentUtility.GetActorRotation(self)
    local yaw = controller:GetControlRotation().Yaw + turn*90
    local delta = (yaw-rotation.Yaw+180)%360-180
    if math.abs(delta) < 0.1 then return end
    local limit = UGCPlayerPawn.MoveOrientRotationRate*dt
    rotation.Yaw = rotation.Yaw + math.max(-limit,math.min(delta,limit))
    if UGCGameSystem.IsServer() then
        UGCActorComponentUtility.SetActorRotation(self,rotation)
    else
        self:K2_SetActorRotation(rotation,false)
    end
end

--- 按视角模式写移动朝向属性（唯一的属性写入点）
---@param IsFPP boolean 是否使用第一人称视角
function UGCPlayerPawn:ApplyMoveOrientationMode(IsFPP)
    self.MoveOrientAppliedFPP = IsFPP

    local MoveComp = self:GetCharacterMovementComponent()

    local Running = self.RunningMachineYaw >= 0
    if IsFPP and not Running then
        -- 第一人称还原框架原生：角色 Yaw 严格跟控制器（镜头）
        self.bUseControllerRotationYaw = true
        self.bShouldDisableFaceRotation = false
        self.bDisableFaceRotation = false
        if MoveComp then
            MoveComp.bOrientRotationToMovement = false
            MoveComp.bUseControllerDesiredRotation = false
        end
        -- 八方向等速是第三人称的补偿，第一人称还原默认
        self.bIsEightWayUniformSpeedEnabled = false
        return
    end

    -- 第三人称或跑步机上：角色 Yaw 不跟镜头
    self.bUseControllerRotationYaw = false
    -- 框架层每帧会把 Yaw 拉回控制器旋转，必须一并关掉
    self.bShouldDisableFaceRotation = true
    self.bDisableFaceRotation = true
    if MoveComp then
        MoveComp.bOrientRotationToMovement = not Running and not self.bRopeControlsFacing
        MoveComp.bUseControllerDesiredRotation = false
        MoveComp.RotationRate = { Pitch = 0, Yaw = UGCPlayerPawn.MoveOrientRotationRate, Roll = 0 }
    end
    -- 各方向等速，否则后退/斜跑比前进慢
    self.bIsEightWayUniformSpeedEnabled = not IsFPP
end

--- 初始化移动朝向。
function UGCPlayerPawn:InitMoveOrientationMode()
    self:ApplyMoveOrientationMode(UGCPlayerPawnSystem.GetIsFPP(self) == true)
end

--- Pawn 池复用不走 BeginPlay、切换视角后属性会被重置，检测到偏离才重设
function UGCPlayerPawn:EnsureMoveOrientationMode()
    local IsFPP = UGCPlayerPawnSystem.GetIsFPP(self) == true
    local MoveComp = self:GetCharacterMovementComponent()
    local Running = self.RunningMachineYaw >= 0
    local FollowCamera = IsFPP and not Running
    if self.MoveOrientAppliedFPP == IsFPP
        and self.bUseControllerRotationYaw == FollowCamera
        and self.bShouldDisableFaceRotation == (not FollowCamera)
        and self.bDisableFaceRotation == (not FollowCamera)
        and self.bIsEightWayUniformSpeedEnabled == (not IsFPP)
        and MoveComp and MoveComp.bOrientRotationToMovement == (not IsFPP and not Running and not self.bRopeControlsFacing) then
        return
    end
    self:ApplyMoveOrientationMode(IsFPP)
end

--- 服务端保留机器引用，只把水平朝向同步给客户端。
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base_C 训练设备实例
function UGCPlayerPawn:SetFacingMachine(Machine)
    if not UGCGameSystem.IsServer() then return end
    self.FacingMachine = Machine
    self.RunningMachineYaw = Machine and Machine:GetRunningYaw() or -1
    self:InitMoveOrientationMode()
    self:AlignToRunningMachine()
end

--- 将角色朝向对齐跑步机。
--- 执行端：双端可用
function UGCPlayerPawn:AlignToRunningMachine()
    if self.RunningMachineYaw < 0 then return end
    if self.FacingMachine and UGCObjectUtility.IsObjectValid(self.FacingMachine) then
        local Yaw = self.FacingMachine:GetRunningYaw()
        if self.RunningMachineYaw ~= Yaw then
            self.RunningMachineYaw = Yaw
        end
    end
    local Rotation = UGCActorComponentUtility.GetActorRotation(self)
    if Rotation.Yaw % 360 == self.RunningMachineYaw then return end
    Rotation.Yaw = self.RunningMachineYaw
    if UGCGameSystem.IsServer() then
        UGCActorComponentUtility.SetActorRotation(self, Rotation)
    else
        self:K2_SetActorRotation(Rotation, false)
    end
end

-- 仅供本角色使用。所有地形共用蓝图开关，关闭时也要显式关闭引擎翻越，保留普通跳跃。
function UGCPlayerPawn:UpdateNativeVault(controller,bUsingRope)
    local training = self.YXDumbbellTrainingComponent
    local bEnable = self.bEnableNativeVault == true and not bUsingRope
        and not (UE.IsValid(training) and training:IsTraining())
    if self.NativeVaultController == controller and self.bNativeVaultActive == bEnable
        and (bEnable or (not self.bVaultIsOpen and not self.bEnableAutoVaultWhenJumpBtnPressed)) then return end
    if not UE.IsValid(controller) or UGCGameSystem.GetPlayerPawnByPlayerController(controller) ~= self
        or (not UGCGameSystem.IsServer() and controller ~= UGCGameSystem.GetLocalPlayerController()) then
        self.NativeVaultController = nil
        return
    end
    self.NativeVaultController = controller
    self.bNativeVaultActive = bEnable
    if self.SetVaultOpening then
        self:SetVaultOpening(bEnable,bEnable and self.bEnableDoubleVault == true)
    else
        self.bVaultIsOpen = bEnable
    end
    self.bEnableAutoVaultWhenJumpBtnPressed = bEnable
end

-- 复用 Pawn 的 Tick，避免组件与角色重复更新位移。
function UGCPlayerPawn:ReceiveTick(DeltaTime)
    UGCPlayerPawn.SuperClass.ReceiveTick(self, DeltaTime)
    if self.TrapHolder and (not UE.IsValid(self.TrapHolder) or not UE.IsValid(self.TrapController)
        or UGCGameSystem.GetPlayerPawnByPlayerController(self.TrapController) ~= self) then self:EndTrapHold() end
    local stagger = self.ShovelStagger
    if stagger and (not UE.IsValid(stagger.pc) or UGCGameSystem.GetPlayerPawnByPlayerController(stagger.pc) ~= self
        or UGCGameSystem.GetTimeSeconds(self) >= stagger.endsAt) then
        self:EndShovelStagger()
    end

    -- 跑步期间每帧校准，平时按配置的帧间隔检查池复用或视角切换。
    self.MoveOrientCheckTick = (self.MoveOrientCheckTick or 0) + 1
    if self.RunningMachineYaw >= 0 or self.MoveOrientCheckTick >= OrientationCheckFrames then
        self.MoveOrientCheckTick = 0
        if UGCGameSystem.IsServer() and self.HeldMutationRow then
            local PC = UGCGameSystem.GetPlayerControllerByPlayerPawn(self)
            if not UE.IsValid(PC) or not self:CanHoldMutationStone(UGCGameSystem.GetPlayerStateByPlayerPawn(self))
                or (UGCGameSystem.GetTimeSeconds(self) > self.MutationHolsterUntil and UE.IsValid(UGCWeaponManagerSystem.GetCurrentWeapon(self)))
                or (UGCBackpackSystemV2.GetItemCountV2(PC, self.HeldMutationRow.ItemID) or 0) < 1 then
                self:StowMutationStone()
            end
        end
        self:EnsureMoveOrientationMode()
        self:AlignToRunningMachine()
    end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(self)
    local climbing = self.YXRopeClimbingComponent
    local bUsingRope = false
    if UE.IsValid(climbing) then
        climbing:UpdateClimbing(DeltaTime,controller)
        bUsingRope = climbing:IsUsingRope()
    end
    self:UpdateNativeVault(controller,bUsingRope)
    self:UpdateCarryAnim()
    if self.HandOriginalTreasure and not UGCGameSystem.IsServer() then
        local Item = self.HandOriginalTreasure.OriginalTreasure
        if UE.IsValid(Item) and Item.bHasCoffinLid then Item:SyncCoffinLid() end
    end
end

function UGCPlayerPawn:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then self:ClearMutationStoneModel() end
    if UGCGameSystem.IsServer() then
        self.DynamicStateEnterHandle:Remove(self.ChangeState, self)
    end
    if self.TrapHolder then self:EndTrapHold() end
    if self.ShovelStagger then self:EndShovelStagger() end
    if self.RunningTrackChanged then
        self.RunningTrackChanged:Remove(self.RefreshRunningTrail, self)
        self.RunningTrackChanged = nil
    end
    -- 持宝时跑步动画不创建刷新定时器，远端角色销毁也要按旧 Pawn 清理本地拖尾。
    if not UGCGameSystem.IsServer() then
        local PC = UGCGameSystem.GetLocalPlayerController()
        local Runner = UE.IsValid(PC) and PC.YXRunningMachineComponent or nil
        if UE.IsValid(Runner) and Runner:IsPawnRunning(self) then
            Runner:ApplyRunningAnim(self, false)
        end
    end
    if self.OriginalTreasureHoldAnim then self:ClearOriginalTreasureHoldVisual() end
    if self.HandOriginalTreasure then self:RestoreHandOriginalTreasure() end
    UGCPlayerPawn.SuperClass.ReceiveEndPlay(self)
    UGCGenericMessageSystem.UnListenUserDefinedMessage(self, "YX.OriginalTreasure.HolderKeyChanged")
end

function UGCPlayerPawn:GetAvailableServerRPCs()
    return "RPC_RequestWorldGuideGoal", "RPC_PutDownTrainingBar", "RPC_FinishDumbbellStow"
end

-- C2S 只允许结束本角色正在进行的这次训练。
function UGCPlayerPawn:RPC_PutDownTrainingBar(Serial)
    if not UGCGameSystem.IsServer() then return end
    local Component = self.YXDumbbellTrainingComponent
    if UE.IsValid(Component) then Component:RequestStopTraining(Serial) end
end

-- C2S 只回报本角色的收尾已结束，训练收益在请求收起时已由专服结清。
function UGCPlayerPawn:RPC_FinishDumbbellStow(Serial)
    if not UGCGameSystem.IsServer() then return end
    local Component = self.YXDumbbellTrainingComponent
    if UE.IsValid(Component) then Component:ConfirmStow(Serial) end
end

-- C2S 仅上报关卡路线和到达轮次。身份取自 RPC 所属 Pawn，目标和距离由专服复核。
function UGCPlayerPawn:RPC_RequestWorldGuideGoal(route, runId)
    if not UGCGameSystem.IsServer() then return end
    local now = UGCGameSystem.GetTimeSeconds(self)
    if now < (self.WorldGuideRequestAt or 0) then return end
    self.WorldGuideRequestAt = now + 0.15
    local bAccepted, reason = WorldGuideCompletion.ReceiveArrival(route, self, runId)
    if not bAccepted and now >= (self.WorldGuideRejectLogAt or 0) then
        self.WorldGuideRejectLogAt = now + 3
        ugcprint(string.format("[WorldGuide] goal_rejected player=%s run=%s reason=%s",
            tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(self)), tostring(runId), tostring(reason)))
    end
end

function UGCPlayerPawn:GetReplicatedProperties()
    return "RopeTerrainId", "RopeAnimState", "RunningMachineYaw", "HeldTreasureCount", "RunningTrackID", "HeldMutationSerial"
end

-- 切换地形时不沿用上一段接近轨迹，落地前的高度仍由攀爬组件维护。
function UGCPlayerPawn:OnRep_RopeTerrainId()
    if UGCGameSystem.IsServer() then return end
    local climbing = self.YXRopeClimbingComponent
    if UE.IsValid(climbing) then
        climbing.RopeScanTime, climbing.RopePath, climbing.RopeRetry = nil, nil, nil
    end
end

--- 判断当前是否允许手持变异石。
--- 执行端：仅服务端
---@param State UGCPlayerState_C 所属玩家状态
---@return boolean 当前是否允许手持变异石
function UGCPlayerPawn:CanHoldMutationStone(State)
    if not UGCGameSystem.IsServer() then return false end
    local Training = self.YXDumbbellTrainingComponent
    return UE.IsValid(State) and self:IsAlive() and not self:IsActionRestricted() and not self:NeedsCarryPose()
        and not State.bRunningMachine and State.StrengthTrainingState ~= "active"
        and not (UE.IsValid(Training) and Training:IsTraining())
end

--- 收起手持变异石。
--- 执行端：仅服务端
function UGCPlayerPawn:StowMutationStone()
    if not UGCGameSystem.IsServer() then return end
    self.MutationHolsterUntil = nil
    self.HeldMutationRow = nil
    self.HeldMutationSerial = 0
end

--- 移除手持变异石模型。
--- 执行端：仅客户端
function UGCPlayerPawn:ClearMutationStoneModel()
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.MutationStoneModel) then
        UGCActorComponentUtility.DestroyActor(self.MutationStoneModel)
    end
    self.MutationStoneModel = nil
end

--- 按同步序号更新变异石展示。
--- 执行端：仅客户端
function UGCPlayerPawn:OnRep_HeldMutationSerial()
    if UGCGameSystem.IsServer() then return end
    if self.HeldMutationSerial == 0 then return self:ClearMutationStoneModel() end
    if UE.IsValid(self.MutationStoneModel) or not UE.IsValid(self.Mesh) then return end
    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(
        "Asset/Blueprint/YXBlueprint/Treasure/BP_HeldMutationStone.BP_HeldMutationStone_C"))
    if not UE.IsValid(Class) then return end
    local Prop = UGCActorComponentUtility.SpawnActor(self, Class, self:K2_GetActorLocation(),
        Rotator.New(0, 0, 0), Vector.New(1, 1, 1), self)
    if not UE.IsValid(Prop) then return end
    Prop:SetActorEnableCollision(false)
    local Model = Prop.StoneMesh
    local Snap = EAttachmentRule.SnapToTarget
    if not UE.IsValid(Model) or not Model:K2_AttachToComponent(self.Mesh, "item_lSocket", Snap, Snap, Snap, false) then
        UGCActorComponentUtility.DestroyActor(Prop)
        ugcprint("[UGCPlayerPawn] 变异石挂接失败 Serial=" .. tostring(self.HeldMutationSerial))
        return
    end
    -- 水晶球模型原点在底部，中心高约 7 cm。
    Model:K2_SetRelativeLocation(Vector.New(0, 0, MutationStoneOffsetZ), false, nil, true)
    self.MutationStoneModel = Prop
end

--- 刷新同步的跑步轨迹。
function UGCPlayerPawn:OnRep_RunningTrackID()
    if UGCGameSystem.IsServer() then return end
    if self.RunningTrackChanged then self.RunningTrackChanged:Broadcast(self.RunningTrackID) end
end

-- 仅供本文件使用。远端玩家不一定公开 PlayerState，拖尾按可见角色上的 ID 更新。
--- 更新角色跑步拖尾。
function UGCPlayerPawn:RefreshRunningTrail()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local Runner = UE.IsValid(PC) and PC.YXRunningMachineComponent or nil
    if UE.IsValid(Runner) and Runner:IsPawnRunning(self) then Runner:UpdateRunningTrail(self, true) end
end

--- 按手持成品数量刷新动作。
--- 执行端：仅客户端
function UGCPlayerPawn:OnRep_HeldTreasureCount()
    if UGCGameSystem.IsServer() then return end
    self:ApplyCarryAnim()
end

--- 调整手持成品计数。
--- 执行端：仅服务端
---@param Delta number 计数变化量
function UGCPlayerPawn:ChangeHeldTreasureCount(Delta)
    if not UGCGameSystem.IsServer() then return end
    self.HeldTreasureCount = math.max(0, self.HeldTreasureCount + Delta)
    self:ApplyCarryPoseBlock()
end

--- 判断是否需要抱持姿势。
--- 执行端：双端可用
---@return boolean 是否需要抱持姿势
function UGCPlayerPawn:NeedsCarryPose()
    return self.bCarryingOriginalTreasure == true or self.HeldTreasureCount > 0
end

--- 按同步角度对齐跑步机。
--- 执行端：仅客户端
function UGCPlayerPawn:OnRep_RunningMachineYaw()
    if UGCGameSystem.IsServer() then return end
    self:InitMoveOrientationMode()
    self:AlignToRunningMachine()
end

function UGCPlayerPawn:OnRep_RopeAnimState()
    if UGCGameSystem.IsServer() then return end
    if self.RopeClimbChanged then
        self.RopeClimbChanged:Broadcast(self.RopeAnimState)
    end
end

function UGCPlayerPawn:SetRopeClimbing(bClimbing, Direction, bAirPose)
    -- 悬停和升降都屏蔽移动自动转身，脱绳立即交回原来的朝向规则。
    if self.bRopeControlsFacing ~= bClimbing then
        -- 短暂上绳后即使已经松手，上绳前的挥击也不能恢复。
        if bClimbing and UGCGameSystem.IsServer() then
            self.ShovelInterruptSerial = (self.ShovelInterruptSerial or 0) + 1
        end
        self.bRopeControlsFacing = bClimbing
        self:EnsureMoveOrientationMode()
    end
    local State = bClimbing and (Direction == 0 and 1 or 2) or (bAirPose and 3 or 0)
    if UGCGameSystem.IsServer() then
        self.RopeAnimState = State
        return
    end
    -- 本机松手立即停播，避免延迟到达的上升状态重新接管动画。
    self.LocalRopeAnimState = State
    self:ApplyCarryAnim()
end

function UGCPlayerPawn:InitInServer()
    if not UGCGameSystem.IsServer() then return end
    self.GMSpawnLocation = self:K2_GetActorLocation()
    self.DynamicStateEnterHandle:Add(self.ChangeState, self)
end

-- 死亡不生成死亡盒子：引擎生成前会回调本函数（ASTExtraBaseCharacter:IsSkipSpawnDeadTombBox）
function UGCPlayerPawn:IsSkipSpawnDeadTombBox(EventInstigater)
    return true
end

function UGCPlayerPawn:ChangeState(CurState)
    if not UGCGameSystem.IsServer() then return end
    if not CurState or tostring(CurState.TagName) ~= "PawnState.Dead" then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerPawn(self)
    if not UE.IsValid(PC) or UGCGameSystem.GetPlayerPawnByPlayerController(PC) ~= self then return end
    if PC:IsGameplayPawnDead(self) then
        PC:HandlePawnDefeat(UGCGameSystem.GetPlayerKeyByPlayerPawn(self))
    end
end

-- 状态变化和强制死亡共用，控制器对同一次死亡只调用一次。
--- 死亡时清理角色交互状态。
--- 执行端：仅服务端
function UGCPlayerPawn:CleanupOnDeath()
    if not UGCGameSystem.IsServer() then return end
    self.RopeTerrainId = 0
    self:StowMutationStone()
    self.NativeVaultController = nil
    if self.TrapHolder then self:EndTrapHold() end
    if self.ShovelStagger then self:EndShovelStagger() end
    local Training = self.YXDumbbellTrainingComponent
    if UE.IsValid(Training) then Training:FinishTraining() end
end

-- 搬运原始宝物的表现：原始宝物广播「持有者变更」全局消息（双端），Pawn 只按自己的 Key 决定换不换动作
--- 初始化抱持动画。
function UGCPlayerPawn:InitCarryAnim()
    if not UGCGameSystem.IsServer() then
        self.RopeClimbChanged = UGCDelegateUtility.CreateLuaDelegate()
        self.RopeClimbChanged:Add(self.ApplyCarryAnim, self)
        self:ApplyCarryAnim()
    end
    local Message = "YX.OriginalTreasure.HolderKeyChanged"
    UGCGenericMessageSystem.RegisterUserDefinedMessage(Message)
    UGCGenericMessageSystem.ListenUserDefinedGlobalMessage(self, Message, self,
        function(...) self:OnOriginalTreasureHolderChanged(...) end)
end

-- 原始宝物广播了持有者变更：只看新旧持有者是不是自己，是就换动作
--- 持有者变化时更新抱持表现。
--- 执行端：双端可用
---@param _ any 未使用的事件参数
---@param NewHolderKey number 新持有者的玩家标识，0 表示无人持有
---@param PreviousHolderKey number 上一位持有者的玩家标识
function UGCPlayerPawn:OnOriginalTreasureHolderChanged(_, NewHolderKey, PreviousHolderKey)
    if not UGCObjectUtility.IsObjectValid(self) then return end
    local New = tonumber(NewHolderKey) or 0
    local Prev = tonumber(PreviousHolderKey) or 0
    local IsNewHolder, IsPrevHolder
    if UGCGameSystem.IsServer() then
        local MyKey = UGCGameSystem.GetPlayerKeyByPlayerPawn(self)
        IsNewHolder = MyKey ~= nil and MyKey > 0 and MyKey == New
        IsPrevHolder = MyKey ~= nil and MyKey > 0 and MyKey == Prev
    else
        -- 客户端拿不到其他玩家的 PC，按 Key 反查 Pawn（跑步机找人也是这么做的）
        IsNewHolder = New > 0 and UGCGameSystem.GetPlayerPawnByPlayerKey(New) == self
        IsPrevHolder = Prev > 0 and UGCGameSystem.GetPlayerPawnByPlayerKey(Prev) == self
    end
    if not IsNewHolder and not IsPrevHolder then
        -- 其他玩家抢先拾取时，也要结束本地的临时挂接。
        local Hand = self.HandOriginalTreasure
        if Hand and not Hand.bPuttingDown and UE.IsValid(Hand.OriginalTreasure) and Hand.OriginalTreasure:IsOccupied() then
            self:StopOriginalTreasureHoldAnim()
        end
        return
    end
    self.bCarryingOriginalTreasure = IsNewHolder
    if self.OriginalTreasureHoldAnim then
        self:StopOriginalTreasureHoldAnim()
    else
        self:ApplyCarryAnim()
    end
end
-- 搬运中禁掉蹲/趴（仅服务端）：单节点混合空间只有站立采样，姿态必须锁在站立；跳跃不限制
--- 应用抱持姿势限制。
function UGCPlayerPawn:ApplyCarryPoseBlock()
    if not UGCGameSystem.IsServer() then return end
    local bCarrying = self:NeedsCarryPose()
    if bCarrying == (self.CarryPoseBlocked == true) then return end
    self.CarryPoseBlocked = bCarrying
    for _, TagName in ipairs({"PawnState.Pose.Crouch", "PawnState.Pose.Prone"}) do
        local Tag = UGCGameplayTagSystem.RequestGameplayTag(TagName)
        if Tag ~= nil and UGCGameplayTagSystem.IsValidTag(Tag) then
            -- 禁用计数 +1 / -1 配对；禁用时打断已经在蹲/趴的姿态
            UGCPersistEffectSystem.SetDynamicStateDisabled(self, Tag, bCarrying, bCarrying)
        end
    end
end

local OriginalTreasureHandSocket = "WeaponSocket_L"

--- 切换原始宝物模型的绝对旋转。
--- 执行端：仅客户端
---@param Model USceneComponent 宝物模型组件
---@param Absolute boolean 是否使用世界绝对旋转
function UGCPlayerPawn.SetOriginalTreasureAbsoluteRotation(Model, Absolute)
    if UGCGameSystem.IsServer() then return end
    local Location = Model.bAbsoluteLocation
    local Scale = Model.bAbsoluteScale
    Model:SetAbsolute(Location == true or Location == 1, Absolute, Scale == true or Scale == 1)
end

--- 记录原始宝物挂接调试信息。
--- 执行端：仅客户端
---@param Stage string 当前挂接阶段
---@param Model USceneComponent 宝物模型组件
---@param Parent USceneComponent 父组件
---@param Socket string 挂接插槽名
---@param Result any 挂接操作结果
function UGCPlayerPawn.LogOriginalTreasureAttachment(Stage, Model, Parent, Socket, Result)
    local Ok, ActualParent, ActualSocket = pcall(function()
        return Model:GetAttachParent(), Model:GetAttachSocketName()
    end)
    if Result and Ok and ActualParent == Parent and ActualSocket == Socket then return end
    ugcprint("[OriginalTreasureAttach] " .. Stage .. "异常 返回=" .. tostring(Result)
        .. " 父组件匹配=" .. tostring(Ok and ActualParent == Parent)
        .. " 预期插槽=" .. tostring(Socket) .. " 实际插槽=" .. tostring(Ok and ActualSocket or "回读失败"))
end

-- 只移动模型，原始宝物的根组件仍留在服务端同步的位置。
--- 将原始宝物挂接到手部。
--- 执行端：仅客户端
---@param OriginalTreasure BP_OriginalTreasure_Base_C 原始宝物实例
---@param bPuttingDown boolean 是否处于放下动作中
function UGCPlayerPawn:AttachOriginalTreasureToHand(OriginalTreasure, bPuttingDown)
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(OriginalTreasure) or not UE.IsValid(OriginalTreasure.StaticMesh) then
        ugcprint("[OriginalTreasureAttach] 跳过挂接：原始宝物或 StaticMesh 无效")
        return
    end
    if not UE.IsValid(self.Mesh) or self.HandOriginalTreasure then return end
    if bPuttingDown then
        local HolderKey = tonumber(OriginalTreasure.HolderKey) or 0
        if HolderKey <= 0 or UGCGameSystem.GetPlayerPawnByPlayerKey(HolderKey) ~= self then return end
    elseif OriginalTreasure:IsOccupied() then
        return
    end
    local Model = OriginalTreasure.StaticMesh
    local Parent = Model:GetAttachParent()
    local Exists = UE.IsValid(Parent) and self.Mesh:DoesSocketExist(OriginalTreasureHandSocket)
    if not Exists then
        ugcprint("[OriginalTreasureAttach] " .. (UE.IsValid(Parent) and "插槽不可用 " .. OriginalTreasureHandSocket or "原父组件无效"))
        return
    end
    local Socket = Model:GetAttachSocketName()
    if Socket == OriginalTreasureHandSocket then return end
    local Transform = Model:GetRelativeTransform()
    local Absolute = Model.bAbsoluteRotation
    local Snap = EAttachmentRule.SnapToTarget
    local Attached = Model:K2_AttachToComponent(self.Mesh, OriginalTreasureHandSocket, Snap, EAttachmentRule.KeepWorld, EAttachmentRule.KeepWorld, false)
    UGCPlayerPawn.LogOriginalTreasureAttachment("挂接", Model, self.Mesh, OriginalTreasureHandSocket, Attached)
    if Attached then
        OriginalTreasure.HandPawn = self
        self.HandOriginalTreasure = {OriginalTreasure = OriginalTreasure, bPuttingDown = bPuttingDown, Model = Model, Parent = Parent, Socket = Socket, Transform = Transform,
            AbsoluteRotation = Absolute == true or Absolute == 1}
        UGCPlayerPawn.SetOriginalTreasureAbsoluteRotation(Model, true)
        Model:K2_SetWorldRotation(UGCMathUtility.MakeRotator(0, 0, 0), false, nil, true)
    end
end

--- 清理手持原始宝物的表现。
--- 执行端：仅客户端
function UGCPlayerPawn:ClearOriginalTreasureHoldVisual()
    if UGCGameSystem.IsServer() then return end
    self.OriginalTreasureHoldRequest = nil
    self.OriginalTreasureHoldAnim = nil
    if self.RemoteOriginalTreasureTimer then
        UGCTimerUtility.RemoveLuaTimer(self.RemoteOriginalTreasureTimer)
        self.RemoteOriginalTreasureTimer = nil
    end
    if self.HandOriginalTreasure then self:RestoreHandOriginalTreasure() end
end

--- 恢复手中的原始宝物模型。
--- 执行端：仅客户端
function UGCPlayerPawn:RestoreHandOriginalTreasure()
    if UGCGameSystem.IsServer() then return end
    local Hand = self.HandOriginalTreasure
    self.HandOriginalTreasure = nil
    if not Hand then return end
    if UE.IsValid(Hand.OriginalTreasure) and Hand.OriginalTreasure.HandPawn == self then Hand.OriginalTreasure.HandPawn = nil end
    if UE.IsValid(Hand.Model) then UGCPlayerPawn.SetOriginalTreasureAbsoluteRotation(Hand.Model, Hand.AbsoluteRotation) end
    if not UE.IsValid(Hand.Model) or not UE.IsValid(Hand.Parent) then
        ugcprint("[OriginalTreasureAttach] 跳过恢复：模型或原父组件无效")
        return
    end
    local CurrentParent = Hand.Model:GetAttachParent()
    if CurrentParent ~= self.Mesh then
        ugcprint("[OriginalTreasureAttach] 跳过恢复：当前父组件=" .. tostring(CurrentParent) .. " 预期=" .. tostring(self.Mesh))
        return
    end
    local Keep = EAttachmentRule.KeepRelative
    local Restored = Hand.Model:K2_AttachToComponent(Hand.Parent, Hand.Socket, Keep, Keep, Keep, false)
    UGCPlayerPawn.LogOriginalTreasureAttachment("恢复", Hand.Model, Hand.Parent, Hand.Socket, Restored)
    if Restored then
        Hand.Model:K2_SetRelativeTransform(Hand.Transform, false, nil, true)
        if UE.IsValid(Hand.OriginalTreasure) and Hand.OriginalTreasure.GroundMeshOffset then
            Hand.Model:K2_SetRelativeLocation(Hand.OriginalTreasure.GroundMeshOffset, false, nil, true)
            if Hand.OriginalTreasure.bHasCoffinLid then Hand.OriginalTreasure:SyncCoffinLid() end
        end
    end
end

--- 播放抱起原始宝物的动画。
--- 执行端：仅客户端
---@param Key string 原始宝物交互动画键
---@param OriginalTreasure BP_OriginalTreasure_Base_C 原始宝物实例
---@return number|nil 动画时长（秒）
function UGCPlayerPawn:StartOriginalTreasureHoldAnim(Key, OriginalTreasure)
    if UGCGameSystem.IsServer() then return end
    if self.RopeAnimOn or not UE.IsValid(self.Mesh) then return end
    local Anim = self.ExtraAnimList and self.ExtraAnimList:Get(Key)
    if not UE.IsValid(Anim) then
        ugcprint("[OriginalTreasure] ExtraAnimList 未取到动画 " .. Key)
        return
    end
    local Duration = Anim:GetPlayLength() or Anim.SequenceLength
    if not Duration or Duration <= 0 then
        ugcprint("[OriginalTreasure] 无法读取动画时长 " .. Key)
        return
    end
    if self.OriginalTreasureHoldAnim then self:ClearOriginalTreasureHoldVisual() end
    self.OriginalTreasureHoldAnim = Anim
    self.CarryAnimOn = false
    self.Mesh:PlayAnimation(Anim, false)
    self.Mesh:SetPlayRate(1)
    -- 仅在拾取和放下动画期间让模型跟手，结束或取消后恢复到原始宝物的根组件。
    if OriginalTreasure and (Key == "OriginalTreasurePickUp" or Key == "OriginalTreasurePutDown") then
        self:AttachOriginalTreasureToHand(OriginalTreasure, Key == "OriginalTreasurePutDown")
    end
    -- 远端停止消息可能丢失，动画结束时自行还原。
    if self ~= UGCGameSystem.GetLocalPlayerPawn() then
        self.RemoteOriginalTreasureTimer = UGCTimerUtility.CreateLuaTimer(Duration, function()
            if not UE.IsValid(self) then return end
            self.RemoteOriginalTreasureTimer = nil
            self:StopOriginalTreasureHoldAnim()
        end, false)
    end
    return Duration
end

--- 停止抱起动画。
--- 执行端：仅客户端
function UGCPlayerPawn:StopOriginalTreasureHoldAnim()
    if UGCGameSystem.IsServer() then return end
    if not self.OriginalTreasureHoldAnim then return end
    self:ClearOriginalTreasureHoldVisual()
    self:ApplyCarryAnim(true)
end

-- 爬绳期间仍记录持有原始宝物变化，退出时按最新状态恢复。
--- 应用或还原抱持动画。
---@param ForceRestore boolean 是否强制还原原有动画
function UGCPlayerPawn:ApplyCarryAnim(ForceRestore)
    self:ApplyCarryPoseBlock()
    if UGCGameSystem.IsServer() then return end
    local bCarrying = self:NeedsCarryPose()
    local State = self.RopeAnimState
    if self.LocalRopeAnimState ~= nil and UGCGameSystem.GetLocalPlayerPawn() == self then
        State = self.LocalRopeAnimState
    end
    local Climbing = State == 1 or State == 2
    if self.OriginalTreasureHoldAnim and not Climbing then return end
    -- 绳顶离开后直接使用空中姿势，避免基础动画蓝图在正向竖直速度下重新播放蹬地起跳。
    -- 持宝时仍走原来的搬运分支。未配置空中动画时正常交回动画蓝图。
    local Air = State == 3 and not bCarrying and self.ExtraAnimList and self.ExtraAnimList:Get("RopeAir") or nil
    local bAir = UE.IsValid(Air)
    if ForceRestore ~= true and not Climbing and not bAir and not self.RopeAnimOn
        and bCarrying == (self.CarryAnimOn == true) then return end
    local Mesh = self.Mesh
    if Mesh == nil or not UGCObjectUtility.IsObjectValid(Mesh) then return end
    if Climbing or bAir then
        if self.OriginalTreasureHoldAnim then self:ClearOriginalTreasureHoldVisual() end
        local Rate = State == 1 and 0 or 1
        local Key = bAir and "RopeAir" or "RopeClimb"
        if self.RopeAnimOn == Key then
            Mesh:SetPlayRate(Rate)
            return
        end
        local Anim = Air or (self.ExtraAnimList and self.ExtraAnimList:Get("RopeClimb"))
        if not UGCObjectUtility.IsObjectValid(Anim) then
            ugcprint("[SdfRope] ExtraAnimList 未取到动画 RopeClimb")
            return
        end
        self.RopeAnimOn = Key
        self.CarryAnimOn = false
        Mesh:PlayAnimation(Anim, Climbing)
        Mesh:SetPlayRate(Rate)
        return
    end
    if bCarrying and not UE.IsValid(self.StealBlendSpace) then
        if not self.RopeAnimOn and ForceRestore ~= true then return end
        bCarrying = false
    end
    if self.RopeAnimOn then Mesh:SetPlayRate(1) end
    self.RopeAnimOn = false
    self.CarryAnimOn = bCarrying
    self.CarryBlendInput = nil
    if bCarrying then
        Mesh:PlayAnimation(self.StealBlendSpace, true)
        -- 速率统一从 1 起步：上跑步机时由 UpdateCarryAnim 按玩家速度倍率接管
        self.CarryPlayRate = nil
        Mesh:SetPlayRate(1)
    else
        Mesh:SetAnimationMode((EAnimationMode and EAnimationMode.AnimationBlueprint) or 0)
        -- 上机广播可能先于收回宝物到达，结束抱持时按当前跑步状态恢复动作。
        local PC = UGCGameSystem.GetLocalPlayerController()
        local Runner = UE.IsValid(PC) and PC.YXRunningMachineComponent or nil
        if UE.IsValid(Runner) and Runner:IsPawnRunning(self) then
            Runner:ApplyRunningAnim(self, true, true)
        end
    end
end

-- 搬运中按速度变化喂混合空间输入
--- 根据当前手持状态刷新动画。
function UGCPlayerPawn:UpdateCarryAnim()
    if UGCGameSystem.IsServer() then return end
    if not self.CarryAnimOn then return end
    local Mesh = self.Mesh
    if Mesh == nil or not UGCObjectUtility.IsObjectValid(Mesh) then return end
    -- 恢复走路或举铃的动画蓝图后，搬运状态可能晚一帧清除。仅单节点实例可接收混合空间输入。
    if Mesh:GetAnimationMode() ~= ((EAnimationMode and EAnimationMode.AnimationSingleNode) or 1) then return end
    local AnimInst = Mesh:GetAnimInstance()
    if not UE.IsValid(AnimInst) then return end
    -- 搬运中上了跑步机：人被吸附、速度为 0，固定喂前进跑采样，步频交给播放速率（与跑步机同一套换算）
    local PC = UGCGameSystem.GetLocalPlayerController()
    local RunComp = PC and PC.YXRunningMachineComponent
    if RunComp ~= nil and RunComp:IsPawnRunning(self) then
        local Rate = RunComp:GetRunAnimRate(self)
        if self.CarryPlayRate ~= Rate then
            self.CarryPlayRate = Rate
            Mesh:SetPlayRate(Rate)
        end
        local LastInput = self.CarryBlendInput
        if LastInput == nil or math.abs(CarryForwardSpeed - LastInput.Y) >= CarryBlendThreshold then
            self.CarryBlendInput = {X = 0, Y = CarryForwardSpeed}
            AnimInst:SetBlendSpaceInput(Vector.New(0, CarryForwardSpeed, 0))
        end
        return
    end
    if self.CarryPlayRate ~= nil then
        self.CarryPlayRate = nil
        Mesh:SetPlayRate(1)
    end
    local Vel = self:GetVelocity()
    local Right = self:GetActorRightVector()
    local Forward = self:GetActorForwardVector()
    if Vel == nil or Right == nil or Forward == nil then return end
    local X = Vel.X * Right.X + Vel.Y * Right.Y + Vel.Z * Right.Z
    local Y = Vel.X * Forward.X + Vel.Y * Forward.Y + Vel.Z * Forward.Z
    local Last = self.CarryBlendInput
    if Last ~= nil and math.abs(X - Last.X) < CarryBlendThreshold
        and math.abs(Y - Last.Y) < CarryBlendThreshold then return end
    X = math.max(-CarrySideSpeed, math.min(CarrySideSpeed, X))
    Y = math.max(-CarryBackSpeed, math.min(CarryForwardSpeed, Y))
    self.CarryBlendInput = {X = X, Y = Y}
    AnimInst:SetBlendSpaceInput(Vector.New(X, Y, 0))
end
return UGCPlayerPawn
