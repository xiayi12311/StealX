-- 客户端引导会话。只有完成请求进入服务端，等待、分支与贴图均留在本端。
local Session = {}
local Delegate = require("common.Delegate")
local Graph = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideGraph")
local Routing = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideRouting")
local Completion = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideCompletion")
local Markers = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideMarkers")
local Monitor = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideMonitor")

function Session.Log(route,message)
    if route.bEnableGuideLog == false then return end
    ugcprint(string.format("[WorldGuide] %s %s",tostring(route.RegisteredGuideId or route.GuideId),message))
end

-- 仅本模块使用。切换跨层提示时先撤下上一条。
function Session.Hint(s,edge)
    if s.hint == edge or not s.routing then return end
    local old,g = s.hint,s.routing.graph
    s.hint = edge
    if not UE.IsValid(s.route) or not g then return end
    if old then s.route:OnWorldGuideTransition(s.pawn,old.kind,g.nodes[old.from],g.nodes[old.to],false) end
    if edge then s.route:OnWorldGuideTransition(s.pawn,edge.kind,g.nodes[edge.from],g.nodes[edge.to],true) end
end

-- 仅本模块使用。切换活跃与暂停频率时只保留一个定时器。
function Session.Schedule(s,interval)
    if UGCGameSystem.IsServer() then return end
    local ctrl = s.controller
    if s.timer and s.interval == interval then return end
    if s.timer then UGCGameSystem.ClearTimer(ctrl,s.timer) end
    s.interval = interval
    s.timer,s.delegate = UGCGameSystem.SetTimer(ctrl,function()
        if UE.IsValid(ctrl) and ctrl.WorldGuide == s then Session.Refresh(ctrl,s) end
    end,interval,true)
end

function Session.Stop(ctrl,bCompleted)
    if UGCGameSystem.IsServer() then return end
    local s = ctrl.WorldGuide
    if not s then return end
    ctrl.WorldGuide = nil
    if s.monitor then s.monitor:Destroy() end
    if s.timer then UGCGameSystem.ClearTimer(ctrl,s.timer) end
    s.timer,s.delegate = nil,nil
    if s.completion.event then
        s.completion.event:Remove(Session.OnCompleted,ctrl)
        s.completion.event = nil
    end
    Session.Hint(s,nil)
    if s.rendering then Markers.Release(s.rendering) end
    local r = s.route
    if UE.IsValid(r) and not r.bGuideRetired then
        if bCompleted and not r.bRepeatable and r.bDestroyAfterComplete then
            r:DisableWorldGuideEntry()
        elseif s.bExternalGoal then
            r:ShowWorldGuideGoal(r:ResolveWorldGuideGoal(s.pawn))
        end
        if s.completion.runId then Session.Log(r,(bCompleted and "completed run=" or "stopped run=")..s.completion.runId) end
    end
end

-- 外部触发器可取消本地玩家当前的引导。取消不提交到达，也不消耗一次性路线。
function Session.CancelCurrent(pawn)
    if UGCGameSystem.IsServer() then return false end
    local ctrl=UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(ctrl) or not ctrl.WorldGuide or (pawn and pawn~=ctrl.WorldGuide.pawn) then return false end
    Session.Stop(ctrl)
    return true
end

-- 仅本模块使用。先读取对应快照，再订阅同一个对象，销毁时用原委托解绑。
function Session.Subscribe(s)
    local source = s.completion.source
    source.WorldGuideCompletedChanged = source.WorldGuideCompletedChanged or Delegate.New()
    s.completion.event = source.WorldGuideCompletedChanged
    s.completion.event:Add(Session.OnCompleted,s.controller)
end

-- 仅本模块使用。首份私有快照决定启动轮次，后续回调只核对当前会话。
function Session.OnCompleted(ctrl)
    if UGCGameSystem.IsServer() then return end
    local s = ctrl.WorldGuide
    if not s then return end
    if s.state == "AwaitingPrivate" and ctrl.WorldGuidePrivateCompleted ~= nil then
        Session.Stop(ctrl)
        Session.Start(ctrl,s.route,s.pawn,s.options)
    elseif Completion.IsCompleted(s) then
        Session.Stop(ctrl,true)
    end
end

function Session.Pause(s,reason)
    if UGCGameSystem.IsServer() then return end
    -- 首份快照之前只有启动意图。目标丢失时撤销它，后续由新目标重新启动。
    if s.state=="AwaitingPrivate" then
        if reason=="waiting_for_target" then Session.Stop(s.controller) end
        return
    end
    local routing = s.routing
    if s.state == "Paused" and s.reason == reason then return end
    Session.Hint(s,nil)
    Markers.Release(s.rendering)
    s.rendering.drawReason,s.rendering.bDisplayed = nil,false
    Routing.Pause(routing,reason)
    s.state,s.reason = "Paused",reason
    if s.completion.runId then Session.Log(s.route,"paused "..reason.." run="..s.completion.runId) end
    if reason == "waiting_for_target" then
        if s.timer then UGCGameSystem.ClearTimer(s.controller,s.timer) end
        s.timer,s.delegate,routing.goal,s.options = nil,nil,nil,nil
        s.route:ShowWorldGuideGoal(nil)
        if s.monitor then s.monitor:Flush() end
        return
    end
    Session.Schedule(s,math.max(0.1,s.route.RangeCheckInterval))
end

-- 仅本模块使用。跳跃、落地和跨层接入共用此判定。
function Session.Grounded(pawn)
    local movement = pawn.STCharacterMovement or pawn.CharacterMovement
    return UE.IsValid(movement) and movement:IsMovingOnGround()
end

-- 仅本模块使用。过渡期间保留会话与完成订阅。出口必须在本层、进入半径且连续落稳。
function Session.Transition(s,feet,now)
    local routing = s.routing
    local edge,g,r = routing.transition,routing.graph,s.route
    local a,b = g.nodes[edge.from],g.nodes[edge.to]
    local bGround = Session.Grounded(s.pawn)
    local radius = r.TransitionExitRadiusCm
    if bGround and Routing.InLayer(routing,feet,b) and Graph.DistanceXYSq(feet,b)<=radius*radius then
        routing.landedAt = routing.landedAt or now
        if now-routing.landedAt >= r.LandingConfirmTime then
            Session.Hint(s,nil)
            routing.transition,routing.previous,routing.landedAt = nil,nil,nil
            routing.floorId = g.floors[edge.to]
            if not Routing.SetPath(routing,routing.findPath(g,edge.to),1) then
                Session.Pause(s,"exit_blocked")
                return true
            end
            s.state = "Active"
            Session.Log(r,"transition_exit "..edge.kind)
            return false
        end
    else
        routing.landedAt = nil
        local bAtStart = bGround and Routing.InLayer(routing,feet,a)
        if not bAtStart then Session.Hint(s,nil) end
        local back = math.max(routing.arrival*1.5,r.TransitionHintRadiusCm or 200)
        if bAtStart and Graph.DistanceXYSq(feet,a)>back*back then
            Session.Hint(s,nil)
            s.state,routing.transition,routing.previous = "Active",nil,nil
            Routing.SetPath(routing,routing.findPath(g,edge.from),1)
            return false
        end
    end
    if now-routing.transitionTime >= math.max(0.1,r.TransitionTimeout) then Session.Pause(s,"transition_timeout") end
    return true
end

-- 仅本模块使用。沿已选路径推进，遇到跨层入口时转入过渡状态。
function Session.Advance(s,feet,now)
    local routing = s.routing
    local path,r = routing.path,s.route
    while routing.first < #path do
        local i = routing.first
        local edge = path.edges[i]
        local bCross = edge and edge.kind ~= "Walk"
        if bCross and r.bShowTransitionHint and Routing.InLayer(routing,feet,path[i])
            and Graph.DistanceXYSq(feet,path[i]) <= r.TransitionHintRadiusCm*r.TransitionHintRadiusCm then
            Session.Hint(s,edge)
        else
            Session.Hint(s,nil)
        end
        -- 直达射线仍被挡时，在出口前停住，避免到点半径提前越过拐角。
        if routing.bTraceGoal and routing.bTail and i==#path-1 and routing.autoConnection
            and routing.autoConnection.feet and not routing.autoConnection.bDirect then break end
        if not Graph.Reached(routing.previous,feet,path[i],routing.arrival,routing.height) then break end
        if bCross then
            s.state,routing.transition,routing.transitionTime,routing.landedAt = "Transition",edge,now,nil
            Markers.Release(s.rendering)
            Session.Log(r,"transition_enter "..edge.kind)
            return false
        end
        Routing.Advance(routing)
    end
    return true
end

-- 仅本模块使用。支持随对象移动及失效后重试。保留原始锚点供服务端校验，贴图只读取固定边的地面缓存。
function Session.RefreshGoal(s,now)
    local routing = s.routing
    local r = s.route
    if routing.goal and (not s.bDynamicGoal or not r.bFollowGoalActor) then return true end
    if now < (s.nextGoal or 0) then return routing.goal ~= nil end
    s.nextGoal = now + math.max(0.05,r.GoalRefreshInterval)
    local goal = r:ResolveWorldGuideGoal(s.pawn,s.options)
    if not goal then
        routing.goal = nil
        r:ShowWorldGuideGoal(nil)
        if r.GoalInvalidPolicy == "Wait" or r.GoalInvalidPolicy == "Complete" then
            -- 消失本身不能证明已拾取。Complete 由权威业务调用 CompleteWorldGuide。
            Session.Pause(s,"missing_goal")
        else
            Session.Stop(s.controller)
        end
        return false
    end
    local threshold = r.GoalMoveThreshold
    if routing.goal then
        local movedSq = Graph.DistanceSq(routing.goal,goal)
        if movedSq==0 or movedSq<threshold*threshold then return true end
    end
    if Routing.MoveGoal(routing,goal) then Session.Hint(s,nil) end
    r:ShowWorldGuideGoal(goal)
    return true
end

-- 仅供本模块使用。绑定一次，关闭的指标直接使用原函数。
function Session.ConfigureDisplay(s)
    local m,view = s.monitor,s.rendering
    view.sample = PerformanceMonitor.Bind(m,"sample",Graph.Sample)
    view.draw = PerformanceMonitor.Bind(m,"draw",Markers.Draw)
    view.ground = PerformanceMonitor.Bind(m,"ground",Markers.Surface)
    view.place = PerformanceMonitor.Bind(m,"place",Markers.Place)
    view.applyBrush = PerformanceMonitor.Bind(m,"bind",Markers.ApplyBrush)
    view.setupPool = PerformanceMonitor.Bind(m,"pool",Markers.SetupPool)
    view.loadClass = PerformanceMonitor.Bind(m,"load",UGCObjectUtility.LoadClass)
    view.spawnActor = PerformanceMonitor.Bind(m,"spawn",UGCActorComponentUtility.SpawnActor)
end

-- 仅本模块使用。结合路径版本与移动距离决定是否重绘。
function Session.Draw(s,feet,now)
    if UGCGameSystem.IsServer() then return end
    local routing = s.routing
    local rendering = s.rendering
    local r = s.route
    if r.bShowDebugRoute and routing.graph and now >= (rendering.nextDebug or 0) then
        rendering.nextDebug = now+0.5
        rendering.debugColor = rendering.debugColor or KismetMathLibrary.MakeColor(1,0.82,0,1)
        for _,e in ipairs(routing.graph.edges) do
            if e.kind=="Walk" then
                UGCDebugSystem.DrawDebugArrow(routing.graph.nodes[e.from],routing.graph.nodes[e.to],rendering.debugColor,0.55)
            end
        end
    end
    if rendering.displayRadius <= 0 then return end
    -- 路径版本变化时强制重绘，显示池释放后清除绘制记录。静止时仍检查到达、暂停和接入。
    if routing.pathVersion == rendering.pathVersion and rendering.lastDraw and rendering.drawReason~="waiting_for_ui" and rendering.drawReason~="waiting_for_display_class" then
        local movedSq = Graph.DistanceSq(rendering.lastDraw,feet)
        local threshold = r.MinRefreshDistance or 30
        if movedSq==0 or movedSq<threshold*threshold then
            if not rendering.drawReason then
                if not rendering.bDisplayed or UE.IsValid(rendering.actor) then return end
            elseif rendering.drawReason=="outside_display_radius" or now-rendering.lastDrawTime<0.5 then
                return
            end
        end
    end
    rendering.lastDraw,rendering.lastDrawTime,rendering.pathVersion = feet,now,routing.pathVersion
    local layout = rendering.layout
    local budget = math.min(rendering.displayRadius,layout.spacing*layout.maxCount)
    local samples = rendering.sample(feet,routing.path,routing.first,layout.spacing,budget,layout.maxCount)
    local count,reason = rendering.draw(rendering,samples,feet)
    if rendering.drawReason ~= reason or (not rendering.bDisplayed and count>0) then
        Session.Log(r,string.format("displayed=%d run=%d baked=%d reason=%s source=%s",
            count,s.completion.runId,rendering.bakedCount or 0,reason or "ok",rendering.markerResource or "none"))
    end
    rendering.drawReason,rendering.bDisplayed = reason,count>0
end

-- 仅本模块使用。启动、目标变更和定时刷新共用同一入口。
function Session.Refresh(ctrl,s)
    if UGCGameSystem.IsServer() or ctrl.WorldGuide ~= s then return end
    local routing = s.routing
    local rendering = s.rendering
    local pawn,r = s.pawn,s.route
    if not UE.IsValid(r) or not r.bGuideEnabled or not UE.IsValid(pawn) or not UE.IsValid(s.game)
        or UGCGameSystem.GetLocalPlayerPawn() ~= pawn or ctrl:IsGameplayPawnDead(pawn) then
        Session.Stop(ctrl)
        return
    end
    if Completion.IsCompleted(s) then Session.Stop(ctrl,true) return end
    if s.reason=="waiting_for_target" and not routing.goal then return end
    local now = UGCGameSystem.GetTimeSeconds(pawn)
    if s.monitor then s.monitor:TryFlush(now) end
    if not Session.RefreshGoal(s,now) then return end
    local feet = Completion.GetFeet(pawn)
    local options = s.options
    if options and options.ShouldPause then
        local pause = options.ShouldPause(pawn,feet,routing.goal,routing.height,options)
        if ctrl.WorldGuide ~= s then return end
        if pause then Session.Pause(s,pause) return end
    end
    if routing.transition and Session.Transition(s,feet,now) then return end
    local bGrounded = Session.Grounded(pawn)
    if not bGrounded then
        -- 保留起跳前的地面标记。超高只收起一次，落地再选路，避免跨过的节点被判定为到达。
        if rendering.visibleCount and rendering.visibleCount>0 and not Routing.WithinAirHeight(routing,feet) then
            rendering.draw(rendering,{},feet)
        end
        if routing.autoConnection then routing.autoConnection.feet=nil end
        rendering.lastDraw,routing.previous,routing.lastSearch,routing.branch = nil,nil,nil,nil
        -- 启动请求也可能来自跳跃中的玩家。只保留低频检查，不在空中接入。
        if not s.timer then Session.Pause(s,"airborne") end
        return
    end
    local bPaused = s.state=="Paused"
    -- 错层或短暂离地不应解除超距后的恢复半径限制。
    local limit = s.bWaitingForRange and s.resume or s.range
    local oldPath=routing.path
    local bOk,reason = Routing.Update(routing,feet,now,limit)
    if not bOk then
        if reason=="out_of_range" and r.OutOfRangePolicy=="Stop" then
            Session.Log(r,"cancelled out_of_range")
            Session.Stop(ctrl)
        else
            if reason=="out_of_range" then s.bWaitingForRange=true end
            Session.Pause(s,reason)
        end
        return
    end
    s.bWaitingForRange = false
    if not oldPath then
        routing.previous,s.state,s.reason = nil,"Active",nil
        Session.Schedule(s,math.max(0.03,r.RefreshInterval))
        Session.Log(r,(bPaused and "resumed run=" or "active run=")..s.completion.runId)
    end
    if not Session.Advance(s,feet,now) then return end
    routing.previous = feet
    if Routing.InLayer(routing,feet,routing.goal) then
        Completion.TryReach(s,feet,routing.goal,now)
    end
    if ctrl.WorldGuide == s then Session.Draw(s,feet,now) end
end

-- 仅本模块使用。先校验新目标，再替换已有会话的目标。
function Session.ValidateTarget(route,pawn,options)
    if options then
        if type(options) ~= "table" then return nil,"invalid_options" end
        if options.ShouldPause and type(options.ShouldPause) ~= "function" then return nil,"invalid_pause" end
        if options.GoalActor and options.GoalLocation then return nil,"conflicting_goals" end
        local p = options.GoalLocation
        if p and (type(p.X)~="number" or type(p.Y)~="number" or type(p.Z)~="number") then
            return nil,"invalid_goal_location"
        end
        if options.GoalComponentName and not options.GoalActor then return nil,"missing_goal_actor" end
    end
    local goal = route:ResolveWorldGuideGoal(pawn,options)
    if not goal and route.GoalInvalidPolicy ~= "Wait" and route.GoalInvalidPolicy ~= "Complete" then
        return nil,"missing_goal"
    end
    return goal
end

-- 仅本模块使用。重新指定目标后重新接入，清空上一目标的超距状态。
function Session.SetTarget(s,options,goal)
    local routing = s.routing
    local r = s.route
    Session.Hint(s,nil)
    s.options,s.bWaitingForRange = options,false
    s.nextGoal,s.completion.nextGoalRequestAt = nil,nil
    s.bExternalGoal = options ~= nil and (options.GoalActor ~= nil or options.GoalLocation ~= nil)
    local actor = options and options.GoalActor or nil
    if not s.bExternalGoal and (r.GoalMode=="Actor" or r.GoalMode=="Component") then actor=r.GoalActor end
    s.bDynamicGoal = (options and options.GoalActor ~= nil) or
        (not s.bExternalGoal and (r.GoalMode=="Actor" or r.GoalMode=="Component" or r.GoalMode=="External"))
    Routing.SetTarget(routing,goal,actor,s.bExternalGoal or s.bDynamicGoal)
    r:ShowWorldGuideGoal(goal)
end

function Session.UpdateTarget(s,options)
    if UGCGameSystem.IsServer() then return false end
    if not s.completion.runId then return Session.Start(s.controller,s.route,s.pawn,options) end
    local goal,reason = Session.ValidateTarget(s.route,s.pawn,options)
    if reason then return false,reason end
    Session.SetTarget(s,options,goal)
    Session.Refresh(s.controller,s)
    return s.controller.WorldGuide==s
end

function Session.Start(ctrl,r,pawn,options)
    if UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(ctrl) or not UE.IsValid(pawn) or pawn ~= UGCGameSystem.GetLocalPlayerPawn()
        or ctrl ~= UGCGameSystem.GetLocalPlayerController() or ctrl:IsGameplayPawnDead(pawn)
        or not UE.IsValid(r) or not r.bGuideEnabled or r.bGuideRetired then return false,"invalid_start" end
    local active = ctrl.WorldGuide
    if active and active.completion.runId and active.route==r and active.pawn==pawn and not Completion.IsCompleted(active) then
        if options then return Session.UpdateTarget(active,options) end
        return true,active.completion.runId
    end
    local s = {controller=ctrl,route=r,pawn=pawn,state="Starting"}
    local bReady,reason = Completion.Begin(s)
    if not bReady then
        -- 先到的进盒或业务事件只留启动意图。收到首份私有快照后按真实轮次启动。
        if reason=="private_pending" then
            Session.Stop(ctrl)
            s.state,s.options = "AwaitingPrivate",options
            ctrl.WorldGuide = s
            Session.Subscribe(s)
            return true
        end
        Session.Log(r,"start_skipped "..reason)
        if reason=="completed" and r.bDestroyAfterComplete then r:DisableWorldGuideEntry() end
        return false,reason
    end
    local goal
    goal,reason = Session.ValidateTarget(r,pawn,options)
    if reason then Session.Log(r,"start_failed "..reason) return false,reason end
    s.routing = {route=r,pawn=pawn}
    s.routing.bTryDirect = r.JoinMode=="Direct" or r.GoalJoinMode=="Direct"
    s.monitor = Monitor.New(s)
    -- 出生就在起点盒内时，先启动的路线负责请求，管理器和后续路线复用同一结果。
    if not s.game.WorldGuideDisplayLoad and r.PathDisplayRadiusCm>0 then
        s.game.WorldGuideDisplayLoad = Markers.PreloadDisplay(s.game,Monitor.StartPreload(s.game,r))
    end
    local build = PerformanceMonitor.Bind(s.monitor,"build",r.ReadWorldGuideGraph)
    s.routing.baseGraph,reason = build(r)
    if not s.routing.baseGraph and not s.routing.bTryDirect then
        if s.monitor then s.monitor:Destroy() end
        Session.Log(r,"start_failed "..tostring(reason))
        return false,reason
    end
    s.routing.monitor = s.monitor
    s.rendering = {route=r,controller=ctrl,game=s.game,surface=r.GuideSurface}
    Session.ConfigureDisplay(s)
    Routing.Configure(s.routing)
    s.rendering.layout = r.GuideMarkerLayout or Markers.ReadMarkerLayout(r)
    s.rendering.displayRadius,s.routing.height,s.routing.arrival = r.PathDisplayRadiusCm,r.HeightTolerance,r.ArrivalRadius
    s.range = math.max(0,r.GuideRadiusCm)
    s.resume = math.max(0,math.min(s.range,r.ResumeRadiusCm))
    if s.range > 0 and (s.resume <= 0 or s.resume >= s.range) then
        s.resume = s.range*0.85
        Session.Log(r,"resume_radius_adjusted "..s.resume)
    end
    Session.Stop(ctrl)
    Session.SetTarget(s,options,goal)
    ctrl.WorldGuide = s
    Session.Subscribe(s)
    Session.Refresh(ctrl,s)
    return ctrl.WorldGuide==s,s.completion.runId
end

return Session
