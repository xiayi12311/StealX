-- 客户端引导会话。只有完成请求进入服务端，等待、分支与贴图均留在本端。
local Display = {}
local Delegate = require("common.Delegate")
local Graph = UGCGameSystem.UGCRequire("Script.Common.WorldGuideGraph")
local Routing = UGCGameSystem.UGCRequire("Script.Common.WorldGuideRouting")
local Completion = UGCGameSystem.UGCRequire("Script.Common.WorldGuideCompletion")
local Markers = UGCGameSystem.UGCRequire("Script.UI.WorldGuideMarkers")
local Monitor = UGCGameSystem.UGCRequire("Script.Common.WorldGuideMonitor")

function Display.Log(route,message)
    if route.bEnableGuideLog == false then return end
    ugcprint(string.format("[WorldGuide] %s %s",tostring(route.RegisteredGuideId or route.GuideId),message))
end

function Display.Hint(s,edge)
    if s.hint == edge then return end
    local old,g = s.hint,s.graph
    s.hint = edge
    if not UE.IsValid(s.route) or not g then return end
    if old then s.route:OnWorldGuideTransition(s.pawn,old.kind,g.nodes[old.from],g.nodes[old.to],false) end
    if edge then s.route:OnWorldGuideTransition(s.pawn,edge.kind,g.nodes[edge.from],g.nodes[edge.to],true) end
end

-- 仅本模块使用。切换活跃与暂停频率时只保留一个定时器。
function Display.Schedule(s,interval)
    if UGCGameSystem.IsServer() then return end
    local ctrl = s.controller
    if s.timer and s.interval == interval then return end
    if s.timer then UGCGameSystem.ClearTimer(ctrl,s.timer) end
    s.interval = interval
    s.timer,s.delegate = UGCGameSystem.SetTimer(ctrl,function()
        if UE.IsValid(ctrl) and ctrl.WorldGuide == s then Display.Refresh(ctrl,s) end
    end,interval,true)
end

function Display.Stop(ctrl,bCompleted)
    if UGCGameSystem.IsServer() then return end
    local s = ctrl.WorldGuide
    if not s then return end
    ctrl.WorldGuide = nil
    if s.monitor then Monitor.Flush(s.monitor) end
    if s.timer then UGCGameSystem.ClearTimer(ctrl,s.timer) end
    s.timer,s.delegate = nil,nil
    if s.completionEvent then
        s.completionEvent:Remove(Display.OnCompleted,ctrl)
        s.completionEvent = nil
    end
    Display.Hint(s,nil)
    Markers.Release(s)
    local r = s.route
    if UE.IsValid(r) and not r.bGuideRetired then
        if bCompleted and not r.bRepeatable and r.bDestroyAfterComplete then
            r:DisableWorldGuideEntry()
        elseif s.bExternalGoal then
            r:ShowWorldGuideGoal(r:ResolveWorldGuideGoal(s.pawn))
        end
        if s.runId then Display.Log(r,(bCompleted and "completed run=" or "stopped run=")..s.runId) end
    end
end

-- 外部触发器可取消本地玩家当前的引导。取消不提交到达，也不消耗一次性路线。
function Display.CancelCurrent(pawn)
    if UGCGameSystem.IsServer() then return false end
    local ctrl=UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(ctrl) or not ctrl.WorldGuide or (pawn and pawn~=ctrl.WorldGuide.pawn) then return false end
    Display.Stop(ctrl)
    return true
end

-- 仅本模块使用。先读取对应快照，再订阅同一个对象，销毁时用原委托解绑。
function Display.Subscribe(s)
    local source = s.completionSource
    source.WorldGuideCompletedChanged = source.WorldGuideCompletedChanged or Delegate.New()
    s.completionEvent = source.WorldGuideCompletedChanged
    s.completionEvent:Add(Display.OnCompleted,s.controller)
end

-- 仅本模块使用。首份私有快照决定启动轮次，后续回调只核对当前会话。
function Display.OnCompleted(ctrl)
    if UGCGameSystem.IsServer() then return end
    local s = ctrl.WorldGuide
    if not s then return end
    if s.state == "AwaitingPrivate" and ctrl.WorldGuidePrivateCompleted ~= nil then
        Display.Stop(ctrl)
        Display.Start(ctrl,s.route,s.pawn,s.options)
    elseif Completion.IsCompleted(s) then
        Display.Stop(ctrl,true)
    end
end

function Display.Pause(s,reason)
    if s.state == "Paused" and s.reason == reason then return end
    Display.Hint(s,nil)
    Markers.Release(s)
    s.drawReason,s.bDisplayed = nil,false
    s.path,s.lastDraw,s.previous,s.transition,s.branch,s.floorId = nil,nil,nil,nil,nil,nil
    s.lastSearch,s.bDirect = nil,false
    if s.autoConnection and reason~="blocked_no_exit" then s.autoConnection.feet=nil end
    s.state,s.reason = "Paused",reason
    if s.runId then Display.Log(s.route,"paused "..reason.." run="..s.runId) end
    if reason == "waiting_for_target" then
        if s.timer then UGCGameSystem.ClearTimer(s.controller,s.timer) end
        s.timer,s.delegate,s.goal,s.options,s.ropeRadiusSq = nil,nil,nil,nil,nil
        s.route:ShowWorldGuideGoal(nil)
        if s.monitor then Monitor.Flush(s.monitor,nil,"pause") end
        return
    end
    Display.Schedule(s,math.max(0.1,s.route.RangeCheckInterval))
end

-- 仅本模块使用。跳跃、落地和跨层接入共用此判定。
function Display.Grounded(pawn)
    local movement = pawn.STCharacterMovement or pawn.CharacterMovement
    return UE.IsValid(movement) and movement:IsMovingOnGround()
end

-- 过渡期间保留会话与完成订阅。出口必须在本层、进入半径且连续落稳。
function Display.Transition(s,feet,now)
    local edge,g,r = s.transition,s.graph,s.route
    local a,b = g.nodes[edge.from],g.nodes[edge.to]
    local bGround = Display.Grounded(s.pawn)
    local radius = r.TransitionExitRadiusCm
    if bGround and Routing.InLayer(s,feet,b) and Graph.DistanceXYSq(feet,b)<=radius*radius then
        s.landedAt = s.landedAt or now
        if now-s.landedAt >= r.LandingConfirmTime then
            Display.Hint(s,nil)
            s.transition,s.previous,s.landedAt = nil,nil,nil
            s.floorId = g.floors[edge.to]
            if not Routing.SetPath(s,Monitor.Measure(s.monitor and s.monitor.path,Graph.Path,g,edge.to),1) then
                Display.Pause(s,"exit_blocked")
                return true
            end
            s.state = "Active"
            Display.Log(r,"transition_exit "..edge.kind)
            return false
        end
    else
        s.landedAt = nil
        local bAtStart = bGround and Routing.InLayer(s,feet,a)
        if not bAtStart then Display.Hint(s,nil) end
        local back = math.max(s.arrival*1.5,r.TransitionHintRadiusCm or 200)
        if bAtStart and Graph.DistanceXYSq(feet,a)>back*back then
            Display.Hint(s,nil)
            s.state,s.transition,s.previous = "Active",nil,nil
            Routing.SetPath(s,Monitor.Measure(s.monitor and s.monitor.path,Graph.Path,g,edge.from),1)
            return false
        end
    end
    if now-s.transitionTime >= math.max(0.1,r.TransitionTimeout) then Display.Pause(s,"transition_timeout") end
    return true
end

function Display.Advance(s,feet,now)
    local path,r = s.path,s.route
    while s.first < #path do
        local i = s.first
        local edge = path.edges[i]
        local bCross = edge and edge.kind ~= "Walk"
        if bCross and r.bShowTransitionHint and Routing.InLayer(s,feet,path[i])
            and Graph.DistanceXYSq(feet,path[i]) <= r.TransitionHintRadiusCm*r.TransitionHintRadiusCm then
            Display.Hint(s,edge)
        else
            Display.Hint(s,nil)
        end
        -- 直达射线仍被挡时，在出口前停住，避免到点半径提前越过拐角。
        if s.bTraceGoal and s.bTail and i==#path-1 and s.autoConnection
            and s.autoConnection.feet and not s.autoConnection.bDirect then break end
        if not Graph.Reached(s.previous,feet,path[i],s.arrival,s.height) then break end
        if bCross then
            s.state,s.transition,s.transitionTime,s.landedAt = "Transition",edge,now,nil
            Markers.Release(s)
            Display.Log(r,"transition_enter "..edge.kind)
            return false
        end
        local id = path.ids[i]
        if id then s.floorId = s.graph.floors[id] end
        s.first,s.branch,s.lastDraw,s.lastSearch = i+1,nil,nil,nil
    end
    return true
end

-- 支持随对象移动及失效后重试。保留原始锚点供服务端校验，贴图只读取固定边的地面缓存。
function Display.RefreshGoal(s,now)
    local r = s.route
    if s.goal and (not s.bDynamicGoal or not r.bFollowGoalActor) then return true end
    if now < (s.nextGoal or 0) then return s.goal ~= nil end
    s.nextGoal = now + math.max(0.05,r.GoalRefreshInterval)
    local goal = r:ResolveWorldGuideGoal(s.pawn,s.options)
    if not goal then
        s.goal = nil
        r:ShowWorldGuideGoal(nil)
        if r.GoalInvalidPolicy == "Wait" or r.GoalInvalidPolicy == "Complete" then
            -- 消失本身不能证明已拾取。Complete 由权威业务调用 CompleteWorldGuide。
            Display.Pause(s,"missing_goal")
        else
            Display.Stop(s.controller)
        end
        return false
    end
    local threshold = r.GoalMoveThreshold
    if s.goal then
        local movedSq = Graph.DistanceSq(s.goal,goal)
        if movedSq==0 or movedSq<threshold*threshold then return true end
    end
    s.goal,s.lastDraw = goal,nil
    r:ShowWorldGuideGoal(goal)
    local distance = r.GoalRepathDistance
    if not s.lastPlanGoal or not Routing.InLayer(s,s.lastPlanGoal,goal)
        or Graph.DistanceSq(s.lastPlanGoal,goal) >= distance*distance then
        Display.Hint(s,nil)
        s.path,s.bRepath,s.transition,s.previous,s.floorId = nil,true,nil,nil,nil
    elseif s.path then
        if s.bTail or s.bDirect then
            s.path[#s.path] = goal
        elseif Graph.DistanceSq(s.exit,goal)>1 then
            s.path[#s.path+1],s.bTail = goal,true
        end
    end
    return true
end

function Display.Draw(s,feet,now)
    if UGCGameSystem.IsServer() then return end
    local r = s.route
    if r.bShowDebugRoute and s.graph and now >= (s.nextDebug or 0) then
        s.nextDebug = now+0.5
        s.debugColor = s.debugColor or KismetMathLibrary.MakeColor(1,0.82,0,1)
        for _,e in ipairs(s.graph.edges) do
            if e.kind=="Walk" then
                UGCDebugSystem.DrawDebugArrow(s.graph.nodes[e.from],s.graph.nodes[e.to],s.debugColor,0.55)
            end
        end
    end
    if s.displayRadius <= 0 then return end
    -- 路径、目标或显示池改变时由对应入口清空 lastDraw。静止时仍检查到达、暂停和接入。
    if s.lastDraw and s.drawReason~="waiting_for_ui" and s.drawReason~="waiting_for_display_class" then
        local movedSq = Graph.DistanceSq(s.lastDraw,feet)
        local threshold = r.MinRefreshDistance or 30
        if movedSq==0 or movedSq<threshold*threshold then
            if not s.drawReason then
                if not s.bDisplayed or UE.IsValid(s.actor) then return end
            elseif s.drawReason=="outside_display_radius" or now-s.lastDrawTime<0.5 then
                return
            end
        end
    end
    s.lastDraw,s.lastDrawTime = feet,now
    local stat = s.monitor and s.monitor.draw
    local started = stat and stat.clock()
    local layout = s.layout
    local budget = math.min(s.displayRadius,layout.spacing*layout.maxCount)
    local sample = s.monitor and s.monitor.sample
    local sampling = sample and sample.clock()
    local samples = Graph.Sample(feet,s.path,s.first,layout.spacing,budget,layout.maxCount)
    if sample then sample:Record(sampling) end
    local count,reason = Markers.Draw(s,samples,feet)
    if stat then stat:Record(started) end
    if s.drawReason ~= reason or (not s.bDisplayed and count>0) then
        Display.Log(r,string.format("displayed=%d run=%d baked=%d reason=%s source=%s",
            count,s.runId,s.bakedCount or 0,reason or "ok",s.markerResource or "none"))
    end
    s.drawReason,s.bDisplayed = reason,count>0
end

function Display.Refresh(ctrl,s)
    if UGCGameSystem.IsServer() or ctrl.WorldGuide ~= s then return end
    local pawn,r = s.pawn,s.route
    if not UE.IsValid(r) or not r.bGuideEnabled or not UE.IsValid(pawn) or not UE.IsValid(s.game)
        or UGCGameSystem.GetLocalPlayerPawn() ~= pawn or ctrl:IsGameplayPawnDead(pawn) then
        Display.Stop(ctrl)
        return
    end
    if Completion.IsCompleted(s) then Display.Stop(ctrl,true) return end
    if s.reason=="waiting_for_target" and not s.goal then return end
    local now = UGCGameSystem.GetTimeSeconds(pawn)
    if s.monitor then Monitor.Flush(s.monitor,now) end
    if not Display.RefreshGoal(s,now) then return end
    local feet = Completion.GetFeet(pawn)
    -- 绳底只收起箭头。先处理交互和上升，再检查路线范围，传送成功由专服结算。
    if s.ropeRadiusSq then
        if ctrl.SdfRopeActiveAttempt and ctrl.SdfRopeFlightPawn==pawn then
            Display.Pause(s,"rope_rise")
            return
        end
        if Routing.InLayer(s,feet,s.goal) and Graph.DistanceXYSq(feet,s.goal)<=s.ropeRadiusSq then
            Display.Pause(s,"rope_interaction")
            return
        end
    end
    if s.transition and Display.Transition(s,feet,now) then return end
    local bGrounded = Display.Grounded(pawn)
    if not bGrounded then
        -- 保留起跳前的地面标记。超高只收起一次，落地再选路，避免跨过的节点被判定为到达。
        if s.visibleCount and s.visibleCount>0 and not Routing.WithinAirHeight(s,feet) then
            Markers.Draw(s,{},feet)
        end
        if s.autoConnection then s.autoConnection.feet=nil end
        s.lastDraw,s.previous,s.lastSearch,s.branch = nil,nil,nil,nil
        -- 启动请求也可能来自跳跃中的玩家。只保留低频检查，不在空中接入。
        if not s.timer then Display.Pause(s,"airborne") end
        return
    end
    local bPaused = s.state=="Paused"
    -- 错层或短暂离地不应解除超距后的恢复半径限制。
    local limit = s.bWaitingForRange and s.resume or s.range
    local oldPath=s.path
    local bOk,reason = Routing.Update(s,feet,now,limit)
    if not bOk then
        if reason=="out_of_range" and r.OutOfRangePolicy=="Stop" then
            Display.Log(r,"cancelled out_of_range")
            Display.Stop(ctrl)
        else
            if reason=="out_of_range" then s.bWaitingForRange=true end
            Display.Pause(s,reason)
        end
        return
    end
    s.bWaitingForRange = false
    if not oldPath then
        s.previous,s.state,s.reason = nil,"Active",nil
        Display.Schedule(s,math.max(0.03,r.RefreshInterval))
        Display.Log(r,(bPaused and "resumed run=" or "active run=")..s.runId)
    end
    if not Display.Advance(s,feet,now) then return end
    s.previous = feet
    if Routing.InLayer(s,feet,s.goal) then
        Completion.TryReach(s,feet,s.goal,now)
    end
    if ctrl.WorldGuide == s then Display.Draw(s,feet,now) end
end

function Display.ValidateTarget(route,pawn,options)
    if options then
        if type(options) ~= "table" then return nil,"invalid_options" end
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
function Display.SetTarget(s,options,goal)
    local r = s.route
    Display.Hint(s,nil)
    s.options,s.goal,s.bWaitingForRange = options,goal,false
    local radius = options and tonumber(options.RopeRadiusCm)
    s.ropeRadiusSq = radius and radius>0 and radius*radius or nil
    s.bExternalGoal = options ~= nil and (options.GoalActor ~= nil or options.GoalLocation ~= nil)
    local previousActor = s.goalActor
    s.goalActor = options and options.GoalActor or nil
    if not s.bExternalGoal and (r.GoalMode=="Actor" or r.GoalMode=="Component") then s.goalActor=r.GoalActor end
    s.bDynamicGoal = (options and options.GoalActor ~= nil) or
        (not s.bExternalGoal and (r.GoalMode == "Actor" or r.GoalMode == "Component" or r.GoalMode == "External"))
    -- 业务快照的 GoalLocation 也是动态终点，固定节点路线仍按原图处理。
    s.bTraceGoal = r.GoalJoinMode=="Auto" and (s.bExternalGoal or s.bDynamicGoal)
        and s.selection.blocked~=nil
    -- 射线会忽略目标本身。同坐标换 Actor 时，端点的遮挡结果也要重算。
    if previousActor~=s.goalActor then
        s.autoConnection=nil
    elseif s.autoConnection then
        s.autoConnection.feet=nil
    end
    s.nextGoal,s.nextGoalRequestAt,s.lastPlanGoal,s.transition,s.floorId = nil,nil,nil,nil,nil
    s.path,s.lastDraw,s.previous,s.branch,s.graph,s.bRepath = nil,nil,nil,nil,nil,true
    s.bDirect,s.bTail,s.exit,s.lastSearch = false,false,nil,nil
    r:ShowWorldGuideGoal(goal)
end

function Display.UpdateTarget(s,options)
    if UGCGameSystem.IsServer() then return false end
    if not s.runId then return Display.Start(s.controller,s.route,s.pawn,options) end
    local goal,reason = Display.ValidateTarget(s.route,s.pawn,options)
    if reason then return false,reason end
    Display.SetTarget(s,options,goal)
    Display.Refresh(s.controller,s)
    return s.controller.WorldGuide==s
end

function Display.Start(ctrl,r,pawn,options)
    if UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(ctrl) or not UE.IsValid(pawn) or pawn ~= UGCGameSystem.GetLocalPlayerPawn()
        or ctrl ~= UGCGameSystem.GetLocalPlayerController() or ctrl:IsGameplayPawnDead(pawn)
        or not UE.IsValid(r) or not r.bGuideEnabled or r.bGuideRetired then return false,"invalid_start" end
    local active = ctrl.WorldGuide
    if active and active.runId and active.route==r and active.pawn==pawn and not Completion.IsCompleted(active) then
        if options then return Display.UpdateTarget(active,options) end
        return true,active.runId
    end
    local s = {controller=ctrl,route=r,pawn=pawn,state="Starting"}
    local bReady,reason = Completion.Begin(s)
    if not bReady then
        -- 先到的进盒或业务事件只留启动意图。收到首份私有快照后按真实轮次启动。
        if reason=="private_pending" then
            Display.Stop(ctrl)
            s.state,s.options = "AwaitingPrivate",options
            ctrl.WorldGuide = s
            Display.Subscribe(s)
            return true
        end
        Display.Log(r,"start_skipped "..reason)
        if reason=="completed" and r.bDestroyAfterComplete then r:DisableWorldGuideEntry() end
        return false,reason
    end
    local goal
    goal,reason = Display.ValidateTarget(r,pawn,options)
    if reason then Display.Log(r,"start_failed "..reason) return false,reason end
    s.bTryDirect = r.JoinMode=="Direct" or r.GoalJoinMode=="Direct"
    s.monitor = Monitor.New(s)
    -- 出生就在起点盒内时，先启动的路线负责请求，管理器和后续路线复用同一结果。
    if not s.game.WorldGuideDisplayLoad and r.PathDisplayRadiusCm>0 then
        s.game.WorldGuideDisplayLoad = Markers.PreloadDisplay(s.game,Monitor.StartPreload(s.game,r))
    end
    s.baseGraph,reason = Monitor.Measure(s.monitor and s.monitor.build,r.ReadWorldGuideGraph,r,s.monitor)
    if not s.baseGraph and not s.bTryDirect then
        if s.monitor then Monitor.Flush(s.monitor) end
        Display.Log(r,"start_failed "..tostring(reason))
        return false,reason
    end
    Routing.Configure(s)
    s.layout = r.GuideMarkerLayout or Markers.ReadMarkerLayout(r)
    s.displayRadius,s.height,s.arrival = r.PathDisplayRadiusCm,r.HeightTolerance,r.ArrivalRadius
    s.range = math.max(0,r.GuideRadiusCm)
    s.resume = math.max(0,math.min(s.range,r.ResumeRadiusCm))
    if s.range > 0 and (s.resume <= 0 or s.resume >= s.range) then
        s.resume = s.range*0.85
        Display.Log(r,"resume_radius_adjusted "..s.resume)
    end
    Display.Stop(ctrl)
    Display.SetTarget(s,options,goal)
    ctrl.WorldGuide = s
    Display.Subscribe(s)
    Display.Refresh(ctrl,s)
    return ctrl.WorldGuide==s,s.runId
end

return Display
