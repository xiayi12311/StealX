-- 路线仅在到达时请求专服复核。选路、起点和显示状态都留在客户端。
local Completion = {}

-- 专服只给已离场的玩家留短期重连记录。不复制、不持有 Actor，也不建立常驻定时器。
local reconnectWindow = 300
local reconnectLimit = 64
-- 与 PlayerState 等待存档的上限一致。只在身份未知的控制器上短暂补查。
local identityWait = 10
local identityInterval = 0.5

-- 仅本模块使用。UID 未就绪时只允许同一个 PlayerState 交接，不用 0 匹配其他玩家。
function Completion.PlayerUID(ps)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(ps) then return end
    local uid = tonumber(UGCGameSystem.GetUIDByPlayerState(ps))
    if uid and uid > 0 then return uid end
end

-- 仅本模块使用。先摘掉句柄，防止已排队的旧回调再次触发注册。
function Completion.CancelRestore(ctrl)
    if not UGCGameSystem.IsServer() then return end
    local pending = ctrl.WorldGuidePrivateRestore
    if not pending then return end
    ctrl.WorldGuidePrivateRestore = nil
    if pending.timer then UGCGameSystem.ClearTimer(ctrl,pending.timer) end
end

-- nil 表示尚未决定首轮，空串才是已确认无记录。首份发布后不再用晚到的 UID 覆盖活动轮次。
function Completion.RestorePrivate(ctrl,ps,bArchiveTimeout,onReady)
    if not UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(ctrl) or ctrl.bWorldGuidePrivateReleased then return false end
    if ctrl.WorldGuidePrivateCompleted ~= nil then return true end
    ps = ps or UGCGameSystem.GetPlayerStateByPlayerController(ctrl)
    local uid = Completion.PlayerUID(ps)
    local payload = UE.IsValid(ps) and ps.WorldGuidePrivateSnapshot or nil
    local game = UGCGameSystem.GetGameState()
    local pending = ctrl.WorldGuidePrivateRestore
    if (not uid or not UE.IsValid(game)) and (not payload or payload == "") and not bArchiveTimeout then
        local now = UGCGameSystem.GetTimeSeconds(ctrl)
        if not pending then
            pending = {deadline=now+identityWait, onReady=onReady}
            ctrl.WorldGuidePrivateRestore = pending
            pending.timer,pending.delegate = UGCGameSystem.SetTimer(ctrl,function()
                if not UE.IsValid(ctrl) or ctrl.WorldGuidePrivateRestore ~= pending then return end
                local current = UGCGameSystem.GetPlayerStateByPlayerController(ctrl)
                if Completion.RestorePrivate(ctrl,current) and pending.onReady and UE.IsValid(current) then
                    -- 身份等待超时不等于存档超时，由 PlayerState 自行通知后者。
                    pending.onReady(current,false,ctrl)
                end
            end,identityInterval,true)
            if pending.timer then return false end
        elseif now < pending.deadline then
            if onReady then pending.onReady = onReady end
            return false
        end
    end
    Completion.CancelRestore(ctrl)
    if uid then
        ctrl.WorldGuideReconnectUID = uid
        local waiting = UE.IsValid(game) and game.WorldGuideReconnect
        local record = waiting and waiting[uid]
        if record then
            waiting[uid] = nil
            if (not payload or payload == "") and record.expires > UGCGameSystem.GetTimeSeconds(game) then
                payload = record.payload
                ps.WorldGuidePrivateSnapshot = payload
            end
        end
    end
    ctrl.WorldGuidePrivateCompleted = payload or ""
    return true
end

-- 仅控制器退出时整理，过期或超过容量时优先淘汰旧记录。
function Completion.ReleasePrivate(ctrl)
    if not UGCGameSystem.IsServer() then return end
    ctrl.bWorldGuidePrivateReleased = true
    Completion.CancelRestore(ctrl)
    local payload,uid = ctrl.WorldGuidePrivateCompleted,ctrl.WorldGuideReconnectUID
    if not payload or payload == "" then return end
    -- 同一 PlayerState 直接交接后可能没有新完成。离场只补取身份，不重新读取历史。
    if not uid and UE.IsValid(ctrl) then
        uid = Completion.PlayerUID(UGCGameSystem.GetPlayerStateByPlayerController(ctrl))
    end
    if not uid then return end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return end
    local waiting = game.WorldGuideReconnect or {}
    game.WorldGuideReconnect = waiting
    local now = UGCGameSystem.GetTimeSeconds(game)
    local count,oldest = 0,nil
    for key,record in pairs(waiting) do
        if key == uid or record.expires <= now then
            waiting[key] = nil
        else
            count = count+1
            if not oldest or record.expires < waiting[oldest].expires then oldest = key end
        end
    end
    if count >= reconnectLimit then waiting[oldest] = nil end
    waiting[uid] = {payload=payload,expires=now+reconnectWindow}
end

function Completion.GetKey(route, pawn)
    if not UE.IsValid(route) or not UE.IsValid(pawn) then return nil end
    local id = route.GuideId
    if not id or id == "" then id = UGCObjectUtility.GetObjectName(route) end
    if type(id) ~= "string" or #id > 64 or not id:match("^[%w_%-]+$") then return nil end
    local playerKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn)) or 0
    if playerKey <= 0 then return nil end
    if route.bPublicGuide then return id end
    return id..":"..tostring(playerKey)
end

-- 只在复制串变化时解析一次。旧 |key| 视为已完成第一轮，新串为 |key#轮次@毫秒|。
function Completion.ReadEntries(source)
    local payload = source.WorldGuidePrivateCompleted or source.WorldGuideCompleted or ""
    local cache = source.WorldGuideCompletionCache
    if cache and cache.payload == payload then return cache.entries end
    local entries = {}
    for item in payload:gmatch("[^|]+") do
        local key, version, stamp = item:match("^([%w_:%-]+)#(%d+)@(%d+)$")
        if key then
            entries[key] = {version=tonumber(version), time=tonumber(stamp)/1000, item=item}
        elseif item:match("^[%w_:%-]+$") then
            entries[item] = {version=1, time=0, item=item}
        end
    end
    source.WorldGuideCompletionCache = {payload=payload, entries=entries}
    return entries
end

function Completion.GetVersion(source, key)
    if not key or not UE.IsValid(source) then return 0, 0 end
    local entry = Completion.ReadEntries(source)[key]
    if not entry then return 0, 0 end
    return entry.version, entry.time
end

-- 重复路线沿用服务端完成版本，不让每个客户端各自计数。
function Completion.NextRun(route, pawn)
    local key, game = Completion.GetKey(route, pawn), UGCGameSystem.GetGameState()
    if not key or not UE.IsValid(game) then return nil, "invalid_key_or_game" end
    if route.bGuideEnabled == false then return nil, "disabled" end
    -- 所有权由控制器隔离。私有串只存路线 ID，重连后换 PlayerKey 也能沿用。
    local source = game
    if not route.bPublicGuide then
        source = UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn)
        if not UE.IsValid(source) then return nil,"missing_controller" end
        if source.WorldGuidePrivateCompleted == nil then
            if UGCGameSystem.IsServer() and not source.WorldGuidePrivateRestore then Completion.RestorePrivate(source) end
            if source.WorldGuidePrivateCompleted == nil then return nil,"private_pending",nil,game,source end
        end
        key = key:match("^[^:]+")
    end
    local version, stamp = Completion.GetVersion(source, key)
    if version > 0 then
        if route.bRepeatable == false then return nil, "completed" end
        local cooldown = tonumber(route.RepeatCooldown) or 0
        if cooldown > 0 and game:GetServerWorldTimeSeconds() < stamp + cooldown then
            return nil, "cooldown"
        end
    end
    return version + 1, nil, key, game, source
end

function Completion.IsRouteCompleted(route, pawn)
    local _, reason = Completion.NextRun(route, pawn)
    return reason == "completed" or reason == "cooldown"
end

function Completion.IsCompleted(session)
    local c = session.completion
    return c.runId ~= nil and Completion.GetVersion(c.source,c.key) >= c.runId
end

function Completion.Begin(session)
    if UGCGameSystem.IsServer() then return false, "server" end
    local runId, reason, key, game, source = Completion.NextRun(session.route, session.pawn)
    session.game = game
    session.completion = {source=source}
    if not runId then return false, reason end
    session.completion.runId, session.completion.key = runId, key
    return true
end

function Completion.GetFeet(pawn)
    local p, capsule = pawn:K2_GetActorLocation(), pawn.CapsuleComponent
    local height = UE.IsValid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 88
    return {X=p.X, Y=p.Y, Z=p.Z-height}
end

-- 外部覆盖和启动瞬间冻结的动态目标没有专服位置快照，只能由权威业务确认。
function Completion.CanUsePosition(route)
    local mode = route.CompletionMode or "Box"
    if mode ~= "Box" and mode ~= "Distance" then return false end
    if route.GoalMode == "External" then return false end
    return route.bFollowGoalActor ~= false or (route.GoalMode ~= "Actor" and route.GoalMode ~= "Component")
end

-- 盒中心按各自目标加世界偏移计算。沿用组件旋转和缩放，绝不移动共享碰撞盒。
function Completion.ReadBox(route)
    local box = route.GoalBox
    if not UE.IsValid(box) then return nil end
    local transform = UGCActorComponentUtility.GetSceneComponentWorldTransform(box)
    local center, _, scale = UGCMathUtility.BreakTransform(transform)
    local extent = route.GoalBoxExtent or box:GetUnscaledBoxExtent()
    local x, y, z = extent.X*scale.X, extent.Y*scale.Y, extent.Z*scale.Z
    return {transform=transform, center=center, extent=extent, radiusSq=x*x+y*y+z*z}
end

function Completion.IsInside(route, feet, goal, shape)
    if not feet or not goal then return false end
    local dx, dy, dz = feet.X-goal.X, feet.Y-goal.Y, feet.Z-goal.Z
    local mode = route.CompletionMode or "Box"
    if mode == "Distance" then
        local radius = math.max(0, tonumber(route.CompletionRadius) or 150)
        return dx*dx+dy*dy <= radius*radius and math.abs(dz) <= (tonumber(route.CompletionHeightTolerance) or 100)
    end
    if mode ~= "Box" then return false end
    shape = shape or Completion.ReadBox(route)
    if not shape then return false end
    local offset = route.GoalBoxOffset
    dx, dy, dz = dx-(offset and offset.X or 0), dy-(offset and offset.Y or 0), dz-(offset and offset.Z or 100)
    if dx*dx+dy*dy+dz*dz > shape.radiusSq then return false end
    local c, e = shape.center, shape.extent
    local p = KismetMathLibrary.InverseTransformLocation(shape.transform, Vector.New(c.X+dx,c.Y+dy,c.Z+dz))
    return math.abs(p.X) <= e.X and math.abs(p.Y) <= e.Y and math.abs(p.Z) <= e.Z
end

-- 调用方先排除暂停和跨层。仅本地当前会话可提交，未收到复制确认时允许低频重试。
function Completion.TryReach(session, feet, goal, now)
    if UGCGameSystem.IsServer() then return false end
    local route, pawn, controller = session.route, session.pawn, session.controller
    if not session.completion.runId or session.bExternalGoal or not UE.IsValid(controller) or controller.WorldGuide ~= session
        or not UE.IsValid(route) or route.bGuideEnabled == false or not Completion.CanUsePosition(route) then return false end
    now = now or UGCGameSystem.GetTimeSeconds(controller)
    if now < (session.completion.nextGoalRequestAt or 0) then return false end
    if route.CompletionMode ~= "Distance" and not session.completion.goalBoxShape then
        session.completion.goalBoxShape = Completion.ReadBox(route)
    end
    if not Completion.IsInside(route, feet, goal, session.completion.goalBoxShape) or Completion.IsCompleted(session) then return false end
    if not UE.IsValid(pawn) or controller ~= UGCGameSystem.GetLocalPlayerController()
        or UGCGameSystem.GetPlayerPawnByPlayerController(controller) ~= pawn or controller:IsGameplayPawnDead(pawn) then return false end
    session.completion.nextGoalRequestAt = now + 0.5
    UnrealNetwork.CallUnrealRPC(controller, pawn, "RPC_RequestWorldGuideGoal", route, session.completion.runId)
    return true
end

-- 仅本模块使用。所有来源在写入前核对当前 Pawn 和轮次，位置请求还需重新解析权威目标。
function Completion.Commit(route, pawn, runId, bCheckPosition)
    if not UGCGameSystem.IsServer() then return false, "client" end
    if not UE.IsValid(route) or not route.ResolveWorldGuideGoal or not UE.IsValid(pawn) then return false, "invalid_actor" end
    local controller = UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn)
    if not UE.IsValid(controller) or UGCGameSystem.GetPlayerPawnByPlayerController(controller) ~= pawn
        or controller:IsGameplayPawnDead(pawn) then return false, "invalid_pawn" end
    local expected, reason, key, game, source = Completion.NextRun(route, pawn)
    if not expected then return false, reason end
    if game.WorldGuideRoutes and game.WorldGuideRoutes[route.RegisteredGuideId] ~= route then
        return false, "unregistered_route"
    end
    if runId ~= expected then return false, "stale_run" end
    if bCheckPosition then
        if not Completion.CanUsePosition(route) then return false, "business_only" end
        local goal = route:ResolveWorldGuideGoal(pawn, nil)
        if not goal then return false, "invalid_goal" end
        if not Completion.IsInside(route, Completion.GetFeet(pawn), goal) then return false, "out_of_range" end
    end
    local entries = Completion.ReadEntries(source)
    local ms = math.max(0, math.floor(game:GetServerWorldTimeSeconds()*1000 + 0.5))
    local item = string.format("%s#%d@%d", key, runId, ms)
    entries[key] = {version=runId, time=ms/1000, item=item}
    local encoded = {}
    for _, record in pairs(entries) do encoded[#encoded+1] = record.item end
    local payload = "|"..table.concat(encoded, "|").."|"
    if route.bPublicGuide then
        game.WorldGuideCompleted = payload
    else
        controller.WorldGuidePrivateCompleted = payload
        local ps = UGCGameSystem.GetPlayerStateByPlayerController(controller)
        if UE.IsValid(ps) then
            ps.WorldGuidePrivateSnapshot = payload
            controller.WorldGuideReconnectUID = controller.WorldGuideReconnectUID or Completion.PlayerUID(ps)
        end
    end
    source.WorldGuideCompletionCache.payload = payload
    ugcprint(string.format("[WorldGuide] goal_completed key=%s player=%s run=%d",
        key, tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn)), runId))
    return true
end

function Completion.ReceiveArrival(route, pawn, runId)
    if not UGCGameSystem.IsServer() then return false, "client" end
    return Completion.Commit(route, pawn, runId, true)
end

-- 服务端业务在领取任务时保留 NextRun 返回的轮次，异步回调带回原值。
function Completion.Complete(route, pawn, runId)
    if not UGCGameSystem.IsServer() then return false, "client" end
    return Completion.Commit(route, pawn, runId, false)
end

return Completion
