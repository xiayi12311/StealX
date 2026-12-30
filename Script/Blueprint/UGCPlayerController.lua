---@class UGCPlayerController_C:BP_UGCPlayerController_C
---@field YX_TreasureComponent YX_TreasureComponent_C
---@field YX_DisplayTableComponent YX_DisplayTableComponent_C
---@field YXWidgetMangerComponent YXWidgetMangerComponent_C
---@field YXTerritoryComponent YXTerritoryComponent_C
---@field YXOriginalTreasureComponent YXOriginalTreasureComponent_C
---@field YXFloatTextComponent YXFloatTextComponent_C
---@field YXRunningMachineComponent YXRunningMachineComponent_C
--Edit Below--
local UGCPlayerController = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")

local MutationHolsterGraceTime = 1  -- 取出变异石后等待武器收起的宽限时间（秒），避免切换期间误收回变异石。

UGCPlayerController.QuickBarSnapshot = ""
UGCPlayerController.CoffinCollectBatch = 0
UGCPlayerController.PassageHint = {zone=0}
UGCPlayerController.HeldOriginalTreasureSlot = 0
-- 成品背包按页读取，快捷收回只需同步本人手持的这一格。
UGCPlayerController.HeldBagTreasure = { Slot = 0 }
local Delegate = require("common.Delegate")
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local Commerce = UGCGameSystem.UGCRequire("Script.Common.YX_CommerceManager")
local Rope = UGCGameSystem.UGCRequire("Script.Common.Rope.SdfRope")
local GuardianArrow = UGCGameSystem.UGCRequire("Script.UI.RopeGuardianArrow")
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.NewPlayerGuide")
local GuideCompletion = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideCompletion")
local GuideSession = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideSession")
local DeadTag = nil
local shovelSkillPath = "Asset/Blueprint/Prefabs/Skills/SdfShovelSwing.SdfShovelSwing_C"

-- 离开跑步机委托
UGCPlayerController.LeaveRunningMachineDelegate = Delegate.New()

-- 首击由引擎处理，只在按住期间检查已授予的挖掘技能。
function UGCPlayerController:BeginDigHold()
    if UGCGameSystem.IsServer() or self.DigHold then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not UE.IsValid(pawn) or pawn:IsShovelSwingBlocked() then return end
    local item = UGCWeaponManagerSystem.GetCurrentWeapon(pawn)
    if not UE.IsValid(item) then return end
    local path = UGCGameSystem.GetUGCResourcesFullPath(shovelSkillPath)
    local skills = UGCPersistEffectSystem.GetSkillsByClass(pawn, path)
    for _, skill in pairs(skills or {}) do
        if UE.IsValid(skill) and skill:GetOwnerActor() == pawn then
            local hold = {
                Item = UGCObjectUtility.MakeWeakObjectPtr(item),
                Skill = UGCObjectUtility.MakeWeakObjectPtr(skill),
                bSawActive = skill:IsActivating(),
                WaitUntil = UGCGameSystem.GetTimeSeconds(self) + 1
            }
            self.DigHold = hold
            hold.Timer, hold.Callback = UGCGameSystem.SetTimer(self, function()
                if UE.IsValid(self) and self.DigHold == hold then self:UpdateDigHold(hold) end
            end, 0.08, true)
            if not hold.Timer then self.DigHold = nil end
            if UGCGameSystem.IsDebug() then
                ugcprint("[OLA] type=event module=DigHold side=client event=press")
            end
            return
        end
    end
end

-- 仅供本控制器使用。每次续挥前须观察到上一轮技能确实激活过，避免首击延迟时重复请求。
function UGCPlayerController:UpdateDigHold(hold)
    if UGCGameSystem.IsServer() then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    local item = UGCObjectUtility.GetObjectFromWeakObjectPtr(hold.Item)
    local skill = UGCObjectUtility.GetObjectFromWeakObjectPtr(hold.Skill)
    if not UE.IsValid(pawn) or not UE.IsValid(item) or not UE.IsValid(skill)
        or skill:GetOwnerActor() ~= pawn or UGCWeaponManagerSystem.GetCurrentWeapon(pawn) ~= item
        or self:IsGameplayPawnDead(pawn) or pawn:IsShovelSwingBlocked() then
        self:EndDigHold()
        return
    end
    local now = UGCGameSystem.GetTimeSeconds(self)
    if skill:IsActivating() then
        hold.bSawActive = true
        hold.WaitUntil = now + 1
        return
    end
    if now >= hold.WaitUntil then
        self:EndDigHold()
        return
    end
    if not hold.bSawActive or not skill:CanActivateSkill() then return end
    hold.bSawActive = false
    hold.WaitUntil = now + 1
    skill:ActivateSkill()
    if UGCGameSystem.IsDebug() then
        ugcprint("[OLA] type=event module=DigHold side=client event=repeat_request")
    end
end

-- 松开只取消下一轮请求，当前挥击的动画、命中及结束流程保持不变。
function UGCPlayerController:EndDigHold()
    if UGCGameSystem.IsServer() or not self.DigHold then return end
    local hold = self.DigHold
    self.DigHold = nil
    if hold.Timer then UGCGameSystem.ClearTimer(self, hold.Timer) end
    hold.Timer, hold.Callback, hold.Item, hold.Skill = nil, nil, nil, nil
    if UGCGameSystem.IsDebug() then
        ugcprint("[OLA] type=event module=DigHold side=client event=stop")
    end
end

-- 上绳或收武器时停止连挥，只取消当前角色自己的铲子技能，保留其他技能和蒙太奇。
function UGCPlayerController:InterruptShovelSwing(pawn)
    if not UE.IsValid(pawn) or UGCGameSystem.GetPlayerPawnByPlayerController(self) ~= pawn then return end
    if not UGCGameSystem.IsServer() then self:EndDigHold() end
    local path = UGCGameSystem.GetUGCResourcesFullPath(shovelSkillPath)
    for _, skill in pairs(UGCPersistEffectSystem.GetSkillsByClass(pawn, path) or {}) do
        if UE.IsValid(skill) and skill:GetOwnerActor() == pawn and skill:IsActivating() then
            skill:CancelSkill()
        end
    end
end

function UGCPlayerController:ReceiveBeginPlay()
    Commerce.Attach(self)
    UGCPlayerController.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        -- 强制死亡也会广播 PawnDefeat，但不一定进入 PawnState.Dead。
        UGCGenericMessageSystem.ListenGlobalMessage(self, UGCGenericMessageSystem.Messages.UGC.PlayerPawn.PawnDefeat,
            self, function(First, Second)
                if not UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
                -- 部分消息包装会把监听对象放在业务参数前面。
                self:HandlePawnDefeat(First == self and Second or First)
            end)
        UGCGenericMessageSystem.ListenGlobalMessage(self, UGCGenericMessageSystem.Messages.UGC.PlayerPawn.PawnRespawn,
            self, function(First, Second)
                if not UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
                local Key = tonumber(First == self and Second or First)
                if Key and Key == UGCGameSystem.GetPlayerKeyByPlayerController(self) then
                    self.bDeathRespawnPending = false
                    local Machine = self.YXRunningMachineComponent
                    if UE.IsValid(Machine) then Machine:OnOwnerPawnRespawn() end
                end
            end)
        -- 背包 V2 组件由 GamePart 在玩家进场时动态创建，早于它发物品必然取不到组件
        ugcprint("[YXBackpack] 注册背包 GamePart 就绪监听")
        UGCGenericMessageSystem.ListenGlobalMessage(self, UGCGenericMessageSystem.Messages.UGC.GamePart.GamePartLoadedForPlayer, self,
            function(...) self:OnBackpackGamePartLoaded(...) end)
        local State = UGCGameSystem.GetPlayerStateByPlayerController(self)
        if UE.IsValid(State) and State.bArchiveInited then
            self.OriginalTreasureBag = State:GetPublicOriginalTreasures()
            self.TreasureAtlas = State.TreasureAtlas or ""
        end
        NewGuide.Register(State,false,self)
        self.GuardianArrowState = 0
        self.bGuardianChaseWarning = self.bGuardianChaseWarning == true
    else
        if self.InputActionTriggerEvent and EInputActionType then
            self.InputActionTriggerEvent:Add(self.OnRopeAction,self)
        end
        self.OnPlayerHitFireBtnDelegate:Add(self.BeginDigHold, self)
        self.OnReleaseFireBtn:Add(self.EndDigHold, self)
        GuardianArrow.Apply(self, self.GuardianArrowState)
        local arrowChanged = Delegate.New()
        arrowChanged:Add(GuardianArrow.Apply, self)
        self.GuardianArrowChanged = arrowChanged
        NewGuide.Apply(self)
        self.NewPlayerGuideChanged = Delegate.New()
        self.NewPlayerGuideChanged:Add(NewGuide.Apply,self)
    end
    UGCTimerUtility.CreateLuaTimer(3,
        function ()
        if UGCGameSystem.IsEnableGM(self) then
            -- 注册GM指令
            self:RegisterDefaultGMCommands()
        end
    end, false)
end

function UGCPlayerController:HandlePawnDefeat(VictimKey)
    if not UGCGameSystem.IsServer() then return end
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(self)
    if not Key or Key <= 0 or tonumber(VictimKey) ~= Key then return end
    -- PawnState.Dead 和 PawnDefeat 可能先后到达，直到本人重生才允许再次结算。
    if self.bDeathRespawnPending then return end
    self.bDeathRespawnPending = true

    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    -- 先安排复活，避免旧角色已失效或清理失败时玩家一直停在死亡状态。
    ugcprint("[UGCPlayerController] 角色死亡，申请 1 秒后复活 PlayerKey=" .. tostring(Key))
    UGCPlayerPawnSystem.RespawnPlayer(Key, 1, false, 0.01)
    if UE.IsValid(Pawn) then Pawn:CleanupOnDeath() end
    if UE.IsValid(self.YXOriginalTreasureComponent) then
        self.YXOriginalTreasureComponent:DropOriginalTreasureOnDeath(Pawn)
    end
    if UE.IsValid(self.YXRunningMachineComponent) then
        self.YXRunningMachineComponent:OnOwnerPawnDead(Pawn)
    end
end

function UGCPlayerController:ReceiveTick(DeltaTime)
    UGCPlayerController.SuperClass.ReceiveTick(self, DeltaTime)
    if not self.CoffinVisuals or UGCGameSystem.IsServer() then return end
    for Actor, Update in pairs(self.CoffinVisuals) do
        if not UE.IsValid(Actor) or not Update(Actor, DeltaTime) then
            self.CoffinVisuals[Actor] = nil
        end
    end
    if not next(self.CoffinVisuals) then self.CoffinVisuals = nil end
end

---客户端。只在开棺抛物线及独立棺盖动画期间订阅本地控制器的帧更新。
function UGCPlayerController:SetCoffinVisual(Actor, Update)
    if UGCGameSystem.IsServer() then return end
    if Update then self.CoffinVisuals = self.CoffinVisuals or {} end
    if self.CoffinVisuals then self.CoffinVisuals[Actor] = Update end
end

function UGCPlayerController:Server_OnUGCCommodityPlayerDataReady()
    if not UGCGameSystem.IsServer() then return end
    Commerce.ObjectsReady(self)
end

function UGCPlayerController:ReceiveEndPlay()
    self.CoffinVisuals = nil
    Commerce.Detach(self)
    if UGCGameSystem.IsServer() then
        GuideCompletion.ReleasePrivate(self)
        UGCGenericMessageSystem.UnListenMessage(self, UGCGenericMessageSystem.Messages.UGC.PlayerPawn.PawnDefeat)
        UGCGenericMessageSystem.UnListenMessage(self, UGCGenericMessageSystem.Messages.UGC.PlayerPawn.PawnRespawn)
        UGCGenericMessageSystem.UnListenMessage(self, UGCGenericMessageSystem.Messages.UGC.GamePart.GamePartLoadedForPlayer)
    end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    local climbing = UE.IsValid(pawn) and pawn.YXRopeClimbingComponent
    if UE.IsValid(climbing) then climbing:ResetClimbing(self) end
    if not UGCGameSystem.IsServer() then
        if self.InputActionTriggerEvent and EInputActionType then
            self.InputActionTriggerEvent:Remove(self.OnRopeAction,self)
        end
        self.OnPlayerHitFireBtnDelegate:Remove(self.BeginDigHold, self)
        self.OnReleaseFireBtn:Remove(self.EndDigHold, self)
        self:EndDigHold()
        if self.GuardianArrowChanged then self.GuardianArrowChanged:Remove(GuardianArrow.Apply, self) end
        self.GuardianArrowChanged = nil
        GuardianArrow.Clear(self)
        -- 旧控制器的会话可能仍在暂停中，不能通过新控制器查找并清理它。
        GuideSession.Stop(self)
        self.WorldGuideCompletedChanged = nil
        self.TrapHoldChanged = nil
        NewGuide.ClearRetry(self)
        if self.NewPlayerGuideChanged then self.NewPlayerGuideChanged:Remove(NewGuide.Apply,self) end
        self.NewPlayerGuideChanged = nil
    end
    self.GuardianArrowPawn, self.GuardianArrowAreas = nil, nil
    self.GuardianChasers, self.GuardianChaseWarningChanged = nil, nil
    self.CoffinBatchChanged = nil
    self.PassageHintChanged = nil
    UGCPlayerController.SuperClass.ReceiveEndPlay(self)
end

function UGCPlayerController:GetReplicatedProperties()
    return "GuardianArrowState", "bGuardianChaseWarning", "NewPlayerGuideState", "WorldGuidePrivateCompleted",
        "OriginalTreasureBag", "HeldOriginalTreasureSlot", "HeldBagTreasure", "TreasureAtlas", "QuickBarSnapshot", "PassageHint", "CoffinCollectBatch"
end

function UGCPlayerController:GetCoffinBatchChanged()
    if UGCGameSystem.IsServer() then return end
    if not self.CoffinBatchChanged then self.CoffinBatchChanged = Delegate.New() end
    return self.CoffinBatchChanged
end

function UGCPlayerController:OnRep_CoffinCollectBatch()
    if UGCGameSystem.IsServer() then return end
    self:GetCoffinBatchChanged():Broadcast(self.CoffinCollectBatch)
end

function UGCPlayerController:GetPassageHintChanged()
    if not self.PassageHintChanged then self.PassageHintChanged = Delegate.New() end
    return self.PassageHintChanged
end

function UGCPlayerController:OnRep_PassageHint()
    if UGCGameSystem.IsServer() then return end
    self:GetPassageHintChanged():Broadcast()
end

function UGCPlayerController:GetQuickBarChanged()
    if UGCGameSystem.IsServer() then return end
    if not self.QuickBarChanged then self.QuickBarChanged = Delegate.New() end
    return self.QuickBarChanged
end

function UGCPlayerController:OnRep_QuickBarSnapshot()
    if UGCGameSystem.IsServer() then return end
    self:GetQuickBarChanged():Broadcast(self.QuickBarSnapshot)
end

-- C2S 仅操作本人的快捷栏，由服务端组件校验引用和存档。
function UGCPlayerController:RPC_QuickBar(Action, Serial, Payload)
    if not UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.YXQuickBarComponent) then self.YXQuickBarComponent:HandleRequest(Action, Serial, Payload) end
end

--- 获取图鉴变更通知。
--- 执行端：仅客户端
---@return table|nil 图鉴变更委托
function UGCPlayerController:GetTreasureAtlasChanged()
    if UGCGameSystem.IsServer() then return end
    if not self.TreasureAtlasChanged then self.TreasureAtlasChanged = Delegate.New() end
    return self.TreasureAtlasChanged
end

--- 广播图鉴同步结果。
--- 执行端：仅客户端
function UGCPlayerController:OnRep_TreasureAtlas()
    if UGCGameSystem.IsServer() then return end
    self:GetTreasureAtlasChanged():Broadcast(self.TreasureAtlas)
end

--- 获取手持成品变更通知。
--- 执行端：仅客户端
---@return table|nil 手持状态变更委托
function UGCPlayerController:GetHeldBagTreasureChanged()
    if UGCGameSystem.IsServer() then return end
    if not self.HeldBagTreasureChanged then self.HeldBagTreasureChanged = Delegate.New() end
    return self.HeldBagTreasureChanged
end

--- 通知界面刷新手持成品。
--- 执行端：仅客户端
function UGCPlayerController:OnRep_HeldBagTreasure()
    if UGCGameSystem.IsServer() then return end
    self:GetHeldBagTreasureChanged():Broadcast(self.HeldBagTreasure)
end

--- 通知界面刷新手持原始宝物槽位。
--- 执行端：仅客户端
function UGCPlayerController:OnRep_HeldOriginalTreasureSlot()
    if UGCGameSystem.IsServer() then return end
    self:GetOriginalTreasureBagChanged():Broadcast(self.OriginalTreasureBag)
end

--- 获取原始宝物背包变更通知。
--- 执行端：仅客户端
---@return table|nil 背包变更委托
function UGCPlayerController:GetOriginalTreasureBagChanged()
    if UGCGameSystem.IsServer() then return end
    if not self.OriginalTreasureBagChanged then self.OriginalTreasureBagChanged = Delegate.New() end
    return self.OriginalTreasureBagChanged
end

--- 广播原始宝物背包更新。
--- 执行端：仅客户端
function UGCPlayerController:OnRep_OriginalTreasureBag()
    if UGCGameSystem.IsServer() then return end
    self:GetOriginalTreasureBagChanged():Broadcast(self.OriginalTreasureBag)
end

-- 私有路线只唤醒所属控制器上的会话，公有路线使用 GameState 的委托。
function UGCPlayerController:OnRep_WorldGuidePrivateCompleted()
    if UGCGameSystem.IsServer() then return end
    if self.WorldGuideCompletedChanged then self.WorldGuideCompletedChanged:Broadcast(self.WorldGuidePrivateCompleted) end
end

function UGCPlayerController:OnRep_NewPlayerGuideState()
    if UGCGameSystem.IsServer() then return end
    if self.NewPlayerGuideChanged then self.NewPlayerGuideChanged:Broadcast() end
end

function UGCPlayerController:SetGuardianChaseTarget(guardian, bChasing)
    if not UGCGameSystem.IsServer() then return end
    local chasers = self.GuardianChasers
    if bChasing then
        if not chasers then
            chasers = {}
            self.GuardianChasers = chasers
        end
        chasers[guardian] = true
    elseif chasers then
        chasers[guardian] = nil
    end
    self.bGuardianChaseWarning = chasers ~= nil and next(chasers) ~= nil
end

function UGCPlayerController:GetGuardianChaseWarningChanged()
    if not self.GuardianChaseWarningChanged then self.GuardianChaseWarningChanged = Delegate.New() end
    return self.GuardianChaseWarningChanged
end

function UGCPlayerController:OnRep_bGuardianChaseWarning()
    if UGCGameSystem.IsServer() then return end
    self:GetGuardianChaseWarningChanged():Broadcast(self.bGuardianChaseWarning == true)
end

function UGCPlayerController:OnRep_GuardianArrowState()
    if UGCGameSystem.IsServer() then return end
    if self.GuardianArrowChanged then self.GuardianArrowChanged:Broadcast(self.GuardianArrowState) end
end

-- 仅供本控制器在服务端读取宝物实际持有状态。
--- 判断是否抱着门卫看守的宝物。
---@return boolean 是否抱着门卫看守的宝物
function UGCPlayerController:IsHoldingGuardianTreasure()
    if not UGCGameSystem.IsServer() then return false end
    local originalTreasureComponent = self.YXOriginalTreasureComponent
    return UE.IsValid(originalTreasureComponent) and originalTreasureComponent:FindMyHeldOriginalTreasure() ~= nil
end

function UGCPlayerController:EnterGuardianArrowArea(area, pawn, guardian)
    if not UGCGameSystem.IsServer() then return false end
    if self:IsGameplayPawnDead(pawn) or self:IsGameplayPawnDead(guardian) then return false end
    if self.GuardianArrowPawn ~= pawn or not self.GuardianArrowAreas then
        self.GuardianArrowPawn, self.GuardianArrowAreas = pawn, {}
    end
    if self.GuardianArrowAreas[area] ~= guardian then
        self.GuardianArrowAreas[area] = guardian
        self:PublishGuardianArrowTargets()
    end
    return true
end

function UGCPlayerController:LeaveGuardianArrowArea(area, pawn)
    if not UGCGameSystem.IsServer() then return end
    local areas = self.GuardianArrowAreas
    if self.GuardianArrowPawn ~= pawn or not areas or not areas[area] then return end
    areas[area] = nil
    self:PublishGuardianArrowTargets()
end

-- 仅供本控制器汇总仍在重叠的区域，多个区域指向同一个守卫时只显示一次。
function UGCPlayerController:PublishGuardianArrowTargets()
    if not UGCGameSystem.IsServer() then return end
    local targets, seen = {}, {}
    for area, guardian in pairs(self.GuardianArrowAreas) do
        if UE.IsValid(area) and not seen[guardian] and not self:IsGameplayPawnDead(guardian) then
            seen[guardian] = true
            targets[#targets + 1] = guardian
        end
    end
    if #targets == 0 then
        self.GuardianArrowState, self.GuardianArrowPawn, self.GuardianArrowAreas = 0, nil, nil
        return
    end

    local state, pawn = self.GuardianArrowState, self.GuardianArrowPawn
    local bSameTargets = type(state) == "table" and state.pawn == pawn and #state.targets == #targets
    if bSameTargets then
        for _, guardian in ipairs(state.targets) do
            if not seen[guardian] then
                bSameTargets = false
                break
            end
        end
    end
    if bSameTargets then return end

    self.GuardianArrowSerial = (self.GuardianArrowSerial or 0) + 1
    self.GuardianArrowState = {
        serial = self.GuardianArrowSerial,
        pawn = pawn,
        targets = targets,
        bHoldingTreasure = self:IsHoldingGuardianTreasure(),
    }
end

-- 服务端宝物持有者变化后，按实际持有状态更新区域提示。
function UGCPlayerController:RefreshGuardianArrowOwnership()
    if not UGCGameSystem.IsServer() then return end
    local state = self.GuardianArrowState
    if type(state) ~= "table" or not UE.IsValid(state.pawn)
        or state.pawn ~= UGCGameSystem.GetPlayerPawnByPlayerController(self) then return end
    local bHoldingTreasure = self:IsHoldingGuardianTreasure()
    if state.bHoldingTreasure == bHoldingTreasure then return end
    self.GuardianArrowState = {
        serial = state.serial,
        pawn = state.pawn,
        targets = state.targets,
        bHoldingTreasure = bHoldingTreasure,
    }
end

-- C2S 只请求回收。所有权、可用状态和距离由服务端重新确定。
function UGCPlayerController:RPC_RecoverTrap(trap)
    if not UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.YXTrapComponent) and UE.IsValid(trap) then self.YXTrapComponent:StartAction(trap) end
end

-- C2S 手部采样仅作为候选位置。
function UGCPlayerController:RPC_TrapHand(serial,x,y,z)
    if not UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.YXTrapComponent) then self.YXTrapComponent:AcceptHand(serial,x,y,z) end
end

-- S2C 只播放动作，动画回调不决定扣除或返还。
function UGCPlayerController:RPC_TrapGesture(pawn,pose,bRecover,serial,stamp,delay)
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.YXTrapComponent) then
        self.YXTrapComponent:PlayGesture(pawn,pose,bRecover,serial,stamp,delay)
    end
end

-- 服务端以当前角色的陷阱为准，客户端只认当前受控角色收到的锁。
function UGCPlayerController:IsTrapped()
    if UGCGameSystem.IsServer() then
        local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
        return UE.IsValid(Pawn) and Pawn.TrapHolder ~= nil
    end
    return UE.IsValid(self.LocalTrapPawn) and self.LocalTrapPawn == UGCGameSystem.GetLocalPlayerPawn()
end

function UGCPlayerController:GetTrapHoldChanged()
    if UGCGameSystem.IsServer() then return end
    if not self.TrapHoldChanged then self.TrapHoldChanged = Delegate.New() end
    return self.TrapHoldChanged
end

-- S2C 只解开本次受困角色持有的输入锁。
function UGCPlayerController:RPC_TrapHold(pawn,bLock,x,y,z)
    if UGCGameSystem.IsServer() then return end
    local game=UGCGameSystem.GetGameState()
    if not UE.IsValid(game) or not UE.IsValid(game.YX_RPCComponent) then return end
    if bLock then
        if not UE.IsValid(pawn) or pawn~=UGCGameSystem.GetLocalPlayerPawn() then return end
        self.LocalTrapPawn=pawn
        game.YX_RPCComponent:S2C_SetControlLock(true,"Trap")
        pawn:K2_SetActorLocation(Vector.New(x,y,z),false,nil,true)
    elseif pawn==self.LocalTrapPawn or not UE.IsValid(self.LocalTrapPawn) then
        self.LocalTrapPawn=nil
        game.YX_RPCComponent:S2C_SetControlLock(false,"Trap")
    else
        return
    end
    if self.TrapHoldChanged then self.TrapHoldChanged:Broadcast() end
end

function UGCPlayerController:GetAvailableServerRPCs()
    return "RPC_QuickBar", "RPC_RecoverTrap", "RPC_TrapHand", "GM_Function", "RPC_RequestSdfHistory", "RPC_SetStrengthTraining", "C2S_CarryOriginalTreasure",
        "C2S_RequestTreasurePage", "C2S_DisplayBestTreasures", "C2S_CarryTreasure", "C2S_SellTreasure", "C2S_ConfirmMutation", "C2S_StowMutationStone",
        "C2S_UpgradeRunningMachine", "C2S_UpgradeTerritory", "C2S_InteractCoffin", "C2S_CollectCoffin"
end

-- 确认按钮传入打开界面时看到的等级和报价，避免重复点击连续扣费。
function UGCPlayerController:RequestTerritoryUpgrade(ShownLevel, ShownCost)
    if UGCGameSystem.IsServer() then return end
    UnrealNetwork.CallUnrealRPC(self, self, "C2S_UpgradeTerritory", ShownLevel, ShownCost)
end

function UGCPlayerController:C2S_UpgradeTerritory(ShownLevel, ShownCost)
    if not UGCGameSystem.IsServer() then return end
    self:HandleTerritoryUpgrade(ShownLevel, ShownCost, false)
end

-- 仅服务端 GM 可跳过距离检查，RPC 不接收该标志。
function UGCPlayerController:HandleTerritoryUpgrade(ShownLevel, ShownCost, bGM)
    if not UGCGameSystem.IsServer() then return end
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(self)
    local Now = UGCGameSystem.GetTimeSeconds(self)
    if not Now or Now < (self.NextTerritoryUpgradeTime or 0) then
        ugcprint("[UGCPlayerController] 拒绝领地升级，请求过快 PlayerKey=" .. tostring(Key))
        return
    end
    self.NextTerritoryUpgradeTime = Now + 0.3
    local State = UGCGameSystem.GetPlayerStateByPlayerController(self)
    local Component = self.YXTerritoryComponent
    local Territory = UE.IsValid(Component) and Component:GetMyTerritory()
    local Message
    if not Key or Key <= 0 or not UE.IsValid(State) or UGCGameSystem.GetPlayerKeyByPlayerState(State) ~= Key
        or not UE.IsValid(Territory) or not Territory:IsOwnedByKey(Key) then
        Message = "拒绝升级，尚未绑定自己的领地"
    elseif not bGM and not Territory:IsUpgradeInRange(UGCGameSystem.GetPlayerPawnByPlayerController(self)) then
        Message = "请靠近自己的领地立牌再升级"
    elseif type(ShownLevel) ~= "number" or ShownLevel ~= State.TerritoryLevel
        or type(ShownCost) ~= "string" or #ShownCost > 48 then
        Message = "拒绝升级，领地等级或报价无效"
    else
        Message = State:TryUpgradeTerritory(Territory, ShownLevel, ShownCost)
    end
    ugcprint("[UGCPlayerController] 领地升级 PlayerKey=" .. tostring(Key) .. " " .. Message)
    if UE.IsValid(self.YXWidgetMangerComponent) then
        self.YXWidgetMangerComponent:ShowTipsUI_Server(Message)
    end
end

-- 客户端报价仅用于拒绝过期点击，扣款和升级均使用服务端配置。
function UGCPlayerController:C2S_UpgradeRunningMachine(ShownLevel, ShownCost)
    if not UGCGameSystem.IsServer() then return end
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(self)
    local State = UGCGameSystem.GetPlayerStateByPlayerController(self)
    local Territory = self.YXTerritoryComponent
    local Machine = UE.IsValid(Territory) and Territory:GetOwnedRunningMachine() or nil
    local Training = self.YXRunningMachineComponent
    local Now = UE.IsValid(Training) and Training:GetServerTimeSeconds() or nil
    if not Now or Now < (self.NextMachineUpgradeTime or 0) then
        ugcprint("[UGCPlayerController] 拒绝跑步机升级，计时未就绪或点击过快 PlayerKey=" .. tostring(Key))
        return
    end
    self.NextMachineUpgradeTime = Now + 0.3
    local Message
    if not Key or Key <= 0 or not UE.IsValid(State) or not State.bArchiveInited
        or UGCGameSystem.GetPlayerKeyByPlayerState(State) ~= Key
        or not UE.IsValid(Machine) or Machine.MachineOwnerKey ~= Key
        or type(State.RunningMachineLevel) ~= "number" then
        Message = "自己的跑步机尚未就绪"
    elseif not Machine:IsUpgradeInRange(UGCGameSystem.GetPlayerPawnByPlayerController(self)) then
        Message = "请靠近自己的跑步机立牌再升级"
    else
        Message = State:TryUpgradeRunningMachine(ShownLevel, ShownCost)
    end
    ugcprint("[UGCPlayerController] 跑步机升级 PlayerKey=" .. tostring(Key) .. " " .. Message)
    if UE.IsValid(self.YXWidgetMangerComponent) then
        self.YXWidgetMangerComponent:ShowTipsUI_Server(Message)
    end
end

--- 背包界面和服务端共用。跑步时限制取出和换抱，仍可收回。
function UGCPlayerController:GetTreasureCarryBlockReason(State, bReturn)
    if not bReturn and UE.IsValid(State) and State.bRunningMachine then
        return "请先离开跑步机再抱起宝物"
    end
end

-- 客户端只指定选择，实际生成数据以所属 PlayerState 的存档为准。
--- 校验并处理原始宝物取放请求。
--- 执行端：仅服务端
---@param Position number 宝物背包槽位序号
---@param TypeID number 宝物类型编号
---@param Scale number 宝物尺寸倍率
---@param bReturn boolean 是否收回手持宝物
function UGCPlayerController:C2S_CarryOriginalTreasure(Position, TypeID, Scale, bReturn)
    if not UGCGameSystem.IsServer() or self:IsTrapped() then return end
    local State = UGCGameSystem.GetPlayerStateByPlayerController(self)
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(self)
    local OriginalTreasures = self.YXOriginalTreasureComponent
    if not UE.IsValid(State) or not State.bArchiveInited or not UE.IsValid(OriginalTreasures)
        or not Key or Key <= 0 or UGCGameSystem.GetPlayerKeyByPlayerState(State) ~= Key
        or type(Position) ~= "number" or Position < 1 or Position % 1 ~= 0
        or type(bReturn) ~= "boolean" or not OriginalTreasures:PassActionInterval(bReturn) then
        ugcprint("[UGCPlayerController] 拒绝背包操作，身份、格子或频率异常 PlayerKey=" .. tostring(Key))
        return
    end
    local Entry = State.OriginalTreasureBag and State.OriginalTreasureBag[Position]
    if not Entry or Entry.TypeID ~= TypeID or type(Scale) ~= "number"
        or not (math.abs(Entry.Scale - Scale) < 0.0001) then
        ugcprint("[UGCPlayerController] 背包格子数据不匹配 PlayerKey=" .. Key .. " Slot=" .. Position)
        return
    end
    local Reason = self:GetTreasureCarryBlockReason(State, bReturn)
        or OriginalTreasures:CarryBagTreasure(self, Position, Entry, bReturn)
    if Reason then
        ugcprint("[UGCPlayerController] 拒绝背包操作 PlayerKey=" .. Key .. " 原因=" .. Reason)
        if UE.IsValid(self.YXWidgetMangerComponent) then self.YXWidgetMangerComponent:ShowTipsUI_Server(Reason) end
    end
end

-- 成品只在打开「宝物」页签时按页读取，不把完整背包加入初始属性同步。
local TreasurePageSize = 20

--- 定位当前玩家的宝物背包。
--- 执行端：仅服务端
---@return UGCPlayerState_C|nil 玩家状态
---@return number|nil 玩家标识
function UGCPlayerController:GetTreasureBagState()
    if not UGCGameSystem.IsServer() then return end
    local State = UGCGameSystem.GetPlayerStateByPlayerController(self)
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(self)
    if UE.IsValid(State) and State.bArchiveInited and State.TreasureBag and Key and Key > 0
        and UGCGameSystem.GetPlayerKeyByPlayerState(State) == Key and UE.IsValid(self.YX_TreasureComponent) then
        return State, Key
    end
end

function UGCPlayerController:C2S_DisplayBestTreasures()
    if not UGCGameSystem.IsServer() then return end
    local State, Key = self:GetTreasureBagState()
    local Originals = self.YXOriginalTreasureComponent
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not State or self:IsTrapped() or not UE.IsValid(Pawn) or not Pawn:IsAlive()
        or UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn) ~= Key
        or not UE.IsValid(Originals) or not Originals:PassActionInterval() then
        ugcprint("[UGCPlayerController] 拒绝一键展示，身份、状态或频率异常 PlayerKey=" .. tostring(Key))
        return
    end
    local Message, Count
    if UE.IsValid(Originals.ActiveShowcaseOriginalTreasure) then
        Message = "请先完成鉴定演出"
    else
        Message, Count = self.YX_TreasureComponent:DisplayBestTreasures(State, Key, Pawn)
    end
    if Count then
        UnrealNetwork.CallUnrealRPC(self, self, "S2C_RefreshDisplayBag")
    end
    if UE.IsValid(self.YXWidgetMangerComponent) then self.YXWidgetMangerComponent:ShowTipsUI_Server(Message) end
end

function UGCPlayerController:S2C_RefreshDisplayBag()
    if UGCGameSystem.IsServer() then return end
    local View = self.TreasureBagView
    if UE.IsValid(View) and not View.bOriginalTreasureTab then View:ShowTreasure(true) end
end

--- 向玩家反馈变异操作结果。
--- 执行端：仅服务端
---@param Message string 反馈给玩家的提示文字
function UGCPlayerController:ReportMutation(Message)
    if not UGCGameSystem.IsServer() then return end
    ugcprint("[UGCPlayerController] 变异 PlayerKey=" .. tostring(UGCGameSystem.GetPlayerKeyByPlayerController(self))
        .. " " .. Message)
    if UE.IsValid(self.YXWidgetMangerComponent) then self.YXWidgetMangerComponent:ShowTipsUI_Server(Message) end
end

-- 换石或发起一次有效尝试时更新序号，防止重复请求扣石，保留手持模型。
--- 更新手持变异石的操作序号。
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn_C 目标玩家角色
function UGCPlayerController:AdvanceMutationSerial(Pawn)
    if not UGCGameSystem.IsServer() then return end
    self.MutationSerial = (self.MutationSerial or 0) % 2147483647 + 1
    Pawn.HeldMutationSerial = self.MutationSerial
end

--- 校验并手持指定变异石。
--- 执行端：仅服务端
---@param ItemID number 变异石物品编号
function UGCPlayerController:UseMutationStone(ItemID)
    if not UGCGameSystem.IsServer() then return end
    local Index = GameData.GetMutationIndex()
    local Row = Index and Index.ByItem[ItemID]
    local State = self:GetTreasureBagState()
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not Row or not State or not UE.IsValid(Pawn) or not Pawn:CanHoldMutationStone(State)
        or not UGCBackpackSystemV2.CheckInitPersistCompleted(self)
        or (UGCBackpackSystemV2.GetItemCountV2(self, ItemID) or 0) < 1 then
        return self:ReportMutation("当前无法手持变异石，请检查背包和手持状态")
    end
    if Pawn.HeldMutationRow == Row then
        Pawn:StowMutationStone()
        return
    end
    if UE.IsValid(UGCWeaponManagerSystem.GetCurrentWeapon(Pawn)) then
        self:InterruptShovelSwing(Pawn)
        UGCWeaponManagerSystem.SwitchWeaponBySlot(Pawn, ESurviveWeaponPropSlot.SWPS_None, false)
    end
    Pawn.MutationHolsterUntil = UGCGameSystem.GetTimeSeconds(Pawn) + MutationHolsterGraceTime
    Pawn.HeldMutationRow = Row
    self:AdvanceMutationSerial(Pawn)
    self:ReportMutation(string.format("已手持%s变异石，靠近已开始鉴定的宝物，在点击完成鉴定前可变异。成功率%.0f%%，成败均消耗一枚", Row.MutationName, Row.Probability * 100))
end

--- 验证序号并收回变异石。
--- 执行端：仅服务端
---@param Serial number 手持变异石操作序号
function UGCPlayerController:C2S_StowMutationStone(Serial)
    if not UGCGameSystem.IsServer() then return end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not UE.IsValid(Pawn) or not Pawn.HeldMutationRow or Serial ~= Pawn.HeldMutationSerial then
        return self:ReportMutation("收回失败，手持变异石已变化")
    end
    Pawn:StowMutationStone()
end

---服务端。一键收集单独限频，允许开棺后立即领取。
function UGCPlayerController:C2S_CollectCoffin(Batch)
    if not UGCGameSystem.IsServer() then return end
    local State, Key = self:GetTreasureBagState()
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    local Component = self.YXOriginalTreasureComponent
    local Now = UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())
    if not State or type(Batch) ~= "number" or Batch <= 0 or Batch % 1 ~= 0 or Batch ~= self.CoffinCollectBatch
        or not UE.IsValid(Pawn) or UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn) ~= Key
        or self:IsGameplayPawnDead(Pawn) or Pawn:IsActionRestricted() or self:IsTrapped()
        or not UE.IsValid(Component) or UE.IsValid(Component.ActiveShowcaseOriginalTreasure)
        or (Now and self.NextCoffinCollectTime and Now < self.NextCoffinCollectTime) then
        ugcprint("[UGCPlayerController] 拒绝一键收集 Key=" .. tostring(Key) .. " Batch=" .. tostring(Batch))
        return
    end
    if Now then self.NextCoffinCollectTime = Now + 0.2 end
    if not State:CollectLatestCoffin(Batch) then
        ugcprint("[UGCPlayerController] 一键收集未完成 Key=" .. tostring(Key) .. " Batch=" .. Batch)
        return
    end
end

---服务端。仅接受控制器所属角色的请求，开棺还需验证鉴定者。
function UGCPlayerController:C2S_InteractCoffin(Target, bOpen)
    if not UGCGameSystem.IsServer() then return end
    local State, Key = self:GetTreasureBagState()
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    local Component = self.YXOriginalTreasureComponent
    if not State or not UE.IsValid(Pawn) or self:IsGameplayPawnDead(Pawn) or Pawn:IsActionRestricted()
        or UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn) ~= Key or self:IsTrapped()
        or type(bOpen) ~= "boolean" or not UE.IsValid(Component)
        or UE.IsValid(Component.ActiveShowcaseOriginalTreasure) or not Component:PassActionInterval() then
        ugcprint("[UGCPlayerController] 拒绝棺材交互，角色状态或频率异常 Key=" .. tostring(Key))
        return
    end
    if bOpen then
        local Coffin = Component:FindNearestHatchedOriginalTreasure()
        if not Coffin or Coffin ~= Target or not Coffin.bIsCoffin or Coffin.IncubateOwnerKey ~= Key
            or not Coffin:CompleteAuthentication() then
            ugcprint("[UGCPlayerController] 拒绝开棺，目标变化或条件不符 Key=" .. tostring(Key))
        end
        return
    end
    local Drop = Component:GetOriginalTreasureTargets("Drop", Target).Drop
    if not Drop or Drop ~= Target or not UE.IsValid(Drop.DropSource)
        or not Drop.DropSource:ClaimCoffinDrop(Drop, State) then
        ugcprint("[UGCPlayerController] 拒绝拾取掉落物，目标已变或不可领取 Key=" .. tostring(Key))
    end
end

--- 校验手持状态和目标后执行变异。
--- 执行端：仅服务端
---@param Serial number 手持变异石操作序号
---@param Target BP_OriginalTreasure_Base_C 待变异的原始宝物
function UGCPlayerController:C2S_ConfirmMutation(Serial, Target)
    if not UGCGameSystem.IsServer() then return end
    local State = self:GetTreasureBagState()
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    local Component = self.YXOriginalTreasureComponent
    if not State or not UE.IsValid(Pawn) or not Pawn.HeldMutationRow or Serial ~= Pawn.HeldMutationSerial
        or not Pawn:CanHoldMutationStone(State) or not UE.IsValid(Component) then
        return self:ReportMutation("变异请求已失效，请检查手持状态")
    end
    local Nearby = Component:GetOriginalTreasureTargets("Mutate")
    if not Nearby.Mutate or Nearby.Mutate ~= Target or Nearby.Active
        or not State:IsMutationAppraisalActive(Nearby.Mutate.AppraisalEntry) then
        return self:ReportMutation("请靠近自己鉴定中或待完成鉴定的宝物，未消耗变异石")
    end
    local Row = Pawn.HeldMutationRow
    local Item = Nearby.Mutate.AppraisalEntry
    local Mask, Reason = GameData.NextMutationMask(Item.MutationMask or 0, Row)
    if not Mask then return self:ReportMutation(Reason) end
    self:AdvanceMutationSerial(Pawn)
    local Message = State:ApplyTreasureMutation(self, Item, Row, false)
    if UE.IsValid(Pawn) and Pawn.HeldMutationRow == Row and UGCBackpackSystemV2.GetItemCountV2(self, Row.ItemID) == 0 then
        Pawn:StowMutationStone()
    end
    self:ReportMutation(Message)
end

--- 对手持成品执行 GM 变异。
--- 执行端：仅服务端
---@param Row table 对应的数据表配置行
function UGCPlayerController:MutateHeldTreasureGM(Row)
    if not UGCGameSystem.IsServer() then return end
    local State, Key = self:GetTreasureBagState()
    local Slot = self.HeldBagTreasure and self.HeldBagTreasure.Slot
    local Item = State and Slot and State.TreasureBag[Slot]
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not Item or self:IsTrapped() or not UE.IsValid(Pawn) or not Pawn:IsAlive() then
        return self:ReportMutation("请先抱起自己已鉴定的宝物")
    end
    local bAvailable, bHeld = self.YX_TreasureComponent:GetBagItemStatus(Item, Key)
    local Actor = Item.Actor
    if not bAvailable or not bHeld or not UE.IsValid(Actor) or self.HeldBagTreasureActor ~= Actor
        or Actor.ArchiveState ~= State or Actor.CarryPawn ~= Pawn then
        return self:ReportMutation("请先抱起自己已鉴定的宝物")
    end
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    local Config = Index and Index.ByType[Item.TypeID]
    if not Config then return self:ReportMutation("宝物配置缺失") end
    local Message, bSuccess = State:ApplyTreasureMutation(self, Item, Row, true)
    if bSuccess then
        local Rate = GameData.TreasureIncome(Config, Item.Scale, Item.TraitMask, Item.MutationMask)
        if bHeld and UE.IsValid(Actor) then
            Actor.CoinsPerSecond = Rate
            Actor:SetTreasureAppearance(Item.TypeID, Item.Hidden, Item.TraitMask, Item.MutationMask)
            Actor:BindHeldBagTreasure(Key)
        end
        Message = Message .. "，当前每秒收益 " .. GameData.FormatTreasureIncome(Rate)
    end
    self:ReportMutation(Message)
end

--- 校验背包记录并出售指定宝物。
--- 执行端：仅服务端
---@param Request number 客户端请求序号
---@param bOriginal boolean 是否为原始宝物
---@param Slot number 宝物背包槽位序号
---@param TypeID number 宝物类型编号
---@param Scale number 宝物尺寸倍率
---@param Variant number 隐藏款标志与天然词条组合编码
---@param MutationMask number 后天变异位掩码
function UGCPlayerController:C2S_SellTreasure(Request, bOriginal, Slot, TypeID, Scale, Variant, MutationMask)
    if not UGCGameSystem.IsServer() then return end
    local State, Key = self:GetTreasureBagState()
    --- 拒绝出售并反馈原因。
    --- 执行端：仅服务端
    ---@param Reason string 操作原因
    local function Reject(Reason)
        ugcprint("[UGCPlayerController] 拒绝出售 PlayerKey=" .. tostring(Key) .. " Slot=" .. tostring(Slot)
            .. " 原因=" .. Reason)
        if UE.IsValid(self.YXWidgetMangerComponent) then self.YXWidgetMangerComponent:ShowTipsUI_Server(Reason) end
    end
    if not State or self:IsTrapped() or type(bOriginal) ~= "boolean"
        or type(Request) ~= "number" or Request % 1 ~= 0 or Request <= (self.LastSaleRequest or 0)
        or Request > 2147483647 or type(Slot) ~= "number" or Slot % 1 ~= 0 or Slot < 1 then
        Reject("当前无法出售")
        return
    end
    self.LastSaleRequest = Request
    local Bag = State.TreasureBag
    if bOriginal then Bag = State.OriginalTreasureBag end
    local Item = Bag and Bag[Slot]
    if not Item or Item.TypeID ~= TypeID or type(Scale) ~= "number"
        or not (math.abs(Item.Scale - Scale) < 0.0001) or (not bOriginal and (GameData.TreasureVariant(Item) ~= Variant
            or (Item.MutationMask or 0) ~= MutationMask)) then
        Reject("背包已变化，请重新选择")
        return
    end
    -- 删除前面的格子会使手持物的格子号失效。
    local Held = bOriginal and (self.HeldOriginalTreasureSlot or 0) or self.HeldBagTreasure.Slot
    if Held >= Slot then
        Reject("请先收回手持物")
        return
    end
    if not bOriginal then
        local bAvailable, bHeld = self.YX_TreasureComponent:GetBagItemStatus(Item, Key)
        if not bAvailable or bHeld then
            Reject("只能出售背包内的宝物")
            return
        end
    end
    local Price = GameData.GetBagSalePrice(Item.TypeID, bOriginal)
    if not Price or not State:SellBagItem(bOriginal, Slot, Price) then
        Reject("出售失败，物品已保留")
        return
    end
    if UE.IsValid(self.YXWidgetMangerComponent) then
        self.YXWidgetMangerComponent:ShowTipsUI_Server("出售成功，获得 " .. GameData.FormatCoins(Price) .. " 金币")
    end
    if not bOriginal then UnrealNetwork.CallUnrealRPC(self, self, "S2C_RefreshTreasureBag") end
end

--- 出售或收到开棺奖励后刷新已打开的成品页。
--- 执行端：仅客户端
function UGCPlayerController:S2C_RefreshTreasureBag()
    if UGCGameSystem.IsServer() then return end
    local View = self.TreasureBagView
    if UE.IsValid(View) and not View.bOriginalTreasureTab then View:ShowTreasure(true) end
end

--- 读取指定起始槽位的宝物分页。
--- 执行端：仅服务端
---@param Request number 客户端请求序号
---@param First number 本页起始槽位
function UGCPlayerController:C2S_RequestTreasurePage(Request, First)
    if not UGCGameSystem.IsServer() then return end
    local State, Key = self:GetTreasureBagState()
    local Items = State and State.TreasureBag
    if not State or type(Request) ~= "number" or Request < 1 or Request > 2147483647 or Request % 1 ~= 0
        or type(First) ~= "number" or First < 1 or First > math.max(1, #Items)
        or (First - 1) % TreasurePageSize ~= 0
        or (First ~= 1 and (Request ~= self.TreasurePageRequest or First ~= self.NextTreasureSlot)) then
        ugcprint("[UGCPlayerController] 拒绝成品背包分页请求，身份或页码异常 First=" .. tostring(First))
        return
    end
    -- 后续页必须接上前一次响应，限制反复请求首页造成的突发流量。
    if First == 1 then
        local Now = UGCGameSystem.GetTimeSeconds(self)
        if Now and Now < (self.TreasurePageWindowEnd or 0) then
            if self.TreasurePageStarts >= 6 then
                ugcprint("[UGCPlayerController] 成品背包请求过于频繁 PlayerKey=" .. tostring(Key))
                return
            end
        else
            self.TreasurePageWindowEnd = (Now or 0) + 1
            self.TreasurePageStarts = 0
        end
        self.TreasurePageStarts = self.TreasurePageStarts + 1
    end
    local Last = math.min(First + TreasurePageSize - 1, #Items)
    local Rows = {}
    for Slot = First, Last do
        local Item = Items[Slot]
        local bAvailable, bHeld = self.YX_TreasureComponent:GetBagItemStatus(Item, Key)
        if bAvailable then
            Rows[#Rows + 1] = string.format("%d,%d,%.17g,%d,%d,%d", Slot, Item.TypeID, Item.Scale, GameData.TreasureVariant(Item), Item.MutationMask or 0, bHeld and 1 or 0)
        end
    end
    self.TreasurePageRequest = Request
    self.NextTreasureSlot = Last < #Items and Last + 1 or 0
    -- 首页带回总占用，避免用当前页的物品数或预创建的控件数计算容量。
    local Used = First == 1 and State:GetTreasureBagUsed() or -1
    UnrealNetwork.CallUnrealRPC(self, self, "S2C_TreasurePage", Request, First, self.NextTreasureSlot, table.concat(Rows, ";"), Used, State.QuickRevision)
end

--- 向客户端界面传递宝物分页。
---@param Request number 客户端请求序号
---@param First number 本页起始槽位
---@param NextSlot number 下一页起始槽位
---@param Rows table 宝物展示条目列表
---@param Used number 成品背包已占用的格数
---@param QuickRevision number 快捷栏数据版本号
function UGCPlayerController:S2C_TreasurePage(Request, First, NextSlot, Rows, Used, QuickRevision)
    if UGCGameSystem.IsServer() then return end
    local View = self.TreasureBagView
    if UE.IsValid(View) then View:ReceiveTreasurePage(Request, First, NextSlot, Rows, Used, QuickRevision) end
end

-- 格子始终取自服务端自己的背包，客户端的描述仅用于拒绝过期选择。
--- 校验并处理成品宝物取放请求。
--- 执行端：仅服务端
---@param Slot number 宝物背包槽位序号
---@param TypeID number 宝物类型编号
---@param Scale number 宝物尺寸倍率
---@param Variant number 隐藏款标志与天然词条组合编码
---@param bReturn boolean 是否收回手持宝物
---@param MutationMask number 后天变异位掩码
function UGCPlayerController:C2S_CarryTreasure(Slot, TypeID, Scale, Variant, bReturn, MutationMask)
    if not UGCGameSystem.IsServer() or self:IsTrapped() then return end
    local State, Key = self:GetTreasureBagState()
    if not State or type(Slot) ~= "number" or Slot < 1 or Slot % 1 ~= 0 or Slot > #State.TreasureBag
        or type(bReturn) ~= "boolean" or not UE.IsValid(self.YXOriginalTreasureComponent)
        or not self.YXOriginalTreasureComponent:PassActionInterval(bReturn) then
        ugcprint("[UGCPlayerController] 拒绝成品背包操作，身份、格子或频率异常 Slot=" .. tostring(Slot))
        return
    end
    local Item = State.TreasureBag[Slot]
    if not Item or Item.TypeID ~= TypeID or GameData.TreasureVariant(Item) ~= Variant
        or (Item.MutationMask or 0) ~= MutationMask or type(Scale) ~= "number"
        or not (math.abs(Item.Scale - Scale) < 0.0001) then
        ugcprint("[UGCPlayerController] 成品背包数据不匹配 PlayerKey=" .. Key .. " Slot=" .. Slot)
        return
    end
    local Reason = self:GetTreasureCarryBlockReason(State, bReturn)
        or self.YX_TreasureComponent:CarryBagTreasure(State, Item, bReturn)
    if Reason then
        ugcprint("[UGCPlayerController] 拒绝成品背包操作 PlayerKey=" .. Key .. " 原因=" .. Reason)
        if UE.IsValid(self.YXWidgetMangerComponent) then self.YXWidgetMangerComponent:ShowTipsUI_Server(Reason) end
    end
end

-- C2S 仅请求开始或停止，训练范围和奖励由当前控制器的服务端组件校验。
function UGCPlayerController:RPC_SetStrengthTraining(bStart)
    if not UGCGameSystem.IsServer() then return end
    local Training = self.YXRunningMachineComponent
    if not UE.IsValid(Training) then return end
    if bStart == true then
        Training:StartStrengthTraining()
    elseif bStart == false then
        Training:StopStrengthTraining()
    end
end

-- C2S 客户端只请求缺失的权威历史，服务端校验地形并限制每玩家的补齐速率。
function UGCPlayerController:RPC_RequestSdfHistory(terrain, first, offset)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(terrain) or not terrain.GetSdfHistoryPage then return end
    local now = UGCGameSystem.GetTimeSeconds(self)
    if now < (self.SdfHistoryResponseAt or 0) then return end
    self.SdfHistoryResponseAt = now + 0.1
    local packet = terrain:GetSdfHistoryPage(first, offset)
    if packet then UnrealNetwork.CallUnrealRPC(self,self,"RPC_ReceiveSdfHistoryPage",terrain,packet) end
end

-- S2C 只把收到的页缓存到指定地形。地形在自己的更新循环内按序回放。
function UGCPlayerController:RPC_ReceiveSdfHistoryPage(terrain, packet)
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(terrain) and terrain.ReceiveSdfHistoryPage then terrain:ReceiveSdfHistoryPage(packet) end
end

-- 按 PawnState.Dead 标签判断死亡，供区域指引和玩家交互复用。
function UGCPlayerController:IsGameplayPawnDead(pawn)
    if not UE.IsValid(pawn) then return true end
    if DeadTag == nil then DeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead") end
    if DeadTag == nil or not UGCGameplayTagSystem.IsValidTag(DeadTag) then return false end
    return UGCPersistEffectSystem.HasDynamicState(pawn,DeadTag)
end

-- 仅供本控制器使用。RPC 始终交给当前实际接管的 Pawn。
function UGCPlayerController:GetRopeComponent()
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    local climbing = UE.IsValid(pawn) and pawn.YXRopeClimbingComponent
    if not UE.IsValid(climbing) or UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn) ~= self then return end
    climbing:BindController(self)
    return climbing
end

-- 序号跨 Pawn 递增，防止重生前的松手请求结束新角色的攀爬。
function UGCPlayerController:NextRopeAttempt()
    if not UGCGameSystem.IsServer() then return end
    self.RopeAttemptCounter = (self.RopeAttemptCounter or 0) + 1
    return self.RopeAttemptCounter
end

function UGCPlayerController:OnRopeAction(action,bIsRelease)
    if UGCGameSystem.IsServer() then return end
    if action ~= EInputActionType.InputAction_Jump or bIsRelease then return end
    local climbing = self:GetRopeComponent()
    if climbing then climbing:OnRopeAction(action,bIsRelease) end
end

-- C2S 由 YX_RPCComponent 校验发送者，组件复核序号和空间条件。
function UGCPlayerController:HandleRopeInput(action,serial,attempt,input,turn)
    if not UGCGameSystem.IsServer() then return end
    local climbing = self:GetRopeComponent()
    if climbing then climbing:HandleRopeInput(action,serial,attempt,input,turn) end
end

-- S2C 仅在调试环境向当前爬绳者显示所选通路，不复制格点数据。
function UGCPlayerController:RPC_ShowPassage(points,size,radius,result)
    if UGCGameSystem.IsServer() or UGCGameSystem.IsDebug() ~= true then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() or type(points) ~= "string" then return end
    local color = UGCObjectUtility.NewStruct("LinearColor")
    color.R, color.G, color.B, color.A = 0, 1, 1, 1
    local previous
    for x,y,z,r in points:gmatch("([%d.-]+),([%d.-]+),([%d.-]+),([%d.]+)") do
        local center = Vector.New(tonumber(x),tonumber(y),tonumber(z))
        UGCDebugSystem.DrawDebugCircle(center,tonumber(r),color,6,Vector.New(1,0,0),Vector.New(0,1,0),false)
        if previous then UGCDebugSystem.DrawDebugLine(previous,center,color,6) end
        previous = center
    end
    UGCDebugSystem.PrintToScreen(string.format("宝物 %.1f cm / 洞口 %.1f cm  %s",size,radius,result),color,6)
end

-- S2C 开始通知只对专服发起攀爬时的 Pawn 生效。
function UGCPlayerController:RPC_BeginSdfRopeRise(serial,attempt,targetZ,terrain,ropeX,ropeY,input,riseSpeed,pawn)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() or attempt <= (self.LastRopeAttempt or 0) then return end
    if not UE.IsValid(pawn) or UGCGameSystem.GetPlayerPawnByPlayerController(self) ~= pawn then return end
    local climbing = self:GetRopeComponent()
    if not climbing then return end
    self.LastRopeAttempt = attempt
    climbing:BeginSdfRopeRise(serial,attempt,targetZ,terrain,ropeX,ropeY,input,riseSpeed)
end

-- S2C 起跳速度由专服计算，组件只接受当前角色尚未结束的爬绳轮次。
function UGCPlayerController:RPC_BeginSdfRopeJump(attempt,vx,vy,vz)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() or self.LastRopeAttempt ~= attempt then return end
    local climbing = self:GetRopeComponent()
    if climbing then climbing:BeginRopeJump(attempt,Vector.New(vx,vy,vz)) end
end

-- S2C 仅当前轮次可开始脱困下落。
function UGCPlayerController:RPC_BeginSdfRopeFall(terrain,attempt)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() then return end
    local climbing = self:GetRopeComponent()
    if climbing then climbing:ApplyFall(terrain,attempt) end
end

-- S2C 应用专服确认的世界位置并恢复移动。
function UGCPlayerController:RPC_EndSdfRopeRise(attempt,x,y,z,bLanded)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() then return end
    -- 结束消息可能先到，即使还没有 Pawn 也要拒绝迟到的同轮开始消息。
    self.LastRopeAttempt = math.max(self.LastRopeAttempt or 0, attempt)
    local climbing = self:GetRopeComponent()
    if climbing then climbing:ApplyRiseEnd(attempt,x,y,z,bLanded) end
end

-- S2C 仅在完成返程的客户端播放音效。
function UGCPlayerController:RPC_PlaySdfRopeReturnSound(soundPath)
    if UGCGameSystem.IsServer() then return end
    local sound = UE.LoadObject(soundPath)
    if UE.IsValid(sound) then UGCSoundManagerSystem.PlaySound2D(sound) end
end

--- 处理玩家离开跑步机。
--- 执行端：双端可用
function UGCPlayerController:OnLeaveRunningMachine()
    self.LeaveRunningMachineDelegate:Broadcast()
end

-- ==================== 背包 V2 初始物品 ====================
-- 背包组件由 GamePart 在玩家进场时动态创建，早于它发物品必然取不到组件
function UGCPlayerController:OnBackpackGamePartLoaded(_, GamePartName, PlayerController)
    if not UGCGameSystem.IsServer() then return end
    ugcprint("[YXBackpack] GamePart 就绪 GamePartName=" .. tostring(GamePartName) .. " PC=" .. tostring(PlayerController))
    if GamePartName ~= "BackpackV2" then return end
    if PlayerController == nil then return end
    if UGCGameSystem.GetPlayerKeyByPlayerController(self) ~= UGCGameSystem.GetPlayerKeyByPlayerController(PlayerController) then return end
    -- GamePart 就绪早于物品存档恢复完成，存档就绪后再发
    if UGCBackpackSystemV2.CheckInitPersistCompleted(self) then
        self:AddStarterBackpackItem()
        return
    end
    ugcprint("[YXBackpack] 物品存档未就绪，等待就绪后发放")
    UGCAsyncUtility.AsyncIfThen(
        function() return UGCBackpackSystemV2.CheckInitPersistCompleted(self) end,
        function() self:AddStarterBackpackItem() end,
        { Watched = self, Interval = 0.1, Timeout = 10 })
end

function UGCPlayerController:YXAddItem(ItemID, Count)
    if not UGCGameSystem.IsServer() then return end
    return UGCBackpackSystemV2.AddItemV2(self, ItemID, Count)
end

function UGCPlayerController:YXRemoveItem(ItemID, Count)
    if not UGCGameSystem.IsServer() then return end
    return UGCBackpackSystemV2.RemoveItemV2(self, ItemID, Count)
end

-- 仅供本模块使用。背包读档后按实物数量补发，重连和重复通知不会多送。
function UGCPlayerController:EnsureDumbbell()
    if not UGCGameSystem.IsServer() then return end
    if not UGCBackpackSystemV2.CheckInitPersistCompleted(self) then return end
    local ItemID = 8310003
    local Count = UGCBackpackSystemV2.GetItemCountV2(self, ItemID)
    if Count ~= 0 then return end
    local Added = UGCBackpackSystemV2.AddItemV2(self, ItemID, 1, 0)
    if Added ~= 1 then
        ugcprint("[OLA] type=error module=TrainingBar side=server event=grant reason=backpack_add_failed")
    end
end

function UGCPlayerController:AddStarterBackpackItem()
    if not UGCGameSystem.IsServer() then return end
    self:EnsureDumbbell()
    if UE.IsValid(self.YXTrapComponent) then self.YXTrapComponent:EnsureInventory() end
    if not self.bStarterItemGranted then
        self.bStarterItemGranted = true
        local Added = UGCBackpackSystemV2.AddItemV2(self, 8310001, 1)
        ugcprint("[YXBackpack] 初始物品发放结果=" .. tostring(Added))
    end
    self.bQuickInventoryReady = true
    if UE.IsValid(self.YXQuickBarComponent) then self.YXQuickBarComponent:RefreshInventory() end
end

--- 通过 GM 指令发放宝物。
--- 执行端：仅服务端
---@param InData table GM 指令参数
---@param bOriginal boolean 是否为原始宝物
function UGCPlayerController:GrantGMTreasure(InData, bOriginal)
    if not UGCGameSystem.IsServer() then return end
    local PC = self
    local Command = bOriginal and "GiveOriginalTreasure" or "GiveTreasure"
    local State, Key = PC:GetTreasureBagState()
    local TypeID = type(InData) == "table" and tonumber(InData[1]) or nil
    local Variant = type(InData) == "table" and InData[2] or nil
    --- 反馈发放结果。
    --- 执行端：仅服务端
    ---@param Message string 反馈给玩家的提示文字
    local function Report(Message)
        ugcprint("[UGCPlayerController] " .. Command .. " PlayerKey=" .. tostring(Key)
            .. " TypeID=" .. tostring(TypeID) .. " Variant=" .. tostring(Variant) .. " " .. Message)
        if UE.IsValid(PC.YXWidgetMangerComponent) then
            PC.YXWidgetMangerComponent:ShowTipsUI_Server(Message)
        end
    end
    if not State then return Report("背包尚未就绪") end
    if not TypeID or TypeID <= 0 or TypeID % 1 ~= 0 or InData[3] ~= nil then
        return Report("用法 " .. Command .. " <TypeID> [Variant]，词条 Key 相加，隐藏款再加 1")
    end
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    local Config = Index and Index.ByType[TypeID]
    if not Config or not GameData.GetTreasureMeshPath(Config, bOriginal) then return Report("宝物未配置 TypeID=" .. TypeID) end
    local Hidden, TraitMask
    if InData[2] ~= nil then
        Hidden, TraitMask = GameData.DecodeTreasureVariant(Variant)
        if Hidden == nil then
            return Report("Variant 无效，请填写最多 " .. tostring(StealXConfig.Treasure.TraitLimit) .. " 个不同词条的 Key 之和，隐藏款再加 1")
        end
        if Hidden == 1 and not GameData.HasHiddenTreasure(Config) then
            return Report("该宝物未配置隐藏款，请使用偶数 Variant")
        end
    end
    if bOriginal and TraitMask == nil then TraitMask = GameData.RollTreasureTraits() end
    local Scale, RandomHidden = GameData.RollTreasureAttributes(Config)
    Hidden = Hidden or RandomHidden
    local Entry = { TypeID = TypeID, Scale = Scale, Hidden = Hidden, TraitMask = TraitMask or 0 }
    Variant = GameData.TreasureVariant(Entry)
    if bOriginal then
        local bAdded, Reason = State:AddOriginalTreasure(Entry)
        if not bAdded then return Report(Reason or "原始宝物写档失败") end
        return Report(string.format("已发放原始宝物 %s，缩放 %.3f", tostring(Config.Name), Scale))
    end
    if not State:AddAppraisedTreasure(Entry) then
        ugcprint("[UGCPlayerController] GiveTreasure 入包失败 PlayerKey=" .. Key .. " TypeID=" .. TypeID)
        return
    end
    Report(string.format("已发放%s%s，缩放 %.3f", Hidden == 1 and "隐藏款" or "", tostring(GameData.TreasureDisplayName(Config, Entry)), Scale))
end

-- GM：直接把当前 Pawn 的 STCharacterMovement.MaxAcceleration 设成 Value（绝对值）
-- 属于临时覆盖：速度倍率一旦变化（跑步机每步、属性被改），Pawn 会按 8192 × 倍率 重新写回
-- 双端都可调用：客户端调用时先在本机应用（GM 的目标就是自己的 Pawn），再按需转服务端
function UGCPlayerController:GM_SetMaxAcceleration(Value)
    local Target = tonumber(Value)
    if Target == nil or Target < 0 then
        ugcprint("[GM] 无效的最大加速度: " .. tostring(Value) .. "（用法: GM_SetMaxAcceleration <加速度绝对值>）")
        return false
    end

    local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if PlayerPawn == nil or not UGCObjectUtility.IsObjectValid(PlayerPawn) then
        ugcprint("[GM] 设置最大加速度失败：取不到玩家 Pawn")
        return false
    end

    local Movement = PlayerPawn.STCharacterMovement
    if Movement == nil then
        ugcprint("[GM] 设置最大加速度失败：Pawn 上没有 STCharacterMovement")
        return false
    end

    Movement.MaxAcceleration = Target
    ugcprint("[GM] MaxAcceleration = " .. tostring(Movement.MaxAcceleration))
    return true
end

-- GM：按 key 写存档，Value 只收 number / string
function UGCPlayerController:GM_SetArchiveKey(Key, Value)
    if not UGCGameSystem.IsServer() then return end

    if type(Key) ~= "string" or Key == "" or (type(Value) ~= "number" and type(Value) ~= "string") then
        ugcprint("[YXArchive] GM 存 key 参数非法（用法: SetArchiveKey <Key> <number 或 字符串>）")
        return
    end

    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerController(self)
    if PlayerState == nil or PlayerState.SaveDataByKey == nil then
        ugcprint("[YXArchive] GM 存 key 失败：取不到 PlayerState")
        return
    end

    local bSuccess = PlayerState:SaveDataByKey(Key, Value)
    ugcprint("[YXArchive] GM 存 key " .. Key .. " = " .. tostring(Value) .. " 结果 " .. tostring(bSuccess))
end

-- GM：按 key 删存档；平台没有按 key 删除的接口，只能整表读出、置 nil 后写回
function UGCPlayerController:GM_DelArchiveKey(Key)
    if not UGCGameSystem.IsServer() then return end

    if type(Key) ~= "string" or Key == "" then
        ugcprint("[YXArchive] GM 删 key 参数非法（用法: DelArchiveKey <Key>）")
        return
    end

    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerController(self)
    if PlayerState == nil or PlayerState.SaveArchiveTable == nil or PlayerState.GetArchiveUID == nil then
        ugcprint("[YXArchive] GM 删 key 失败：取不到 PlayerState")
        return
    end

    local UID = PlayerState:GetArchiveUID()
    if UID == nil then
        ugcprint("[YXArchive] GM 删 key 失败：UID 未就绪")
        return
    end

    local Data = UGCPlayerStateSystem.GetPlayerArchiveData(UID)
    if type(Data) ~= "table" then
        ugcprint("[YXArchive] GM 删 key 失败：档案未就绪")
        return
    end
    if Data[Key] == nil then
        ugcprint("[YXArchive] GM 删 key：存档里没有 " .. Key)
        return
    end

    Data[Key] = nil
    local bSuccess = PlayerState:SaveArchiveTable(Data)
    ugcprint("[YXArchive] GM 删 key " .. Key .. " 结果 " .. tostring(bSuccess))
end

-- 商业化测试 GM 只在开启 GM 且处于编辑器 PIE 时可用，商品固定取测试商品行，不接受外部传入 ID。
local function IsCommerceTestGM(PC)
    return UGCGameSystem.IsEnableGM(PC) and UGCGameSystem.IsUGCPIE()
end

local RegisteredTestItem

-- 唯一测试处理器：只打印并通过空提交结清，不发放任何物品。
local function CommerceTestHandler(Key, Count, Sequence, Commit)
    ugcprint(string.format("[CommerceGM] 测试处理器 Key=%s Count=%s Sequence=%s",
        tostring(Key), tostring(Count), tostring(Sequence)))
    return Commit({})
end

function UGCPlayerController:GM_CommerceStatus()
    local Side = UGCGameSystem.IsServer() and "server" or "client"
    if not IsCommerceTestGM(self) then
        ugcprint("[CommerceGM] 拒绝状态查询，未开启 GM 或不在编辑器 PIE side=" .. Side)
        return
    end
    local Row = GameData.GetCommerceTestProduct()
    if not Row then
        ugcprint("[CommerceGM] side=" .. Side .. " 未取到测试商品行")
        return
    end
    local Key = UGCGameSystem.IsServer() and UGCGameSystem.GetPlayerKeyByPlayerController(self)
        or UGCGameSystem.GetLocalPlayerKey()
    ugcprint(string.format("[CommerceGM] side=%s key=%s ready=%s ProductId=%s ItemID=%s price=%s count=%s",
        Side, tostring(Key), tostring(Commerce.IsReady(Key)), tostring(Row.ProductId), tostring(Row.ItemID),
        tostring(Commerce.GetPrice(Row.ProductId)), tostring(Commerce.GetObjectCount(Key, Row.ItemID))))
end

-- GM：客户端购买一份测试商品，数量固定为 1。
function UGCPlayerController:GM_CommerceBuyTestProduct()
    if UGCGameSystem.IsServer() then return end
    if not IsCommerceTestGM(self) then
        ugcprint("[CommerceGM] 拒绝购买，未开启 GM 或不在编辑器 PIE")
        return
    end
    local Row = GameData.GetCommerceTestProduct()
    if not Row or not Row.ProductId then
        ugcprint("[CommerceGM] 拒绝购买，未取到测试商品行")
        return
    end
    Commerce.Buy(Row.ProductId, 1, "", "GM 测试购买")
    ugcprint("[CommerceGM] 已发起购买 ProductId=" .. tostring(Row.ProductId) .. " Count=1")
end

-- GM：服务端手动消耗一份测试商品，消耗成功后交由测试处理器打印并结清。
function UGCPlayerController:GM_CommerceUseTestProduct()
    if not UGCGameSystem.IsServer() then return end
    if not IsCommerceTestGM(self) then
        ugcprint("[CommerceGM] 拒绝消耗，未开启 GM 或不在编辑器 PIE")
        return
    end
    local Row = GameData.GetCommerceTestProduct()
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(self)
    if not Row or not Row.ItemID or not Key then
        ugcprint("[CommerceGM] 拒绝消耗，未取到测试商品行或玩家标识")
        return
    end
    if RegisteredTestItem ~= Row.ItemID then
        if not Commerce.RegisterHandler(Row.ItemID, CommerceTestHandler, "Manual") then
            ugcprint("[CommerceGM] 处理器注册失败，取消测试消耗")
            return
        end
        RegisteredTestItem = Row.ItemID
    end
    local bUsed = Commerce.Use(Key, Row.ItemID, 1)
    ugcprint(string.format("[CommerceGM] 手动消耗 Key=%s ItemID=%s 请求已提交=%s",
        tostring(Key), tostring(Row.ItemID), tostring(bUsed)))
end

local GMCommandTable = {}
-- 已注册 GM 命令的原始名称（用于 GM 面板注册时补发提示）
local GMCommandNameList = {}
function UGCPlayerController:GM_Function(InFunctionName,InData)
    ugcprint("UGCPlayerController:GM_Function " .. InFunctionName .. " " ..tostring(InData))
    -- 将命令名转换为小写
    local lowerCommand = string.lower(InFunctionName)
    
    -- 查找命令表中对应的处理函数
    local commandFunc = GMCommandTable[lowerCommand]
    if commandFunc then
        -- 调用对应的处理函数
        commandFunc(self, InData)
    else
        -- 如果找不到对应的命令，输出错误信息
        ugcprint("UGCPlayerController:GM_Function Unknown command: "..InFunctionName)
    end
end

--解释器
function UGCPlayerController:ParseCommand(InString)
    local parts = {}
    for part in string.gmatch(InString, "%S+") do
        table.insert(parts, part)
    end
    
    local command = ""
    local param = {}
    
    if #parts > 0 then
        -- 第一个部分作为命令，转换为小写
        command = string.lower(parts[1])
        
        -- 剩余部分作为参数，用逗号连接
        if #parts > 1 then
            -- 面板速度、力量和金币通过字符串传输，避免 GM 输入丢失精度。
            local bKeepText = command == "setpanelspeed" or command == "addstrength" or command == "setstrength"
                or command == "addcoins"
            for i = 2, #parts do
                -- 自动类型转换函数
                local function autoConvertType(value)
                    -- 检查是否为数字
                    if tonumber(value) then
                        return tonumber(value)
                    -- 检查是否为布尔值 true
                    elseif value:lower() == "true" then
                        return true
                    -- 检查是否为布尔值 false
                    elseif value:lower() == "false" then
                        return false
                    -- 检查是否为nil
                    elseif value:lower() == "nil" then
                        return nil
                    -- 默认返回字符串
                    else
                        return value
                    end
                end
                
                -- 对每个参数进行自动类型转换
                local convertedValue = bKeepText and parts[i] or autoConvertType(parts[i])
                table.insert(param, convertedValue)
            end
        end
    end
    
    self:GM_Function(command,param)
end

-- 客户端注册 GM 面板：补发已注册的命令名，供输入提示
function UGCPlayerController:RegisterGMUI(GMUI)
    if UGCGameSystem.IsServer() then return end -- 仅客户端
    if GMUI == nil then return end
    self.GMUI = GMUI
    for _, CommandName in ipairs(GMCommandNameList) do
        GMUI:AddGMFunctionName(CommandName)
    end
end

-- 增强版注册函数：支持自定义命令名
function UGCPlayerController:RegisterGMCommandEx(CommandName, Function)
    if type(CommandName) == "function" then
        local functionName = ""
        local funcInfo = debug.getinfo(CommandName, "n")
        if funcInfo and funcInfo.name then
            functionName = funcInfo.name
        else
            local callerInfo = debug.getinfo(2, "n")
            if callerInfo and callerInfo.name then
                functionName = callerInfo.name
            else
                functionName = "UnknownFunction"
            end
        end        
        -- 将函数名转换为小写
        local lowerFunctionName = string.lower(functionName)        
        -- 存储到GM命令表
        GMCommandTable[lowerFunctionName] = CommandName        
        ugcprint("UGCPlayerController:RegisterGMCommand - 函数 "..functionName.." 已注册为GM命令: "..lowerFunctionName)
        return
    end
    
    -- 将命令名转换为小写
    local lowerCommandName = string.lower(CommandName)
    
    -- 存储到GM命令表
    GMCommandTable[lowerCommandName] = Function
    table.insert(GMCommandNameList, CommandName)

    if not self:HasAuthority() then
        if self.GMUI ~= nil and self.GMUI.AddGMFunctionName ~= nil then
            self.GMUI:AddGMFunctionName(CommandName)
        end
    end
    ugcprint("UGCPlayerController:RegisterGMCommandEx - 命令 "..CommandName.." 已注册为GM命令: "..lowerCommandName)
end

-- ⭐ 原始宝物相关 GM 测试工具（仅服务端执行）⭐
-- 类路径与 YXOriginalTreasureComponent / BP_SpawnOriginalTreasureArea_Base 内的配置保持一致
UGCPlayerController.OriginalTreasureAreaClassPath = 'Asset/Blueprint/YXBlueprint/OriginalTreasure/BP_SpawnOriginalTreasureArea_Base.BP_SpawnOriginalTreasureArea_Base_C'
UGCPlayerController.OriginalTreasureClassPath = 'Asset/Blueprint/YXBlueprint/OriginalTreasure/BP_OriginalTreasure_Base.BP_OriginalTreasure_Base_C'
UGCPlayerController.TreasureTablePath = 'Asset/Data/Table/YX_TreasureTable.YX_TreasureTable'

-- 按类路径取场景内全部 Actor（类加载失败返回 nil）
--- 按蓝图路径查找场景实例。
--- 执行端：双端可用
---@param ClassPath string 蓝图类资源路径
---@return table|nil 匹配的实例列表
local function GetAllActorsByClassPath(ClassPath)
    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(ClassPath))
    if Class == nil then
        ugcprint("[GM] 加载类失败: " .. ClassPath)
        return nil
    end

    return UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), Class)
end

--- 服务端 GM。每区只替换一个点位，优先复用已有空闲棺材的点位。
function UGCPlayerController:GM_SpawnCoffin(Args)
    if not UGCGameSystem.IsServer() then return end
    local function Report(Message)
        ugcprint("[UGCPlayerController] SpawnCoffin " .. Message)
        if UE.IsValid(self.YXWidgetMangerComponent) then
            self.YXWidgetMangerComponent:ShowTipsUI_Server(Message)
        end
    end
    local Index = GameData.GetCoffinIndex()
    if not Index then return Report("棺材表加载失败") end
    if type(Args) ~= "table" or Args[2] ~= nil then return Report("用法：SpawnCoffin [区域ID]") end
    local Filter = tonumber(Args[1])
    if Args[1] ~= nil and (not Filter or Filter <= 0 or Filter % 1 ~= 0 or not Index.ByArea[Filter]) then
        return Report("区域无效或未配置可刷新的棺材，用法：SpawnCoffin [区域ID]")
    end
    local Groups = {}
    for _, Point in ipairs(GetAllActorsByClassPath(self.OriginalTreasureAreaClassPath) or {}) do
        local ID = UE.IsValid(Point) and tonumber(Point.AreaID)
        if ID and Index.ByArea[ID] and (not Filter or Filter == ID) then
            local Points = Groups[ID] or {}
            Groups[ID] = Points
            Points[#Points + 1] = Point
            for _, Actor in ipairs(Point.SpawnedOriginalTreasures or {}) do
                if UE.IsValid(Actor) and Actor.bIsCoffin and Actor:IsFree() then
                    Points.Existing = Point
                    break
                end
            end
        end
    end
    local Count, Total = 0, 0
    for ID, Points in pairs(Groups) do
        Total = Total + 1
        local Point = Points.Existing or Points[math.min(#Points, 1 + math.floor(UGCMathUtility.RandomFloat() * #Points))]
        local Entry = GameData.PickTreasureEntry(Index.ByArea[ID])
        local Actor = Entry and Point:SpawnOriginalTreasureByAreaID(Entry, true)
        if UE.IsValid(Actor) and Actor.bIsCoffin then
            Count = Count + 1
        else
            ugcprint("[UGCPlayerController] SpawnCoffin 生成失败 AreaID=" .. ID)
        end
    end
    if Total == 0 then return Report("没有找到匹配的棺材刷新点") end
    Report(string.format("%s棺材刷新成功 %d/%d", Filter and ("区域 " .. Filter .. " ") or "全部区域", Count, Total))
end

-- GM：先清除未存档的原始宝物，再刷新点位。指定区域时按出生点归属筛选。
--- 按区域触发原始宝物生成。
--- 执行端：仅服务端
---@param AreaID number 宝物生成区域编号
function UGCPlayerController:GM_SpawnOriginalTreasureAreas(AreaID)
    if not UGCGameSystem.IsServer() then return end
    if not UGCGameSystem.IsEnableGM(self) then
        ugcprint("[UGCPlayerController] 拒绝刷新原始宝物，当前玩家未开启 GM")
        return
    end

    local FilterAreaID = tonumber(AreaID)
    if AreaID ~= nil and (not FilterAreaID or FilterAreaID <= 0 or FilterAreaID % 1 ~= 0) then
        ugcprint("[UGCPlayerController] 拒绝刷新原始宝物，AreaID 无效=" .. tostring(AreaID))
        if UE.IsValid(self.YXWidgetMangerComponent) then
            self.YXWidgetMangerComponent:ShowTipsUI_Server("用法：RefreshSpawnArea [正整数区域ID]")
        end
        return
    end

    local Areas = GetAllActorsByClassPath(self.OriginalTreasureAreaClassPath)
    if Areas == nil then return end

    -- 拿走或异地放下的野外宝物可能已脱离点位跟踪，需要扫描全场。
    local Originals = GetAllActorsByClassPath(self.OriginalTreasureClassPath)
    if Originals == nil then return end
    local Cleared = 0
    for _, Actor in ipairs(Originals) do
        if UGCObjectUtility.IsObjectValid(Actor) and not Actor.BagSlot and not Actor.bStoredInBag
            and not Actor.AppraisalEntry and not Actor.CompletedEntry then
            local Source = Actor.OriginalTreasureSpawnArea
            if not FilterAreaID or (Source and UGCObjectUtility.IsObjectValid(Source)
                and tonumber(Source.AreaID) == FilterAreaID) then
                UGCActorComponentUtility.DestroyActor(Actor)
                Cleared = Cleared + 1
            end
        end
    end

    local Count, Total, Groups = 0, 0, {}
    for _, Area in ipairs(Areas) do
        if UGCObjectUtility.IsObjectValid(Area) then
            if FilterAreaID == nil or (tonumber(Area.AreaID) or 0) == FilterAreaID then
                Total = Total + 1
                -- 本轮已统一清场，避免点位再次销毁旧 Actor。
                Area.SpawnedOriginalTreasures = {}
                local ID = tonumber(Area.AreaID) or 0
                Groups[ID] = Groups[ID] or {}
                table.insert(Groups[ID], Area)
            end
        end
    end

    for ID, Points in pairs(Groups) do
        Count = Count + GameData.RefreshTreasurePoints(ID, Points)
    end
    local Scope = FilterAreaID and ("区域 " .. FilterAreaID) or "全部区域"
    local Message = Total == 0 and (Scope .. "没有原始宝物生成点")
        or string.format("%s原始宝物刷新成功 %d/%d 个点位", Scope, Count, Total)
    Message = string.format("已清除 %d 件未存档原始宝物，%s", Cleared, Message)
    ugcprint("[UGCPlayerController] " .. Message)
    if UE.IsValid(self.YXWidgetMangerComponent) then
        self.YXWidgetMangerComponent:ShowTipsUI_Server(Message)
    end
end

-- GM：销毁场景内所有原始宝物（清场测试用）
--- 清理场景中的原始宝物。
--- 执行端：仅服务端
function UGCPlayerController:GM_ClearOriginalTreasures()
    if not UGCGameSystem.IsServer() then return end

    local OriginalTreasures = GetAllActorsByClassPath(self.OriginalTreasureClassPath)
    if OriginalTreasures == nil then return end

    local Count = 0
    for _, OriginalTreasure in ipairs(OriginalTreasures) do
        if UGCObjectUtility.IsObjectValid(OriginalTreasure) then
            UGCActorComponentUtility.DestroyActor(OriginalTreasure)   -- EndPlay 里会自己清掉鉴定计时器
            Count = Count + 1
        end
    end

    ugcprint("[GM] 已销毁原始宝物数量=" .. Count)
end

-- GM：打印宝物表全部行（排查点位 AreaID / 权重是否配置到位）
--- 输出宝物数据表调试信息。
--- 执行端：仅服务端
function UGCPlayerController:GM_DumpTreasureTable()
    if not UGCGameSystem.IsServer() then return end

    local TableData = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(self.TreasureTablePath))
    if TableData == nil then
        ugcprint("[GM] 加载宝物表失败: " .. self.TreasureTablePath)
        return
    end

    local RowCount = 0
    for RowName, Row in pairs(TableData) do
        RowCount = RowCount + 1
        ugcprint(string.format("[UGCPlayerController][宝物表] 行=%s AreaID=%s TypeID=%s DropWeight=%s Quality=%s AuthenticateTime=%s Name=%s 原始模型=%s 鉴定后模型=%s",
            tostring(RowName),
            tostring(Row.AreaID),
            tostring(Row.TypeID or Row.ID),
            tostring(Row.DropWeight),
            tostring(Row.Quality),
            tostring(Row.AuthenticateTime),
            tostring(Row.Name),
            tostring(GameData.GetTreasureMeshPath(Row, true)),
            tostring(GameData.GetTreasureMeshPath(Row, false))))
    end

    ugcprint("[GM] 宝物表行数=" .. RowCount)
end

-- GM：销毁绳索；带 AreaID 只清该区域盒内的绳，不带参数清全部
function UGCPlayerController:GM_ClearRopes(AreaID)
    if not UGCGameSystem.IsServer() then return end

    local FilterAreaID = tonumber(AreaID)
    local Count = 0
    if FilterAreaID == nil then
        Count = Rope.DestroyAll()
    else
        local AreaBase = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
        for _, Area in ipairs(AreaBase:GetAreaList()) do
            if (tonumber(Area:GetAreaID()) or 0) == FilterAreaID then
                Count = Count + Rope.DestroyInArea(Area)
            end
        end
    end

    ugcprint("[GM] 已销毁绳索数量=" .. Count .. "（AreaID=" .. tostring(FilterAreaID or "全部") .. "）")
end

-- GM：直接把当前 Pawn 的 STCharacterMovement.MaxAcceleration 设成 Value（绝对值）
-- 属于临时覆盖：速度倍率一旦变化（跑步机每步、属性被改），Pawn 会按 8192 × 倍率 重新写回
-- 双端都可调用：客户端调用时先在本机应用（GM 的目标就是自己的 Pawn），再按需转服务端
function UGCPlayerController:SetMaxAcceleration(Value)
    local Target = tonumber(Value)
    if Target == nil or Target < 0 then
        ugcprint("[GM] 无效的最大加速度: " .. tostring(Value) .. "（用法: SetMaxAcceleration <加速度绝对值>）")
        return false
    end

    local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if PlayerPawn == nil or not UGCObjectUtility.IsObjectValid(PlayerPawn) then
        ugcprint("[GM] 设置最大加速度失败：取不到玩家 Pawn")
        return false
    end

    local Movement = PlayerPawn.STCharacterMovement
    if Movement == nil then
        ugcprint("[GM] 设置最大加速度失败：Pawn 上没有 STCharacterMovement")
        return false
    end

    Movement.MaxAcceleration = Target
    ugcprint("[GM] MaxAcceleration = " .. tostring(Movement.MaxAcceleration))
    return true
end

-- GM：改变本玩家的面板速度（面板速度 → 分段对数公式 → 实际移动速度倍率），一条命令三种用法：
--   SetPanelSpeed            不带参数：打印当前面板速度与倍率
--   SetPanelSpeed <非负数>    设为绝对值（如 SetPanelSpeed 1145 → 倍率约 1.0）
--   SetPanelSpeed <负数>      在当前值上减（如 SetPanelSpeed -500），结果不会低于 0
-- 面板速度是服务端权威值：客户端调用时先做参数校验，再转发服务端执行
--- 设置玩家面板速度。
--- 执行端：双端可用（双端可查询，仅服务端修改速度）
---@param Value string|number|nil 面板速度（绝对值或负数增量），不传只打印
---@return boolean 是否设置成功
function UGCPlayerController:SetPanelSpeed(Value)
    local bServer = UGCGameSystem.IsServer()
    local Side = bServer and "server" or "client"
    local Comp = self.YXRunningMachineComponent
    if Value == nil then
        local Cur, Scale
        if bServer then
            if not UE.IsValid(Comp) then return false end
            Cur = Comp:GetPanelSpeed() or "0"
            Scale = Comp:GetMovementScale(Cur)
        else
            local PlayerState = UGCGameSystem.GetLocalPlayerState()
            local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
            Cur = UE.IsValid(PlayerState) and PlayerState.PlayerPanelSpeed or "0"
            Scale = UE.IsValid(PlayerPawn) and UGCAttributeSystem.GetGameAttributeValue(PlayerPawn, "UGCGeneralMoveSpeedScale") or 0
        end
        ugcprint(string.format("[OLA] type=event module=PanelSpeed side=%s event=query speed=%s scale=%.4f", Side, Cur, Scale))
        return false
    end

    local Target = BigNumber.ParseDecimal(Value, true)
    if not Target then
        ugcprint("[OLA] type=error module=PanelSpeed side=" .. Side .. " event=gm reason=invalid_speed")
        return false
    end
    if not self:HasAuthority() then return true end
    if not UE.IsValid(Comp) then return false end
    if Target:sub(1, 1) == "-" then
        Comp:AddPanelSpeed(Target)
    else
        Comp:SetPanelSpeed(Target)
    end
    return false
end

-- 示例：注册现有的GM函数
function UGCPlayerController:RegisterDefaultGMCommands()
    local function ShowFunction(InData)        
        local t1 = nil
        local t2 = nil
        if InData[1] == "GameMode" then
            t1 = UGCGameSystem.GetGameMode()
        elseif InData[1] == "GameState" then
            t1 = UGCGameSystem.GetGameState()
        elseif InData[1] == "PlayerController" then
            t1 = self
        elseif InData[1] == "PlayerState" then
            t1 = UGCGameSystem.GetPlayerStateByPlayerController(self)
        elseif InData[1] == "PlayerPawn" then
            t1 = UGCGameSystem.GetPlayerPawnByPlayerController(self)
        end

        t2 = t1[InData[2]]
        return UGCLog.Print(t2)
    end
    -- 固定命令名，服务端按实际发起者校验 GM 权限。
    local function ServerCommand(Name, Action, bWithArgs)
        return function(PC, InData)
            if not UGCGameSystem.IsServer() then
                UnrealNetwork.CallUnrealRPC(PC, PC, "GM_Function", Name, bWithArgs and InData or {})
                return
            end
            if not UGCGameSystem.IsEnableGM(PC) then
                ugcprint("[UGCPlayerController] 拒绝未授权 GM " .. Name .. " PlayerKey="
                    .. tostring(UGCGameSystem.GetPlayerKeyByPlayerController(PC)))
                return
            end
            Action(PC, InData)
        end
    end

    local function StrengthCommand(Name, bAdd)
        return ServerCommand(Name, function(PC, InData)
            if not UGCGameSystem.IsServer() then return end
            local Value = type(InData) == "table" and InData[2] == nil and BigNumber.ParseConfig(InData[1])
            local State = UGCGameSystem.GetPlayerStateByPlayerController(PC)
            local Error
            if not Value then
                Error = "请输入最多 48 位的非负整数，支持 1e6"
            elseif not UE.IsValid(State) or not State.bStrengthLoaded then
                Error = "力量存档尚未就绪"
            elseif bAdd then
                if Value ~= "0" and not State:AddStrength(Value) then
                    Error = "增加后的力量不能超过 48 位"
                end
            else
                State:SetStrength(Value)
            end
            if Error and UE.IsValid(PC.YXWidgetMangerComponent) then
                PC.YXWidgetMangerComponent:ShowTipsUI_Server(Error)
            end
        end, true)
    end

    -- 注册GM_Function中定义的所有命令处理逻辑
    local defaultCommands = {
        ["Suicide"] = ServerCommand("Suicide", function(PC)
            if not UGCGameSystem.IsServer() then return end
            local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
            if PC:IsGameplayPawnDead(Pawn) then return end
            Pawn:BP_ForceDie()
        end),
        ["MutateTreasure"] = ServerCommand("MutateTreasure", function(PC, Args)
            if not UGCGameSystem.IsServer() then return end
            local Index = GameData.GetMutationIndex()
            local Row = Index and type(Args) == "table" and Index.ByID[tonumber(Args[1])]
            if not Row or Args[2] ~= nil then return PC:ReportMutation("用法 MutateTreasure <变异ID>") end
            PC:MutateHeldTreasureGM(Row)
        end, true),
        ["GiveMutationStone"] = ServerCommand("GiveMutationStone", function(PC, Args)
            if not UGCGameSystem.IsServer() then return end
            local Index = GameData.GetMutationIndex()
            local Row = Index and type(Args) == "table" and Index.ByID[tonumber(Args[1])]
            local Count = Row and tonumber(Args[2] or 1)
            if not Row or not Count or Count % 1 ~= 0 or Count < 1 or Count > 99 or Args[3] ~= nil then
                return PC:ReportMutation("用法 GiveMutationStone <变异ID> [数量1-99]")
            end
            if not UGCBackpackSystemV2.CheckInitPersistCompleted(PC) then return PC:ReportMutation("背包尚未就绪") end
            local Added = PC:YXAddItem(Row.ItemID, Count) or 0
            PC:ReportMutation("已发放" .. Row.MutationName .. "变异石 ×" .. tostring(Added))
        end, true),
        ["GiveOriginalTreasure"] = ServerCommand("GiveOriginalTreasure", function(PC, InData)
            PC:GrantGMTreasure(InData, true)
        end, true),
        ["GiveTreasure"] = ServerCommand("GiveTreasure", function(PC, InData)
            PC:GrantGMTreasure(InData, false)
        end, true),
        ["FinishAllAppraisals"] = ServerCommand("FinishAllAppraisals", function()
            if not UGCGameSystem.IsServer() then return end
            local Count = 0
            for _, State in pairs(UGCGameSystem.GetAllPlayerState(true) or {}) do
                if UE.IsValid(State) and State.ExpireActiveAppraisals then
                    Count = Count + State:ExpireActiveAppraisals()
                end
            end
            ugcprint("[UGCPlayerController] 全场鉴定倒计时已清零 Count=" .. Count)
        end),
        ["TeleportToSpawn"] = ServerCommand("TeleportToSpawn", function(PC)
            if not UGCGameSystem.IsServer() then return end
            local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
            if PC:IsGameplayPawnDead(Pawn) then return end
            local Pos = Pawn.GMSpawnLocation
            if not Pos then
                ugcprint("[UGCPlayerController] 缺少出生位置 PlayerKey="
                    .. tostring(UGCGameSystem.GetPlayerKeyByPlayerController(PC)))
                return
            end
            local Machine = PC.YXRunningMachineComponent
            if UE.IsValid(Machine) and Machine.ActiveMachine then Machine:StopRunning("gm_command") end
            local Climbing = Pawn.YXRopeClimbingComponent
            if UE.IsValid(Climbing) then Climbing:ResetClimbing(PC) end
            UGCPlayerControllerSystem.TeleportTo(PC, Pos.X, Pos.Y, Pos.Z)
        end),
        ["AddCoins"] = ServerCommand("AddCoins", function(PC, InData)
            if not UGCGameSystem.IsServer() then return end
            local Text = type(InData) == "table" and InData[2] == nil and InData[1]
            local Spend = type(Text) == "string" and Text:sub(1, 1) == "-"
            local Amount = BigNumber.Normalize(Spend and Text:sub(2) or Text)
            local State = UGCGameSystem.GetPlayerStateByPlayerController(PC)
            local Error
            if not Amount then
                Error = "请输入最多 48 位的整数，负数扣除金币"
            elseif not UE.IsValid(State) or not State:GetCoins() or State.bCoinsEnding then
                Error = "金币存档尚未就绪"
            elseif Amount == "0" then
                return
            elseif Spend then
                if not State:HasCoins(Amount) then
                    Error = "金币不足"
                elseif not State:SpendCoins(Amount) then
                    Error = "金币扣除失败"
                end
            elseif not State:AddCoins(Amount) then
                Error = "增加后的金币不能超过 48 位"
            end
            if Error and UE.IsValid(PC.YXWidgetMangerComponent) then
                PC.YXWidgetMangerComponent:ShowTipsUI_Server(Error)
            end
        end, true),
        ["AddStrength"] = StrengthCommand("AddStrength", true),
        ["SetStrength"] = StrengthCommand("SetStrength", false),
        ["SetGameAttributeValue"] = function(self, InData)
            if self:HasAuthority() then
                local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
                UGCAttributeSystem.SetGameAttributeValue(PlayerPawn, InData[1], InData[2])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SetGameAttributeValue",InData)
            end
        end,
        ["AddGameAttributeValue"] = function(self, InData)
            if self:HasAuthority() then
                local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
                UGCAttributeSystem.AddGameAttributeValue(PlayerPawn, InData[1], InData[2])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "AddGameAttributeValue", InData)
            end
        end,
        ["PickOriginalTreasure"] = function(self, InData)
            if self:HasAuthority() then
                self.YXOriginalTreasureComponent:TryPickOriginalTreasure()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "PickOriginalTreasure", InData)
            end
        end,
        ["DropOriginalTreasure"] = function(self, InData)
            if self:HasAuthority() then
                self.YXOriginalTreasureComponent:TryDropOriginalTreasure()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DropOriginalTreasure", InData)
            end
        end,
        ["IncubateOriginalTreasure"] = function(self, InData)
            if self:HasAuthority() then
                self.YXOriginalTreasureComponent:TryIncubateOriginalTreasure()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "IncubateOriginalTreasure", InData)
            end
        end,
        ["SpawnCoffin"] = ServerCommand("SpawnCoffin", UGCPlayerController.GM_SpawnCoffin, true),
        -- RefreshSpawnArea [AreaID]，不带参数刷新全部原始宝物生成点。
        ["RefreshSpawnArea"] = function(self, InData)
            if self:HasAuthority() then
                if InData ~= nil and (type(InData) ~= "table" or InData[2] ~= nil) then
                    ugcprint("[UGCPlayerController] 拒绝刷新原始宝物，只接受一个可选 AreaID")
                    return
                end
                self:GM_SpawnOriginalTreasureAreas(InData and InData[1])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "RefreshSpawnArea", InData)
            end
        end,
        -- 原始宝物清场测试：销毁场景内所有原始宝物
        ["ClearOriginalTreasures"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_ClearOriginalTreasures()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "ClearOriginalTreasures", InData)
            end
        end,
        -- 宝物表内容打印（排查配置用）
        ["DumpTreasureTable"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_DumpTreasureTable()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DumpTreasureTable", InData)
            end
        end,
        -- 绳索清场测试：ClearRopes [AreaID]，不带参数清全部
        ["ClearRopes"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_ClearRopes(InData and InData[1])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "ClearRopes", InData)
            end
        end,
        -- 纯客户端表现：服务端不处理
        ["ShowTips"] = function(self, InData)
            if self:HasAuthority() then
                return
            end
            local Text = "GM Tips 测试"
            if InData ~= nil and #InData > 0 then
                local Parts = {}
                for i = 1, #InData do
                    Parts[i] = tostring(InData[i])
                end
                Text = table.concat(Parts, " ")
            end
            if self.YXWidgetMangerComponent ~= nil then
                self.YXWidgetMangerComponent:ShowTipsUI(Text)
            else
                ugcprint("[UGCPlayerController:GM ShowTips] YXWidgetMangerComponent 不存在")
            end
        end,
        -- 最大加速度：GM_SetMaxAcceleration <绝对值>，直接写 STCharacterMovement.MaxAcceleration
        -- 参数非法时本机已拒绝，不再往服务端转发
        ["SetMaxAcceleration"] = function(self, InData)
            if self:GM_SetMaxAcceleration(InData and InData[1]) and not self:HasAuthority() then
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SetMaxAcceleration", InData)
            end
        end,
        -- 跑步机自测：直接走服务端开始逻辑（绕过 2D UI 按钮），仍会做范围/归属/存活校验
        ["StartRunning"] = function(self, InData)
            if self:HasAuthority() then
                if self.YXRunningMachineComponent ~= nil then
                    self.YXRunningMachineComponent:TryStartRunning()
                end
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "StartRunning", InData)
            end
        end,
        -- 使用正式报价、扣费和存档流程。
        ["UpgradeTerritory"] = ServerCommand("UpgradeTerritory", function(PC)
            if not UGCGameSystem.IsServer() then return end
            local State = UGCGameSystem.GetPlayerStateByPlayerController(PC)
            local Level = UE.IsValid(State) and State.TerritoryLevel or 0
            local _, Cost = GameData.GetTerritoryUpgrade(Level)
            PC:HandleTerritoryUpgrade(Level, Cost or "", true)
        end),
        -- SetRunningMachineLevel <等级>，仅修改发起者自己的存档。
        ["SetRunningMachineLevel"] = ServerCommand("SetRunningMachineLevel", function(PC, Args)
            if not UGCGameSystem.IsServer() then return end
            local Level = type(Args) == "table" and Args[2] == nil and tonumber(Args[1])
            local Row = Level and Level >= 1 and Level % 1 == 0 and GameData.GetRunningMachineConfig(Level)
            local State = UGCGameSystem.GetPlayerStateByPlayerController(PC)
            local Message
            if not Row then
                Message = "用法 SetRunningMachineLevel <表中已配置的正整数等级>"
            elseif not UE.IsValid(State) or not State.bArchiveInited then
                Message = "跑步机等级修改失败，存档尚未就绪"
            elseif not State:SetRunningMachineLevel(Level) then
                Message = "跑步机等级修改失败，存档未写入"
            else
                Message = string.format("跑步机已设为 %d 级，每步基础增速 %s，履带速度 %s",
                    Level, tostring(Row.AddPanelSpeed), tostring(Row.BeltSpeed))
            end
            ugcprint("[UGCPlayerController] SetRunningMachineLevel PlayerKey="
                .. tostring(UGCGameSystem.GetPlayerKeyByPlayerController(PC)) .. " " .. Message)
            if UE.IsValid(PC.YXWidgetMangerComponent) then
                PC.YXWidgetMangerComponent:ShowTipsUI_Server(Message)
            end
        end, true),
        -- 面板速度：SetPanelSpeed [绝对值 | 负数增量]，不带参数只打印当前值
        -- 服务端按分段对数公式重算倍率；参数非法或只打印时本机已处理完，不再往服务端转发
        ["SetPanelSpeed"] = function(self, InData)
            if self:SetPanelSpeed(InData and InData[1]) and not self:HasAuthority() then
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SetPanelSpeed", InData)
            end
        end,
        -- 跑步机自测：停止跑步
        ["StopRunning"] = function(self, InData)
            if self:HasAuthority() then
                if self.YXRunningMachineComponent ~= nil then
                    self.YXRunningMachineComponent:StopRunning("gm_command")
                end
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "StopRunning", InData)
            end
        end,
        -- 存档测试：SetArchiveKey <Key> <number 或 字符串>
        ["SetArchiveKey"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_SetArchiveKey(InData and InData[1], InData and InData[2])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SetArchiveKey", InData)
            end
        end,
        -- 存档测试：DelArchiveKey <Key>，只删这一个 key
        ["DelArchiveKey"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_DelArchiveKey(InData and InData[1])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DelArchiveKey", InData)
            end
        end,
        -- 商业化测试：状态查询双端各打印一次本端视角，参数一律忽略。
        ["CommerceStatus"] = function(self, InData)
            self:GM_CommerceStatus()
            if not self:HasAuthority() then
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "CommerceStatus", {})
            end
        end,
        -- 商业化测试：客户端购买一份测试商品
        ["CommerceBuyTestProduct"] = function(self, InData)
            self:GM_CommerceBuyTestProduct()
        end,
        -- 商业化测试：服务端手动消耗一份测试商品
        ["CommerceUseTestProduct"] = ServerCommand("CommerceUseTestProduct", function(PC)
            if not UGCGameSystem.IsServer() then return end
            PC:GM_CommerceUseTestProduct()
        end),
    }


    defaultCommands.SpawnOriginalTreasureArea = defaultCommands.RefreshSpawnArea
    for commandName, func in pairs(defaultCommands) do
        self:RegisterGMCommandEx(commandName, func)
    end

end

return UGCPlayerController
