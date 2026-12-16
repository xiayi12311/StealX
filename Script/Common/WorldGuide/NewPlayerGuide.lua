-- 新手引导只通过本端 GameState 找关卡管理器。模块不持有跨局状态。
local Guide = {}
local Completion = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideCompletion")
local Session = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideSession")

function Guide.Manager()
    local game = UGCGameSystem.GetGameState()
    local manager = UE.IsValid(game) and game.NewPlayerGuide
    if UE.IsValid(manager) then return manager end
end

-- 服务端游戏事件只在有未完成玩家时分发。原有体素进盒委托独立保留。
function Guide.Notify(kind, actor, key)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    local event = UE.IsValid(game) and game.NewPlayerGuideEvents
    if event then event:Broadcast(kind, actor, key) end
end

-- 私有轮次未就绪时，管理器先缓存进盒与拾取事件。异步恢复后再走同一注册入口。
function Guide.Register(ps, bArchiveTimeout, ctrl)
    if not UGCGameSystem.IsServer() then return end
    if not ctrl and UE.IsValid(ps) then ctrl = UGCGameSystem.GetPlayerControllerByPlayerState(ps) end
    if UE.IsValid(ctrl) then
        if ctrl.bWorldGuidePrivateReleased then return end
        Completion.RestorePrivate(ctrl,ps,bArchiveTimeout,Guide.Register)
    end
    local manager = Guide.Manager()
    if manager then manager:RegisterPlayer(ps, bArchiveTimeout) end
end

function Guide.ClearRetry(ctrl)
    if UGCGameSystem.IsServer() then return end
    if ctrl.TutorialRetry then UGCGameSystem.ClearTimer(ctrl,ctrl.TutorialRetry) end
    ctrl.TutorialRetry,ctrl.TutorialRetryDelegate = nil,nil
end

-- 仅本模块使用。控制器、关卡引用、Pawn 到达顺序不同时短暂重试，每次读取最新快照。
function Guide.Retry(ctrl, attempt)
    if UGCGameSystem.IsServer() then return end
    if attempt >= 40 then return end
    local timer,delegate
    timer,delegate = UGCGameSystem.SetTimer(ctrl,function()
        if not UE.IsValid(ctrl) or not timer or ctrl.TutorialRetry ~= timer then return end
        ctrl.TutorialRetry,ctrl.TutorialRetryDelegate = nil,nil
        Guide.Apply(ctrl,attempt+1)
    end,0.15,false)
    ctrl.TutorialRetry,ctrl.TutorialRetryDelegate = timer,delegate
end

-- 仅本模块使用。交互和攀爬只暂停显示，完成仍由服务端返程事件确认。
function Guide.CheckReturnPause(pawn,feet,goal,height,options)
    if UGCGameSystem.IsServer() then return end
    local climbing = pawn.YXRopeClimbingComponent
    if UE.IsValid(climbing) and climbing:IsUsingRope() then return "rope_rise" end
    if math.abs(feet.Z-goal.Z)<=height and (feet.X-goal.X)^2+(feet.Y-goal.Y)^2<=options.ropeRadiusSq then
        return "rope_interaction"
    end
end

-- 从本地控制器读取最新阶段。换 Pawn 时先释放旧会话，包括不带刷新定时器的等待状态。
function Guide.Apply(ctrl, attempt)
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(ctrl) then return end
    Guide.ClearRetry(ctrl)
    local state = ctrl.NewPlayerGuideState
    if type(state) ~= "table" then return end
    local manager = Guide.Manager()
    local step = state.step
    attempt = attempt or 0
    if not manager or ctrl ~= UGCGameSystem.GetLocalPlayerController() then
        Guide.Retry(ctrl,attempt)
        return
    end
    local entry,find,back = manager.EntryRoute,manager.TreasureRoute,manager.ReturnRoute
    local route = step == 1 and find or step == 2 and back or nil
    local pawn = UGCGameSystem.GetLocalPlayerPawn()
    if ctrl.WorldGuide and UE.IsValid(pawn) and ctrl.WorldGuide.pawn ~= pawn then
        Session.Stop(ctrl)
    end
    local active = ctrl.WorldGuide and ctrl.WorldGuide.route
    -- 旧 Pawn 可能仍然存活且归本地控制器。等专服确认的 Pawn 在本地完成接管后再恢复。
    local bAwaitingRespawnPawn = state.respawnRevision ~= nil and (not UE.IsValid(state.pawn) or state.pawn ~= pawn)
    if bAwaitingRespawnPawn and active and (active == entry or active == find or active == back) then
        Session.Stop(ctrl)
        active = nil
    end
    if step == 2 and not state.x and UE.IsValid(back) and active == back then
        back:PauseWorldGuideUntilTarget()
        return
    end
    local desired = step == 0 and entry or (state.x and route)
    if active and active ~= desired and (active == entry or active == find or active == back) then
        Session.Stop(ctrl)
    end
    if step > 0 and UE.IsValid(entry) and not entry.bGuideRetired then entry:DisableWorldGuideEntry() end
    if step == 3 or (step ~= 0 and not state.x) then return end
    local target = step == 0 and entry or route
    if not UE.IsValid(target) then return end
    if bAwaitingRespawnPawn or not target.RegisteredGuideId or not UE.IsValid(pawn)
        or UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn) ~= ctrl
        or UGCGameSystem.GetPlayerPawnByPlayerController(ctrl) ~= pawn
        or (tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn)) or 0) <= 0
        or ctrl:IsGameplayPawnDead(pawn) then
        Guide.Retry(ctrl,attempt)
        return
    end
    if step == 0 then
        -- 出生就在盒中时，BeginOverlap 可能早于本地 Pawn 和存档就绪。
        if not ctrl.WorldGuide and target.bGuideEntryEnabled and UE.IsValid(target.StartBox)
            and UE.IsValid(pawn.CapsuleComponent) and target.StartBox:IsOverlappingComponent(pawn.CapsuleComponent) then
            target:OnWorldGuideEntry(target.StartBox,pawn,pawn.CapsuleComponent)
        end
        return
    end
    local options = {GoalLocation={X=state.x,Y=state.y,Z=state.z}}
    local radius = step == 2 and tonumber(state.ropeRadius)
    if radius and radius>0 then
        options.ShouldPause,options.ropeRadiusSq = Guide.CheckReturnPause,radius*radius
    end
    target:StartWorldGuide(pawn,options)
end

-- 复活后沿用所属控制器上的阶段。其他玩家的 Pawn 不触发本地切线。
function Guide.OnPawnReady(pawn)
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(pawn) then return end
    local ctrl = UGCGameSystem.GetLocalPlayerController()
    local state = UE.IsValid(ctrl) and ctrl.NewPlayerGuideState
    if type(state) ~= "table" or state.step == 3 then return end
    local current = UGCGameSystem.GetLocalPlayerPawn()
    if current == pawn then
        Guide.Apply(ctrl)
    elseif not UE.IsValid(current) or ctrl:IsGameplayPawnDead(current) then
        -- BeginPlay 也会在其他玩家的 Pawn 上执行。归属已明确时不要重置本地重试。
        local owner = UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn)
        if UE.IsValid(owner) and owner ~= ctrl then return end
        local key = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn)) or 0
        local localKey = tonumber(UGCGameSystem.GetLocalPlayerKey()) or 0
        if key > 0 and localKey > 0 and key ~= localKey then return end
        Guide.ClearRetry(ctrl)
        Guide.Retry(ctrl,0)
    end
end

return Guide
