---@class UGCPlayerPawn_C:BP_UGCPlayerPawn_C
--Edit Below--
local UGCPlayerPawn = {}
 
function UGCPlayerPawn:ReceiveBeginPlay()
    UGCPlayerPawn.SuperClass.ReceiveBeginPlay(self)

    if UGCGameSystem.IsServer() then
        self:InitInServer()
    else
        -- self:OnRep_CoverAllAvatarMeshInfo()
    end

    UGCAttributeSystem.AddGameAttributeChangedDelegate(self, "UGCGeneralMoveSpeedScale", function()
        local Value = UGCAttributeSystem.GetGameAttributeValue(self, "UGCGeneralMoveSpeedScale") or 0
        self.STCharacterMovement.MaxAcceleration = 8192 * Value
    end)
end

-- function UGCPlayerPawn:ReceiveTick(DeltaTime)
--     UGCPlayerPawn.SuperClass.ReceiveTick(self, DeltaTime)
--     -- local Velocity = self:GetVelocity()
--     -- local VelocityText = string.format("X=%.2f Y=%.2f Z=%.2f", Velocity.X, Velocity.Y, Velocity.Z)
--     -- --ugcprint("[UGCPlayerPawn] ReceiveTick " .. VelocityText)
--     -- UGCDebugSystem.PrintToScreen(VelocityText)
--     -- UGCDebugSystem.PrintToScreen(self.STCharacterMovement.MaxAcceleration)
-- end

--[[
function UGCPlayerPawn:ReceiveEndPlay()
    UGCPlayerPawn.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function UGCPlayerPawn:GetAvailableServerRPlayerControllers()
    return
end
--]]

function UGCPlayerPawn:GetReplicatedProperties()
    return {"__SubObjectRepList", "Lazy"}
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