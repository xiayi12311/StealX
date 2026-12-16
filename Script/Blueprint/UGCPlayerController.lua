---@class UGCPlayerController_C:BP_UGCPlayerController_C
---@field YX_TreasureComponent YX_TreasureComponent_C
---@field YX_DisplayTableComponent YX_DisplayTableComponent_C
---@field YXWidgetMangerComponent YXWidgetMangerComponent_C
---@field YXTerritoryComponent YXTerritoryComponent_C
---@field YXEggComponent YXEggComponent_C
---@field YXFloatTextComponent YXFloatTextComponent_C
---@field YXRunningMachineComponent YXRunningMachineComponent_C
--Edit Below--
local UGCPlayerController = {}
local Delegate = require("common.Delegate")
local Rope = UGCGameSystem.UGCRequire("Script.Common.SdfRope")
local GuardianArrow = UGCGameSystem.UGCRequire("Script.UI.RopeGuardianArrow")
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.NewPlayerGuide")
local GuideCompletion = UGCGameSystem.UGCRequire("Script.Common.WorldGuideCompletion")
local GuideDisplay = UGCGameSystem.UGCRequire("Script.UI.WorldGuideDisplay")
-- 面板速度 → 倍率 的换算纯函数（GM 打印当前倍率用）；组件实例上不一定能取到静态函数，统一走模块
local RunningMachineComp = UGCGameSystem.UGCRequire("Script.Blueprint.Component.YXRunningMachineComponent")
local arrivalCheckInterval = 0.1
local ropeRiseSpeed = 600
local ropeFallGraceSpeed = 300
local ropeRiseMargin = 2
local ropeRiseTolerance = 0.5
local DeadTag = nil

-- 离开跑步机委托
UGCPlayerController.LeaveRunningMachineDelegate = Delegate.New()

function UGCPlayerController:ReceiveBeginPlay()
    UGCPlayerController.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        -- 背包 V2 组件由 GamePart 在玩家进场时动态创建，早于它发物品必然取不到组件
        ugcprint("[YXBackpack] 注册背包 GamePart 就绪监听")
        UGCGenericMessageSystem.ListenGlobalMessage(self, UGCGenericMessageSystem.Messages.UGC.GamePart.GamePartLoadedForPlayer, self,
            function(...) self:OnBackpackGamePartLoaded(...) end)
        NewGuide.Register(UGCGameSystem.GetPlayerStateByPlayerController(self),false,self)
        self.GuardianArrowState = 0
        self.bGuardianChaseWarning = self.bGuardianChaseWarning == true
    else
        if self.InputActionTriggerEvent and EInputActionType then
            self.InputActionTriggerEvent:Add(self.OnRopeAction,self)
        end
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

function UGCPlayerController:ReceiveTick(DeltaTime)
    UGCPlayerController.SuperClass.ReceiveTick(self, DeltaTime)
end

function UGCPlayerController:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        GuideCompletion.ReleasePrivate(self)
        UGCGenericMessageSystem.UnListenMessage(self, UGCGenericMessageSystem.Messages.UGC.GamePart.GamePartLoadedForPlayer)
    end
    self:ClearSdfRopeArrival()
    self:ClearSdfRopeRise()
    if not UGCGameSystem.IsServer() then
        if self.InputActionTriggerEvent and EInputActionType then
            self.InputActionTriggerEvent:Remove(self.OnRopeAction,self)
        end
        if self.GuardianArrowChanged then self.GuardianArrowChanged:Remove(GuardianArrow.Apply, self) end
        self.GuardianArrowChanged = nil
        GuardianArrow.Clear(self)
        -- 旧控制器的会话可能仍在暂停中，不能通过新控制器查找并清理它。
        GuideDisplay.Stop(self)
        self.WorldGuideCompletedChanged = nil
        NewGuide.ClearRetry(self)
        if self.NewPlayerGuideChanged then self.NewPlayerGuideChanged:Remove(NewGuide.Apply,self) end
        self.NewPlayerGuideChanged = nil
    end
    self.GuardianArrowPawn, self.GuardianArrowAreas = nil, nil
    self.GuardianChasers, self.GuardianChaseWarningChanged = nil, nil
    UGCPlayerController.SuperClass.ReceiveEndPlay(self)
end

function UGCPlayerController:GetReplicatedProperties()
    return "GuardianArrowState", "bGuardianChaseWarning", "NewPlayerGuideState", "WorldGuidePrivateCompleted"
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
function UGCPlayerController:IsHoldingGuardianTreasure()
    if not UGCGameSystem.IsServer() then return false end
    local eggComponent = self.YXEggComponent
    return UE.IsValid(eggComponent) and eggComponent:FindMyHeldEgg() ~= nil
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

function UGCPlayerController:GetAvailableServerRPCs()
    return "GM_Function", "RPC_RequestSdfHistory", "RPC_SetStrengthTraining"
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

-- 记录返程失败和异常中止。
function UGCPlayerController:ReportSdfRopeHold(serial,result)
    if not UGCGameSystem.IsServer() then return end
    ugcprint(string.format("[SdfRopeHold] serial=%s result=%s",tostring(serial),result))
end

-- 仅供返程交互使用，按 serial 取当前有效的绳。
function UGCPlayerController:GetSdfRopeActor(serial)
    local game = UGCGameSystem.GetGameState()
    local ropes = UE.IsValid(game) and game.SdfActiveRopes
    local actor = ropes and ropes[serial]
    if UE.IsValid(actor) and actor.SdfRopeInfo and actor.SdfRopeInfo.serial == serial then return actor end
end

-- 虚拟摇杆的世界空间输入要按镜头还原，角色自身会随移动方向转身。
local function ReadRopeInput(pc,pawn)
    local x, y = pawn.MoveRightInputValue or 0, pawn.MoveForwardInputValue or 0
    local touched = pc:IsJoystickTouched()
    if touched or (x == 0 and y == 0) then
        local input = pawn:GetLastMovementInputVector()
        if input and (input.X ~= 0 or input.Y ~= 0) then
            local yaw = math.rad(pc:GetControlRotation().Yaw)
            local c, s = math.cos(yaw), math.sin(yaw)
            return input.Y*c - input.X*s, input.X*c + input.Y*s, touched
        end
    end
    return x, y, touched
end

-- 首次回中后固定为前进上升，侧推悬停不算回中。
local function RopeDirection(axis,x,y,touched)
    local released = axis.touched and not touched
    axis.touched = touched
    if released or (x == 0 and y == 0) then
        axis.x, axis.y = 0, 1
        return 0
    end
    -- 纵向投影大于横向投影才升降，正侧向及分界线悬停。
    local along = x*axis.x + y*axis.y
    local across = x*axis.y - y*axis.x
    if math.abs(along) <= math.abs(across) then return 0 end
    return along > 0 and 1 or -1
end

local function RopeEntryAxis(pc,pawn)
    local x,y,touched = ReadRopeInput(pc,pawn)
    local axis = {x=x,y=y,touched=touched}
    local direction = RopeDirection(axis,x,y,touched)
    return axis,direction
end

local function RopeJumpPressed(pawn)
    return pawn.bPressedJump == true or pawn.bPressedJump == 1
end

-- 落地帧先保留离地前的高度，避免把地表跳洞误判为洞内起跳。
local function TrackRopeGround(pc,pawn)
    local movement = pawn.STCharacterMovement
    if not UE.IsValid(movement) or pc:IsSdfRopePawnDead(pawn) then
        pawn.RopePath = nil
        return
    end
    local position = pawn:K2_GetActorLocation()
    local grounded = movement:IsMovingOnGround()
    local landed = grounded and pawn.RopeWasAirborne
    local lastZ = pawn.RopeLastGroundZ
    pawn.RopeWasAirborne = not grounded
    if grounded then
        local capsule = pawn.CapsuleComponent
        pawn.RopeLastGroundZ = UE.IsValid(capsule)
            and position.Z - capsule:GetScaledCapsuleHalfHeight() or nil
    elseif not movement:IsFalling() then
        pawn.RopeLastGroundZ = nil
        lastZ = nil
    end
    local path = pawn.RopePath
    if movement.bJustTeleported == true or movement.bJustTeleported == 1
        or (not grounded and not movement:IsFalling()) then
        path = nil
    end
    local now = KismetSystemLibrary.GetGameTimeInSeconds(pc)
    if not path then
        path = {}
    elseif UGCGameSystem.IsServer() then
        -- 保留跨过扫描窗口起点的那一段，供服务端独立复核。
        while #path > 1 and path[2].time < now - arrivalCheckInterval do
            table.remove(path,1)
        end
    end
    pawn.RopePath = path
    path[#path+1] = {X=position.X,Y=position.Y,Z=position.Z,time=now,
        airborne=not grounded or landed,groundZ=lastZ}
    return grounded,landed,lastZ
end

-- 越过基础半径后，仍在持蛋扩展范围内时只允许折返靠近。
function UGCPlayerController:FindRopeToAttach(pawn,airborne,groundZ)
    if UGCGameSystem.IsServer() then return end
    local excluded = self.RopeExcluded or {}
    self.RopeExcluded = excluded
    local exited
    for serial, entry in pairs(excluded) do
        local distanceSq = Rope.DistanceIfReachable(entry.actor,pawn,pawn.bCarryingEgg)
        if not distanceSq or (entry.lastDistanceSq and distanceSq < entry.lastDistanceSq) then
            if not distanceSq then
                exited = exited or {}
                exited[serial] = true
            end
            excluded[serial] = nil
        elseif distanceSq > entry.actor.SdfRopeInfo.radius^2 then
            entry.lastDistanceSq = distanceSq
        end
    end
    return Rope.GetReachable(pawn,excluded,airborne,groundZ,pawn.RopePath,exited)
end

function UGCPlayerController:CheckRopeEntry(dt)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() or self.SdfRopeActiveAttempt then return end
    local pawn = UGCGameSystem.GetLocalPlayerPawn()
    if not UE.IsValid(pawn) then return end
    local grounded,landed,groundZ = TrackRopeGround(self,pawn)
    if grounded == nil then return end
    -- 落地帧补查，避免最后一段下落短于扫描间隔。
    self.RopeScanTime = (self.RopeScanTime or 0) - dt
    if not landed and self.RopeScanTime > 0 then return end
    self.RopeScanTime = arrivalCheckInterval
    local actor = self:FindRopeToAttach(pawn,not grounded or landed,groundZ)
    pawn.RopePath = {pawn.RopePath[#pawn.RopePath]}
    if not actor then return end
    local game = UGCGameSystem.GetGameState()
    local net = UE.IsValid(game) and game.YX_RPCComponent
    if not UE.IsValid(net) then return end
    local serial = actor.SdfRopeInfo.serial
    local axis,direction = RopeEntryAxis(self,pawn)
    self.RopeExcluded[serial] = {actor=actor,axis=axis}
    net:SendToServerWithKey("C2S_RopeInput","begin",serial,0,direction)
end

function UGCPlayerController:HandleRopeInput(action,serial,attempt,direction)
    if not UGCGameSystem.IsServer() then return end
    if direction ~= 0 and direction ~= 1 and direction ~= -1 then return end
    if type(serial) ~= "number" or serial ~= serial then return end
    local arrival = self.SdfRopeArrival
    if action == "move" then
        local rise = self.SdfRopeRise
        if arrival and rise and arrival.serial == serial and arrival.attempt == attempt
            and not rise.bStopped and UE.IsValid(arrival.pawn) then
            rise.direction = direction
            arrival.pawn:SetRopeClimbing(true,direction)
        end
        return
    end
    if action == "release" then
        if arrival and arrival.serial == serial and arrival.attempt == attempt then
            self:ReleaseSdfRopeArrival(arrival)
        end
        return
    end
    if arrival or self.SdfRopeFall or action ~= "begin" then return end
    local actor = self:GetSdfRopeActor(serial)
    if not actor then
        self:ReportSdfRopeHold(serial,"rope_unavailable")
        return
    end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not UE.IsValid(pawn) or not Rope.DistanceIfReachable(actor,pawn,pawn.bCarryingEgg,pawn.RopePath) then
        self:ReportSdfRopeHold(serial,"out_of_range")
        return
    end
    local movement = pawn.STCharacterMovement
    if not UE.IsValid(movement) or (not movement:IsMovingOnGround()
        and not (movement:IsFalling() and Rope.CanAttachFromAir(actor,pawn.RopeLastGroundZ))) then
        self:ReportSdfRopeHold(serial,"out_of_range")
        return
    end
    local landing, reason = Rope.FindLanding(actor,pawn)
    if not landing then
        self:ReportSdfRopeHold(serial,reason)
        local widgetManager = self.YXWidgetMangerComponent
        if UE.IsValid(widgetManager) then
            local message = reason == "collision_pending" and "地形正在更新，请稍后再试"
                or "返程范围内没有安全落点"
            widgetManager:ShowTipsUI_Server(message)
        end
        return
    end
    self:BeginSdfRopeArrival(serial,pawn,landing,actor.SdfRopeTerrain,actor:K2_GetActorLocation(),direction)
end

-- 仅供返程交互使用，客户端和专服分别释放本端的到达检查。
function UGCPlayerController:ClearSdfRopeArrival()
    if self.SdfRopeArrivalTimer then UGCGameSystem.ClearTimer(self,self.SdfRopeArrivalTimer) end
    self.SdfRopeArrival, self.SdfRopeArrivalTimer, self.SdfRopeArrivalDelegate = nil,nil,nil
end

-- 仅供返程交互使用。安排客户端竖直上升，到位后再传送到落点。
function UGCPlayerController:BeginSdfRopeArrival(serial,pawn,landing,terrain,ropePosition,direction)
    if not UGCGameSystem.IsServer() then return end
    self.SdfRopeAttempt = (self.SdfRopeAttempt or 0)+1
    local start = pawn:K2_GetActorLocation()
    local arrival = {serial=serial,attempt=self.SdfRopeAttempt,
        pawn=pawn,terrain=terrain,start=start,landing=landing}
    self.SdfRopeArrival = arrival
    self.SdfRopeArrivalTimer, self.SdfRopeArrivalDelegate = UGCGameSystem.SetTimer(self,function()
        self:UpdateSdfRopeArrival(arrival)
    end,arrivalCheckInterval,true)
    if not self.SdfRopeArrivalTimer then
        self:AbortSdfRopeArrival(arrival,"arrival_timer_unavailable")
        return
    end

    self:BeginSdfRopeRise(arrival.serial,arrival.attempt,landing.Z,terrain,ropePosition.X,ropePosition.Y,direction)
    if not self:IsLocalController() then
        UnrealNetwork.CallUnrealRPC(self,self,"RPC_BeginSdfRopeRise",arrival.serial,
            arrival.attempt,landing.Z,terrain,ropePosition.X,ropePosition.Y,direction)
    end
end

-- 仅供返程交互使用，悬停不限时，仅检查异常中断。
function UGCPlayerController:UpdateSdfRopeArrival(arrival)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if pawn ~= arrival.pawn or not self:GetSdfRopeActor(arrival.serial) or self:IsSdfRopePawnDead(pawn) then
        self:AbortSdfRopeArrival(arrival,"interrupted")
        return
    end
end

-- 仅供返程交互使用，被打断时中止上升并恢复输入。
function UGCPlayerController:AbortSdfRopeArrival(arrival,reason,position)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    self:ClearSdfRopeArrival()
    self:NotifySdfRopeRiseEnd(arrival.attempt,position)
    self:ReportSdfRopeHold(arrival.serial,reason)
end

-- 仅供返程交互使用。松手后由服务端决定直接结束还是进入脱困下落。
function UGCPlayerController:ReleaseSdfRopeArrival(arrival)
    if not UGCGameSystem.IsServer() then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if pawn ~= arrival.pawn or self:IsSdfRopePawnDead(pawn) then
        self:AbortSdfRopeArrival(arrival,"interrupted")
        return
    end
    local location = pawn:K2_GetActorLocation()
    if not Rope.CapsuleIntersectsTerrain(arrival.terrain,pawn,location) then
        self:AbortSdfRopeArrival(arrival,"released",location)
        return
    end

    self:ClearSdfRopeArrival()
    local fall = self:BeginSdfRopeFall(arrival.terrain)
    if not fall then
        self:FinishSdfRopeFall(arrival,pawn,true)
        return
    end
    fall.arrival = arrival
    fall.deadline = KismetSystemLibrary.GetGameTimeInSeconds(self) + ropeRiseMargin
        + math.max(0,location.Z-arrival.start.Z)/ropeFallGraceSpeed
    if not self:IsLocalController() then
        UnrealNetwork.CallUnrealRPC(self,self,"RPC_BeginSdfRopeFall",arrival.terrain,arrival.attempt)
    end
end

-- 仅供返程交互使用。传送后复核实际位置和体素净空。
function UGCPlayerController:TryTeleportSdfRopePawn(pawn,terrain,landing)
    if not UGCGameSystem.IsServer() then return end
    UGCPlayerControllerSystem.TeleportTo(self,landing.X,landing.Y,landing.Z)
    local position = pawn:K2_GetActorLocation()
    local errorSquared = (position.X-landing.X)^2 + (position.Y-landing.Y)^2 + (position.Z-landing.Z)^2
    if errorSquared <= 25 and not Rope.CapsuleIntersectsTerrain(terrain,pawn,position) then return position end
end

-- 仅供返程交互使用。脱困失败时先尝试起爬点，未落稳再搜索备用落点。
function UGCPlayerController:FinishSdfRopeFall(arrival,pawn,bFallback)
    if not UGCGameSystem.IsServer() then return end
    self:ClearSdfRopeRise()
    local position
    if bFallback then
        local start = arrival.start
        if not Rope.CapsuleIntersectsTerrain(arrival.terrain,pawn,start) then
            position = self:TryTeleportSdfRopePawn(pawn,arrival.terrain,start)
        end
        if not position then
            local actor = self:GetSdfRopeActor(arrival.serial)
            local landing = actor and Rope.FindLanding(actor,pawn,arrival.landing)
            if landing then position = self:TryTeleportSdfRopePawn(pawn,arrival.terrain,landing) end
        end
    end
    local bFallbackApplied = position ~= nil
    position = position or pawn:K2_GetActorLocation()
    local bClear = bFallbackApplied or not Rope.CapsuleIntersectsTerrain(arrival.terrain,pawn,position)
    self:NotifySdfRopeRiseEnd(arrival.attempt,bClear and position or nil)
    if not bClear then self:ReportSdfRopeHold(arrival.serial,"release_fallback_blocked") end
end

-- 仅供返程交互使用，到位或超时后传送并恢复输入；绳索保留到区域刷新。
function UGCPlayerController:CompleteSdfRopeArrival(arrival,reason)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    local pawn, actor = UGCGameSystem.GetPlayerPawnByPlayerController(self), self:GetSdfRopeActor(arrival.serial)
    if pawn ~= arrival.pawn or self:IsSdfRopePawnDead(pawn) or not UE.IsValid(actor) then
        self:AbortSdfRopeArrival(arrival,"interrupted")
        return
    end
    local landing, landingReason = Rope.FindLanding(actor,pawn,arrival.landing)
    if not landing then
        self:ReportSdfRopeHold(arrival.serial,landingReason)
        self:ReleaseSdfRopeArrival(arrival)
        return
    end
    local position = self:TryTeleportSdfRopePawn(pawn,arrival.terrain,landing)
    if not position then
        self:ReportSdfRopeHold(arrival.serial,"landing_not_applied")
        self:ReleaseSdfRopeArrival(arrival)
        return
    end
    self:ClearSdfRopeArrival()
    self:NotifySdfRopeRiseEnd(arrival.attempt,position)
    NewGuide.Notify("returned",actor,tonumber(UGCGameSystem.GetPlayerKeyByPlayerController(self)))
    local sound = UE.IsValid(actor) and actor.ReturnSound
    local soundPath = UE.IsValid(sound) and UGCObjectUtility.GetObjectPathName(sound)
    if reason == "rise_blocked" then self:ReportSdfRopeHold(arrival.serial,reason) end
    if soundPath then UnrealNetwork.CallUnrealRPC(self,self,"RPC_PlaySdfRopeReturnSound",soundPath) end
end

-- 仅供返程交互使用，通知本端结束上升并恢复移动输入。
function UGCPlayerController:NotifySdfRopeRiseEnd(attempt,position)
    if not UGCGameSystem.IsServer() then return end
    self:ClearSdfRopeRise()
    if self:IsLocalController() then return end
    if position then
        UnrealNetwork.CallUnrealRPC(self,self,"RPC_EndSdfRopeRise",attempt,position.X,position.Y,position.Z)
    else
        UnrealNetwork.CallUnrealRPC(self,self,"RPC_EndSdfRopeRise",attempt)
    end
end

-- 为既有返程和引导线调用保留入口。
function UGCPlayerController:IsSdfRopePawnDead(pawn)
    return self:IsGameplayPawnDead(pawn)
end

-- 按 PawnState.Dead 标签判断死亡，供区域指引和玩家交互复用。
function UGCPlayerController:IsGameplayPawnDead(pawn)
    if not UE.IsValid(pawn) then return true end
    if DeadTag == nil then DeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead") end
    if DeadTag == nil or not UGCGameplayTagSystem.IsValidTag(DeadTag) then return false end
    return UGCPersistEffectSystem.HasDynamicState(pawn,DeadTag)
end

-- S2C：开始返程上升，由客户端锁定移动并驱动竖直位移。
function UGCPlayerController:RPC_BeginSdfRopeRise(serial,attempt,targetZ,terrain,ropeX,ropeY,direction)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() then return end
    self:BeginSdfRopeRise(serial,attempt,targetZ,terrain,ropeX,ropeY,direction)
end

-- S2C：按服务端世界坐标结束返程，避免依赖客户端未解析的区块移动基座。
function UGCPlayerController:RPC_EndSdfRopeRise(attempt,x,y,z)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() or self.SdfRopeActiveAttempt ~= attempt then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if x and UE.IsValid(pawn) and pawn == self.SdfRopeFlightPawn then
        local movement = pawn.STCharacterMovement
        if UE.IsValid(movement) then movement:StopMovementImmediately() end
        pawn:K2_SetActorLocation(Vector.New(x,y,z),false,nil,true)
    end
    self:ClearSdfRopeRise()
end

-- 仅供返程交互使用，进入上升状态并锁定移动输入（双端各自驱动）。
function UGCPlayerController:BeginSdfRopeRise(serial,attempt,targetZ,terrain,ropeX,ropeY,direction)
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not UE.IsValid(pawn) then return end
    local movement = pawn.STCharacterMovement
    if UE.IsValid(movement) then
        movement:StopMovementImmediately()
        movement:SetMovementMode(EMovementMode.MOVE_Flying,0)
    end
    pawn.RopePath = nil
    pawn.RopeLastGroundZ, pawn.RopeWasAirborne = nil, nil
    self.SdfRopeActiveAttempt, self.SdfRopeFlightPawn = attempt,pawn
    local startZ = pawn:K2_GetActorLocation().Z
    pawn:K2_SetActorLocation(Vector.New(ropeX,ropeY,startZ),false,nil,true)
    local rise = {serial=serial,attempt=attempt,targetZ=targetZ,terrain=terrain,direction=direction,
        bounds=Rope.CreateRiseBounds(terrain,pawn),plannedZ=startZ,lastZ=startZ,
        lastUpdateAt=KismetSystemLibrary.GetGameTimeInSeconds(self)}
    self.SdfRopeRise, self.SdfRopeRiseStats = rise,rise
    pawn:SetRopeClimbing(true,direction)
    -- 保留原始移动输入，只禁掉飞行模式本身产生的位移。
    if UE.IsValid(movement) then
        rise.maxFlySpeed = movement.MaxFlySpeed
        movement.MaxFlySpeed = 0
    end
    if not UGCGameSystem.IsServer() then
        local entry = self.RopeExcluded and self.RopeExcluded[serial]
        rise.axis = entry and entry.axis or RopeEntryAxis(self,pawn)
        rise.jumpHeld = RopeJumpPressed(pawn)
    end
end

-- S2C：服务端确认嵌入之后，客户端也用原有的角色重力下落。
function UGCPlayerController:RPC_BeginSdfRopeFall(terrain,attempt)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() or self.SdfRopeActiveAttempt ~= attempt then return end
    self:BeginSdfRopeFall(terrain)
end

-- 仅供返程交互使用。只在当前角色上临时忽略目标地形的区块，其他碰撞仍生效。
function UGCPlayerController:BeginSdfRopeFall(terrain)
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not UE.IsValid(pawn) then return end
    local state = UE.IsValid(terrain) and terrain.SdfRuntime
    local capsule, movement = pawn.CapsuleComponent, pawn.STCharacterMovement
    if not state or not UE.IsValid(capsule) or not UE.IsValid(movement) then return end
    local ignored = capsule:CopyArrayOfMoveIgnoreActors()
    local alreadyIgnored, added = {}, {}
    for _, actor in ipairs(ignored or {}) do alreadyIgnored[actor] = true end
    for _, target in pairs(state.targets) do
        local actor = target.actor
        if UE.IsValid(actor) and not alreadyIgnored[actor] then
            capsule:IgnoreActorWhenMoving(actor,true)
            added[#added+1] = actor
        end
    end
    self.SdfRopeRise = nil
    self.SdfRopeFall = {pawn=pawn,capsule=capsule,ignored=added}
    pawn:SetRopeClimbing(false)
    movement:StopMovementImmediately()
    movement:SetMovementMode(EMovementMode.MOVE_Falling,0)
    return self.SdfRopeFall
end

-- 仅供返程交互使用，离开体素后恢复角色碰撞和移动输入。
function UGCPlayerController:ClearSdfRopeRise()
    local fall, pawn, stats = self.SdfRopeFall, self.SdfRopeFlightPawn, self.SdfRopeRiseStats
    self.SdfRopeRise, self.SdfRopeFall, self.SdfRopeRiseStats = nil,nil,nil
    if UE.IsValid(pawn) then pawn:SetRopeClimbing(false) end
    self.SdfRopeActiveAttempt, self.SdfRopeFlightPawn = nil, nil
    local movement = UE.IsValid(pawn) and pawn.STCharacterMovement
    if stats and stats.maxFlySpeed and movement and UE.IsValid(movement) then movement.MaxFlySpeed = stats.maxFlySpeed end
    if movement and UE.IsValid(movement) and movement.MovementMode == EMovementMode.MOVE_Flying then
        movement:SetMovementMode(EMovementMode.MOVE_Falling,0)
    end
    if fall and UE.IsValid(fall.capsule) then
        for _, actor in ipairs(fall.ignored) do
            if UE.IsValid(actor) then fall.capsule:IgnoreActorWhenMoving(actor,false) end
        end
    end
end

-- 仅供 Pawn Tick 使用，服务端确认胶囊脱离体素后才解除下落状态。
function UGCPlayerController:UpdateSdfRopeFall(fall)
    if not UGCGameSystem.IsServer() then return end
    local pawn, arrival = UGCGameSystem.GetPlayerPawnByPlayerController(self), fall.arrival
    if pawn ~= fall.pawn or self:IsSdfRopePawnDead(pawn) then
        self:NotifySdfRopeRiseEnd(arrival.attempt)
        return
    end
    local location = pawn:K2_GetActorLocation()
    if not Rope.CapsuleIntersectsTerrain(arrival.terrain,pawn,location) then
        self:FinishSdfRopeFall(arrival,pawn,false)
    elseif location.Z <= arrival.start.Z or KismetSystemLibrary.GetGameTimeInSeconds(self) >= fall.deadline then
        self:FinishSdfRopeFall(arrival,pawn,true)
    end
end

function UGCPlayerController:OnRopeAction(action,isRelease)
    if UGCGameSystem.IsServer() then return end
    local rise = self.SdfRopeRise
    if rise and action == EInputActionType.InputAction_Jump and not isRelease then
        rise.jumpRequested = true
    end
end

function UGCPlayerController:UpdateRopeInput(rise,pawn)
    if UGCGameSystem.IsServer() then return end
    local jump = RopeJumpPressed(pawn)
    local release = rise.jumpRequested or (jump and not rise.jumpHeld)
    rise.jumpHeld = jump
    local x,y,touched = ReadRopeInput(self,pawn)
    local direction = RopeDirection(rise.axis,x,y,touched)
    if not release and direction == rise.direction then return end
    local game = UGCGameSystem.GetGameState()
    local net = UE.IsValid(game) and game.YX_RPCComponent
    if not UE.IsValid(net) then return end
    if release then
        rise.bStopped = true
        pawn:SetRopeClimbing(false)
        net:SendToServerWithKey("C2S_RopeInput","release",rise.serial,rise.attempt,0)
        return
    end
    rise.direction = direction
    pawn:SetRopeClimbing(true,direction)
    net:SendToServerWithKey("C2S_RopeInput","move",rise.serial,rise.attempt,direction)
end

function UGCPlayerController:UpdateSdfRopeRise(dt)
    local fall = self.SdfRopeFall
    if fall then
        self:UpdateSdfRopeFall(fall)
        return
    end
    local rise = self.SdfRopeRise
    if not rise then
        if UGCGameSystem.IsServer() then
            local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
            if UE.IsValid(pawn) then TrackRopeGround(self,pawn) end
        else
            self:CheckRopeEntry(dt)
        end
        return
    end
    if rise.bStopped then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not UE.IsValid(pawn) or pawn ~= self.SdfRopeFlightPawn then
        self:ClearSdfRopeRise()
        return
    end
    local now = KismetSystemLibrary.GetGameTimeInSeconds(self)
    local deltaSeconds = math.max(0,now-rise.lastUpdateAt)
    rise.lastUpdateAt = now
    if not UGCGameSystem.IsServer() then self:UpdateRopeInput(rise,pawn) end
    if rise.bStopped then return end
    if rise.direction == 0 then
        rise.lastDirection = 0
        return
    end
    local location = pawn:K2_GetActorLocation()
    rise.lastZ = location.Z
    if rise.lastDirection ~= rise.direction then
        rise.plannedZ = location.Z
        rise.lastDirection = rise.direction
    end
    local z = rise.plannedZ + rise.direction*ropeRiseSpeed*deltaSeconds
    if rise.direction > 0 then z = math.min(z,rise.targetZ) end
    local distance = z-location.Z
    local bBlocked = false
    if distance*rise.direction > 0 then
        if not rise.bounds then rise.bounds = Rope.CreateRiseBounds(rise.terrain,pawn) end
        local bNearTerrain = Rope.RiseMayTouchTerrain(rise.bounds,location,distance)
        if bNearTerrain and not Rope.HasCurrentRiseCollision(rise.terrain,rise.bounds,location,distance) then
            return
        end

        pawn:K2_SetActorLocation(Vector.New(location.X,location.Y,z),true,nil,false)
        local after = pawn:K2_GetActorLocation()
        rise.lastZ = after.Z
        bBlocked = (z-after.Z)*rise.direction > ropeRiseTolerance
        if bBlocked then
            if bNearTerrain then
                if Rope.CapsuleIntersectsTerrain(rise.terrain,pawn,after) then
                    pawn:K2_SetActorLocation(location,false,nil,true)
                    rise.lastZ = pawn:K2_GetActorLocation().Z
                end
            end
        end
    end
    rise.plannedZ = bBlocked and rise.lastZ or z
    if rise.direction < 0 then
        if bBlocked and UGCGameSystem.IsServer() and self.SdfRopeArrival then
            self:ReleaseSdfRopeArrival(self.SdfRopeArrival)
        end
        return
    end
    if not bBlocked and rise.lastZ+ropeRiseTolerance < rise.targetZ then return end
    -- 客户端先碰到顶部时仍须接收反向和跳跃输入，结束由服务端确认。
    if not UGCGameSystem.IsServer() then return end
    local arrival = self.SdfRopeArrival
    if arrival then self:CompleteSdfRopeArrival(arrival,bBlocked and "rise_blocked" or "server_arrived") end
end

-- S2C：仅在完成传送的客户端播放音效。
function UGCPlayerController:RPC_PlaySdfRopeReturnSound(soundPath)
    if UGCGameSystem.IsServer() then return end
    local sound = UE.LoadObject(soundPath)
    if UE.IsValid(sound) then UGCSoundManagerSystem.PlaySound2D(sound) end
end

function UGCPlayerController:OnLeaveRunningMachine()
    self.LeaveRunningMachineDelegate:Broadcast()
end

-- ==================== 背包 V2 初始物品 ====================
-- 背包组件由 GamePart 在玩家进场时动态创建，早于它发物品必然取不到组件
function UGCPlayerController:OnBackpackGamePartLoaded(_, GamePartName, PlayerController)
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

function UGCPlayerController:AddStarterBackpackItem()
    if self.bStarterItemGranted then return end
    self.bStarterItemGranted = true
    local Added = UGCBackpackSystemV2.AddItemV2(self, 8310001, 1)
    ugcprint("[YXBackpack] 初始物品发放结果=" .. tostring(Added))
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
                local convertedValue = autoConvertType(parts[i])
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

-- ⭐ 蛋相关 GM 测试工具（仅服务端执行）⭐
-- 类路径与 YXEggComponent / BP_SpawnEggArea_Base 内的配置保持一致
UGCPlayerController.EggAreaClassPath = 'Asset/Blueprint/YXBlueprint/Egg/BP_SpawnEggArea_Base.BP_SpawnEggArea_Base_C'
UGCPlayerController.EggClassPath = 'Asset/Blueprint/YXBlueprint/Egg/BP_Egg_Base.BP_Egg_Base_C'
UGCPlayerController.EggTablePath = 'Asset/Data/Table/YX_EggTable.YX_EggTable'

-- 按类路径取场景内全部 Actor（类加载失败返回 nil）
local function GetAllActorsByClassPath(ClassPath)
    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(ClassPath))
    if Class == nil then
        ugcprint("[GM] 加载类失败: " .. ClassPath)
        return nil
    end

    return UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), Class)
end

-- GM：让所有蛋点位重新按 AreaID 生成一次蛋；AreaID 为空表示全部点位
-- 点位自身是刷新语义：生成新的同时清掉上一轮还留在点位上的蛋，重复执行不会叠加
function UGCPlayerController:GM_SpawnEggAreas(AreaID)
    if not UGCGameSystem.IsServer() then return end

    local Areas = GetAllActorsByClassPath(self.EggAreaClassPath)
    if Areas == nil then return end

    local FilterAreaID = tonumber(AreaID)
    local Count = 0
    for _, Area in ipairs(Areas) do
        if UGCObjectUtility.IsObjectValid(Area) then
            if FilterAreaID == nil or (tonumber(Area.AreaID) or 0) == FilterAreaID then
                if Area:SpawnEggByAreaID() ~= nil then
                    Count = Count + 1
                end
            end
        end
    end

    ugcprint("[GM] 蛋点位生成完成，共生成 " .. Count .. " 个蛋（AreaID=" .. tostring(FilterAreaID or "全部") .. "）")
end

-- GM：销毁场景内所有蛋（清场测试用）
function UGCPlayerController:GM_ClearEggs()
    if not UGCGameSystem.IsServer() then return end

    local Eggs = GetAllActorsByClassPath(self.EggClassPath)
    if Eggs == nil then return end

    local Count = 0
    for _, Egg in ipairs(Eggs) do
        if UGCObjectUtility.IsObjectValid(Egg) then
            UGCActorComponentUtility.DestroyActor(Egg)   -- EndPlay 里会自己清掉孵化计时器
            Count = Count + 1
        end
    end

    ugcprint("[GM] 已销毁蛋数量=" .. Count)
end

-- GM：打印蛋表全部行（排查点位 AreaID / 权重是否配置到位）
function UGCPlayerController:GM_DumpEggTable()
    if not UGCGameSystem.IsServer() then return end

    local TableData = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(self.EggTablePath))
    if TableData == nil then
        ugcprint("[GM] 加载蛋表失败: " .. self.EggTablePath)
        return
    end

    local RowCount = 0
    for RowName, Row in pairs(TableData) do
        RowCount = RowCount + 1
        ugcprint(string.format("[GM][蛋表] 行=%s AreaID=%s TypeID=%s DropWeight=%s Rarity=%s Weight=%s Name=%s TreasurePath=%s",
            tostring(RowName),
            tostring(Row.AreaID),
            tostring(Row.TypeID or Row.ID),
            tostring(Row.DropWeight),
            tostring(Row.Rarity),
            tostring(Row.Weight),
            tostring(Row.Name),
            tostring(Row.TreasurePath)))
    end

    ugcprint("[GM] 蛋表行数=" .. RowCount)
end

function UGCPlayerController:GM_SpawnCrowd()
    if not UGCGameSystem.IsServer() then return end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not UGCObjectUtility.IsObjectValid(Pawn) or not UGCObjectUtility.IsObjectValid(Pawn.CapsuleComponent) then
        ugcprint("[GM] SpawnCrowd 失败，找不到玩家或胶囊组件")
        return
    end

    local Forward = VectorHelper.ToLuaTable(Pawn:GetActorForwardVector())
    Forward.Z = 0
    local Location = VectorHelper.Add(Pawn:K2_GetActorLocation(), VectorHelper.MulNumber(VectorHelper.Normalize(Forward), 300))
    Location.Z = Location.Z - Pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()

    local Lineup = {}
    for Index = 1, 5 do
        Lineup[Index] = "Test_SpecialCharacter"
    end
    -- 保持 Crowd 零旋转，人物朝向由各自的 Position 决定。
    local Crowd = UGCGameSystem.UGCRequire("Script.Art.Room.Crowd")
    local Actor = Crowd.SpawnCrowd(Location, VectorHelper.RotZero(), Lineup)
    ugcprint("[GM] SpawnCrowd " .. (Actor and "成功 " or "失败 ") .. VectorHelper.ToString(Location))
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
---@param Value number|nil 面板速度（绝对值或负数增量），不传只打印
---@return boolean 需要转发服务端为 true（本机已处理完或参数非法为 false）
function UGCPlayerController:SetPanelSpeed(Value)
    -- 不带参数：只打印当前值，不转发服务端
    if Value == nil then
        if UGCGameSystem.IsServer() then
            local Comp = self.YXRunningMachineComponent
            if Comp == nil then
                ugcprint("[GM] 本玩家 PC 上没有 YXRunningMachineComponent")
                return false
            end
            local Cur = Comp.PanelSpeed or 0
            local Scale = 0
            if RunningMachineComp ~= nil and RunningMachineComp.CalcSpeedScaleByPanelSpeed ~= nil then
                Scale = RunningMachineComp:CalcSpeedScaleByPanelSpeed(Cur)
            end
            ugcprint(string.format("[GM] 面板速度=%.2f, 倍率=%.4f", Cur, Scale))
        else
            -- 客户端读复制属性（面板速度）与本机 Pawn 属性（倍率）
            local PlayerState = UGCGameSystem.GetLocalPlayerState()
            local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
            local Cur = PlayerState and tonumber(PlayerState.PlayerPanelSpeed) or 0
            local Scale = 0
            if PlayerPawn ~= nil and UGCObjectUtility.IsObjectValid(PlayerPawn) then
                Scale = tonumber(UGCAttributeSystem.GetGameAttributeValue(PlayerPawn, "UGCGeneralMoveSpeedScale")) or 0
            end
            ugcprint(string.format("[GM] 面板速度=%.2f, 倍率=%.4f", Cur, Scale))
        end
        return false
    end

    local Target = tonumber(Value)
    if Target == nil then
        ugcprint("[GM] 无效的面板速度: " .. tostring(Value)
            .. "（用法: SetPanelSpeed [面板速度绝对值 | 负数增量]，不带参数只打印）")
        return false
    end

    if not self:HasAuthority() then
        -- 客户端只做校验，实际改值转发服务端
        return true
    end

    local Comp = self.YXRunningMachineComponent
    if Comp == nil then
        ugcprint("[GM] 设置面板速度失败：本玩家 PC 上没有 YXRunningMachineComponent")
        return false
    end

    -- 负数按「增量」处理（减），非负数按「绝对值」处理（设）
    if Target < 0 then
        Comp:AddPanelSpeed(Target)
    else
        Comp:SetPanelSpeed(Target)
    end
    -- 服务端已执行完，不需要再转发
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
    -- 注册GM_Function中定义的所有命令处理逻辑
    local defaultCommands = {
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
        ["PickEgg"] = function(self, InData)
            if self:HasAuthority() then
                self.YXEggComponent:TryPickEgg()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "PickEgg", InData)
            end
        end,
        ["DropEgg"] = function(self, InData)
            if self:HasAuthority() then
                self.YXEggComponent:TryDropEgg()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DropEgg", InData)
            end
        end,
        ["IncubateEgg"] = function(self, InData)
            if self:HasAuthority() then
                self.YXEggComponent:TryIncubateEgg()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "IncubateEgg", InData)
            end
        end,
        -- 蛋点位生成测试：SpawnEggArea [AreaID]，不带参数刷全部点位
        ["SpawnEggArea"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_SpawnEggAreas(InData and InData[1])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SpawnEggArea", InData)
            end
        end,
        -- 蛋清场测试：销毁场景内所有蛋
        ["ClearEggs"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_ClearEggs()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "ClearEggs", InData)
            end
        end,
        -- 蛋表内容打印（排查配置用）
        ["DumpEggTable"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_DumpEggTable()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DumpEggTable", InData)
            end
        end,
        ["SpawnCrowd"] = function(self, InData)
            if UGCGameSystem.IsServer() then
                self:GM_SpawnCrowd()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SpawnCrowd", InData)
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
    }


    for commandName, func in pairs(defaultCommands) do
        self:RegisterGMCommandEx(commandName, func)
    end

end

return UGCPlayerController
