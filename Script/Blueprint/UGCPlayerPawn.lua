---@class UGCPlayerPawn_C:BP_UGCPlayerPawn_C
--Edit Below--
local UGCPlayerPawn = {
    -- 第三人称转身速度（度/秒）；第一人称角色 Yaw 硬跟镜头，不使用该速率
    MoveOrientRotationRate = 720,
}
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.NewPlayerGuide")
local WorldGuideCompletion = UGCGameSystem.UGCRequire("Script.Common.WorldGuideCompletion")
 
function UGCPlayerPawn:ReceiveBeginPlay()
    UGCPlayerPawn.SuperClass.ReceiveBeginPlay(self)

    -- 移动朝向模式：左摇杆定角色朝向，右摇杆只转镜头（全局生效，双端都要设）
    self:InitMoveOrientationMode()

    -- 玩家对地表特殊体积常驻忽略，双端都要设。
    local gameState = UGCGameSystem.GetGameState()
    if UE.IsValid(gameState) then
        local bApplied = gameState:SetPawnIgnoreSpecialVolume(self, true)
        ugcprint('[SpecialVolume] 玩家忽略体积 已应用=' .. tostring(bApplied))
    end

    if UGCGameSystem.IsServer() then
        self:InitInServer()
    else
        NewGuide.OnPawnReady(self)
    end

    UGCAttributeSystem.AddGameAttributeChangedDelegate(self, "UGCGeneralMoveSpeedScale", function()
        local Value = UGCAttributeSystem.GetGameAttributeValue(self, "UGCGeneralMoveSpeedScale") or 0
        self.STCharacterMovement.MaxAcceleration = 8192 * Value
    end)
end

--- 按视角模式写移动朝向属性（唯一的属性写入点）
---@param IsFPP boolean
function UGCPlayerPawn:ApplyMoveOrientationMode(IsFPP)
    self.MoveOrientAppliedFPP = IsFPP

    local MoveComp = self:GetCharacterMovementComponent()

    if IsFPP then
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

    -- 第三人称：角色 Yaw 不跟镜头，否则右摇杆会把角色拽着转
    self.bUseControllerRotationYaw = false
    -- 框架层每帧会把 Yaw 拉回控制器旋转，必须一并关掉
    self.bShouldDisableFaceRotation = true
    self.bDisableFaceRotation = true
    if MoveComp then
        MoveComp.bOrientRotationToMovement = true
        MoveComp.bUseControllerDesiredRotation = false
        MoveComp.RotationRate = { Pitch = 0, Yaw = UGCPlayerPawn.MoveOrientRotationRate, Roll = 0 }
    end
    -- 各方向等速，否则后退/斜跑比前进慢
    self.bIsEightWayUniformSpeedEnabled = true
end

function UGCPlayerPawn:InitMoveOrientationMode()
    self:ApplyMoveOrientationMode(UGCPlayerPawnSystem.GetIsFPP(self) == true)
end

--- Pawn 池复用不走 BeginPlay、切换视角后属性会被重置，检测到偏离才重设
function UGCPlayerPawn:EnsureMoveOrientationMode()
    local IsFPP = UGCPlayerPawnSystem.GetIsFPP(self) == true
    local MoveComp = self:GetCharacterMovementComponent()
    if self.MoveOrientAppliedFPP == IsFPP
        and self.bUseControllerRotationYaw == (not IsFPP)
        and self.bShouldDisableFaceRotation == (not IsFPP)
        and self.bIsEightWayUniformSpeedEnabled == (not IsFPP)
        and MoveComp and MoveComp.bOrientRotationToMovement == (not IsFPP) then
        return
    end
    self:ApplyMoveOrientationMode(IsFPP)
end

-- 返程绳上升：由 Pawn 的 Tick 驱动所属控制器上的上升状态。
function UGCPlayerPawn:ReceiveTick(DeltaTime)
    UGCPlayerPawn.SuperClass.ReceiveTick(self, DeltaTime)

    -- 池复用兜底：约 10 帧校准一次，正常路径只读不写
    self.MoveOrientCheckTick = (self.MoveOrientCheckTick or 0) + 1
    if self.MoveOrientCheckTick >= 10 then
        self.MoveOrientCheckTick = 0
        self:EnsureMoveOrientationMode()
    end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(self)
    if UE.IsValid(controller) then controller:UpdateSdfRopeRise() end
end

--[[
function UGCPlayerPawn:ReceiveEndPlay()
    UGCPlayerPawn.SuperClass.ReceiveEndPlay(self) 
end
--]]

function UGCPlayerPawn:GetAvailableServerRPCs()
    return "RPC_RequestWorldGuideGoal"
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
        print(string.format("[WorldGuide] goal_rejected player=%s run=%s reason=%s",
            tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(self)), tostring(runId), tostring(reason)))
    end
end

function UGCPlayerPawn:GetReplicatedProperties()
    return
end

function UGCPlayerPawn:InitInServer()
    self.DynamicStateEnterHandle:Add(self.ChangeState, self)
end

-- 死亡不生成死亡盒子：引擎生成前会回调本函数（ASTExtraBaseCharacter:IsSkipSpawnDeadTombBox）
function UGCPlayerPawn:IsSkipSpawnDeadTombBox(EventInstigater)
    return true
end

function UGCPlayerPawn:ChangeState(CurState)
    ugcprint("[UGCPlayerPawn:ChangeState] " .. tostring(CurState.TagName))
    -- 获取状态标签
    local DeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead")

    local PlayerKey = UGCGameSystem.GetPlayerKeyByPlayerPawn(self)
    if not UGCGameSystem.IsServer() then
        return
    end

    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerPawn(self)
    local GameState = UGCGameSystem.GetGameState()
    if UGCGameplayTagSystem.IsValidTag(DeadTag) and UGCPersistEffectSystem.HasDynamicState(self, DeadTag) and tostring(CurState.TagName) == "PawnState.Dead" then
        -- 处理死亡状态逻辑：延时后复活玩家
        if PlayerKey then
            -- 死亡时若持有蛋，把蛋掉落在死亡位置（须早于角色销毁）
            local PlayerController = UGCGameSystem.GetPlayerControllerByPlayerPawn(self)
            if PlayerController ~= nil and PlayerController.YXEggComponent ~= nil then
                PlayerController.YXEggComponent:DropEggOnDeath(self)
            end
            -- 死亡时若正在跑步机上累计：停止累计并结算（加不上的部分待补发），复活后补回永久速度
            if PlayerController ~= nil and PlayerController.YXRunningMachineComponent ~= nil then
                PlayerController.YXRunningMachineComponent:OnOwnerPawnDead(self)
            end

            local RespawnDelayTime = 1        -- 复活延时（秒），可按需调整
            local IsDestoryAlivePawn = false  -- 角色已死亡，无需销毁存活角色
            local DestroyDelayTime = 0.01     -- 销毁延时，不能为0
            ugcprint(string.format("[UGCPlayerPawn:ChangeState] Player %s died, respawn after %ss", tostring(PlayerKey), tostring(RespawnDelayTime)))
            UGCPlayerPawnSystem.RespawnPlayer(PlayerKey, RespawnDelayTime, IsDestoryAlivePawn, DestroyDelayTime)
        else
            ugcprint("[UGCPlayerPawn:ChangeState] Enter Dead state but PlayerKey not found.")
        end
    end
end

return UGCPlayerPawn
