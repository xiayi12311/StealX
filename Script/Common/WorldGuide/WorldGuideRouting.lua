-- 固定路线的几何数据和最短代价由蓝图实例共享。只在客户端重选接入点时按配置做单射线检测。
local Routing = {}
local Graph = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideGraph")

function Routing.InLayer(s,a,b)
    return math.abs(a.Z-b.Z)<=s.height
end

function Routing.Configure(s)
    local r = s.route
    local margin = math.max(0,tonumber(r.CandidateToleranceCm) or 50)
    local movement = math.max(0,tonumber(r.ReselectMoveCm) or 30)
    s.selection = {
        radius=math.max(0,tonumber(r.JoinWidth) or 300),
        height=math.max(0,tonumber(r.DetectionHalfHeightCm) or 200),
        margin=margin, marginSq=margin*margin, movementSq=movement*movement,
        interval=math.max(0.03,r.BranchCheckInterval or 0.5),
        advantage=math.max(0,r.SwitchDistanceAdvantage or 0),
        confirm=math.max(0,r.SwitchConfirmTime or 0),
    }
    -- 只有已选中的路段可放宽高度。改道、暂停后重接仍按检测半高筛选。
    s.selection.keepHeight = math.max(s.selection.height,tonumber(r.KeepHalfHeightCm) or 300)
    if r.bCheckJoinObstacle then
        local lift=tonumber(r.JoinTraceHeightCm) or 80
        local ignored={s.pawn,r}
        -- 会话内复用命中结构，按 Pawn 通道查询，避开旧接口缺失调试参数的异常。
        local hit=UGCObjectUtility.NewStruct("HitResult")
        local channel=ECollisionChannel.ECC_Pawn
        s.selection.blocked=function(a,b)
            if UGCGameSystem.IsServer() then return false end
            -- 目标 Actor 自身的碰撞不应挡住连向它的射线。
            ignored[3] = b==s.goal and s.goalActor and UE.IsValid(s.goalActor) and s.goalActor or nil
            local start=Vector.New(a.X,a.Y,a.Z+lift)
            local finish=Vector.New(b.X,b.Y,b.Z+lift)
            return UGCSceneQueryUtility.QueryByLineWithChannel(hit,r,start,finish,ignored,channel)
        end
        s.selection.blocked = PerformanceMonitor.Bind(s.monitor,"trace",s.selection.blocked)
    end
    s.query = {}
    s.pathVersion = s.pathVersion or 0
    local monitor = s.monitor
    s.selectEdge = PerformanceMonitor.Bind(monitor,"join",Routing.Select)
    s.findPath = PerformanceMonitor.Bind(monitor,"path",Graph.Path)
    s.selectGraph = PerformanceMonitor.Bind(monitor,"exits",Routing.SelectGraph)
    s.crossingGraph = PerformanceMonitor.Bind(monitor,"exits",Routing.CrossingGraph)
end

-- 仅本模块使用。出口到目标的连线按目标位置缓存，false 表示该端点不合格或射线被挡。
function Routing.ExitCost(s,cache,id)
    local saved = cache.costs[id]
    if saved~=nil then return saved end
    local p,goal = s.baseGraph.nodes[id],s.goal
    local cost = false
    if (not cache.allowed or cache.allowed[id]) and id~=s.baseGraph.entry
        and Routing.InLayer(s,p,goal) and Graph.DistanceXYSq(p,goal)<=cache.radiusSq then
        local distanceSq = Graph.DistanceSq(p,goal)
        if distanceSq<=1 or not s.selection.blocked(p,goal) then cost=math.sqrt(distanceSq) end
    end
    cache.costs[id] = cost
    return cost
end

-- 仅本模块使用。只从相交边选出口，按终点到玩家的顺序尝试。双向边共用端点检测。
function Routing.CrossingGraph(s,cache,feet)
    local g = s.baseGraph
    if not g then return nil end
    -- 同一次选路只求交一次。接不上时从下一条继续，不重发玩家射线。
    local hits = cache.hits or Graph.GoalCrossings(g,s.goal,feet,s.selection.height)
    cache.hits = hits
    for i=cache.nextHit,#hits do
        cache.nextHit = i+1
        local edge = hits[i].edge
        local a,b = edge.from,edge.to
        if Graph.DistanceSq(g.nodes[a],s.goal)>Graph.DistanceSq(g.nodes[b],s.goal) then a,b=b,a end
        local ca,cb = Routing.ExitCost(s,cache,a),Routing.ExitCost(s,cache,b)
        if ca or cb then
            cache.bHasExit=true
            local first,second = ca and a or b,ca and cb and b or nil
            if first==cache.first and second==cache.second then return cache.graph end
            local exits = {}
            if ca then exits[a]=ca end
            if cb then exits[b]=cb end
            local graph = Graph.WithGoals(g,exits)
            if graph then
                cache.first,cache.second,cache.graph = first,second,graph
                return graph
            end
        end
    end
end

-- 仅本模块使用。直达优先。位移和刷新间隔共同限制玩家射线，静止时也复用失败结果。
function Routing.AutoConnection(s,feet,now)
    local cache,config = s.autoConnection,s.selection
    if not cache or Graph.DistanceSq(cache.goal,s.goal)>0 then
        local ids = s.route.GoalCandidateNodes
        cache = {goal=s.goal,costs={},radiusSq=s.route.GoalJoinRadius^2}
        if ids and ids:Num()>0 then
            cache.allowed={}
            for i=1,ids:Num() do cache.allowed[s.route:WorldGuideIndex(ids:Get(i))]=true end
        end
        s.autoConnection=cache
    elseif cache.feet then
        local moved = Graph.DistanceSq(feet,cache.feet)
        if moved==0 or moved<config.movementSq or now<cache.nextCheck then
            return cache.bDirect,cache.selected
        end
    end
    cache.feet,cache.nextCheck,cache.bInReach = feet,now+config.interval,true
    cache.bDirect = not config.blocked(feet,s.goal)
    cache.selected,cache.hits,cache.nextHit,cache.bHasExit = nil,nil,1,false
    if not cache.bDirect then
        cache.selected = s.crossingGraph(s,cache,feet)
    end
    return cache.bDirect,cache.selected
end

-- 仅本模块使用。移动终点仅在需要改接出口时重算反向代价，固定终点始终复用原表。
function Routing.SelectGraph(s)
    local g,r = s.baseGraph,s.route
    if not g or r.GoalJoinMode~="Auto" then return g end
    local costs,ids = {},r.GoalCandidateNodes
    local count = ids and ids:Num() or 0
    local radiusSq = r.GoalJoinRadius*r.GoalJoinRadius
    for i=1,(count>0 and count or #g.nodes) do
        local id = count>0 and r:WorldGuideIndex(ids:Get(i)) or i
        local p = g.nodes[id]
        if p and Routing.InLayer(s,p,s.goal) and Graph.DistanceXYSq(p,s.goal)<=radiusSq then
            costs[id]=Graph.Distance(p,s.goal)
        end
    end
    return Graph.WithGoals(g,costs)
end

-- 路径版本只用于本地重绘。整条替换、节点推进和原地修改终点都需要通知显示端。
function Routing.Advance(s)
    local id = s.path.ids[s.first]
    if id then s.floorId = s.graph.floors[id] end
    s.first,s.branch,s.lastSearch = s.first+1,nil,nil
    s.pathVersion = s.pathVersion+1
end

function Routing.Pause(s,reason)
    s.path,s.previous,s.transition,s.branch,s.floorId = nil,nil,nil,nil,nil
    s.lastSearch,s.bDirect = nil,false
    if s.autoConnection and reason~="blocked_no_exit" then s.autoConnection.feet=nil end
end

function Routing.SetTarget(s,goal,actor,bCanTrace)
    -- 射线会忽略目标自身。同坐标换 Actor 也要重新检测可见性。
    if s.goalActor~=actor then
        s.autoConnection=nil
    elseif s.autoConnection then
        s.autoConnection.feet=nil
    end
    s.goal,s.goalActor = goal,actor
    s.bTraceGoal = s.route.GoalJoinMode=="Auto" and bCanTrace and s.selection.blocked~=nil
    s.lastPlanGoal,s.transition,s.floorId = nil,nil,nil
    s.path,s.previous,s.branch,s.graph,s.bRepath = nil,nil,nil,nil,true
    s.bDirect,s.bTail,s.exit,s.lastSearch = false,false,nil,nil
end

-- 返回是否需要重新规划。小幅移动只更新动态末段。
function Routing.MoveGoal(s,goal)
    s.goal = goal
    local distance = s.route.GoalRepathDistance
    if not s.lastPlanGoal or not Routing.InLayer(s,s.lastPlanGoal,goal)
        or Graph.DistanceSq(s.lastPlanGoal,goal) >= distance*distance then
        s.path,s.bRepath,s.transition,s.previous,s.floorId = nil,true,nil,nil,nil
        return true
    end
    if s.path then
        if s.bTail or s.bDirect then
            s.path[#s.path] = goal
        elseif Graph.DistanceSq(s.exit,goal)>1 then
            s.path[#s.path+1],s.bTail = goal,true
        else
            return false
        end
        s.pathVersion = s.pathVersion+1
    end
    return false
end

function Routing.SetPath(s,path,first)
    if not path then return false end
    s.exit = path[#path]
    s.bTail = Graph.DistanceSq(s.exit,s.goal)>1
    if s.bTail then path[#path+1]=s.goal end
    s.path,s.first,s.bDirect = path,first,false
    s.branch,s.lastPlanGoal = nil,s.goal
    s.pathVersion = s.pathVersion+1
    return true
end

-- 仅本模块使用。判断玩家是否仍在固定出口到目标的动态末段。
function Routing.OnTail(s,feet,limit,height)
    if not s.bTail or not s.exit then return false end
    local t = Graph.ProjectXY(feet,s.exit,s.goal)
    if not t or t<=0 then return false end
    t=math.min(1,t)
    local p = Graph.Lerp(s.exit,s.goal,t)
    return math.abs(feet.Z-p.Z)<=height and Graph.DistanceXYSq(feet,p)<=limit*limit
end

-- 空中只校验当前路段，动态末段按出口到目标插值，直达和特殊入口以目标点为准。
function Routing.WithinAirHeight(s,feet)
    local path,i = s.path,s.first
    if not path then return false end
    local height = s.selection.keepHeight
    local edge = path.edges[i-1]
    if edge and edge.kind=="Walk" and edge.invXYSq then
        return Graph.CylinderDistance(s.graph,edge,feet,height,s.floorId)~=nil
    end
    if s.bTail and not s.bDirect and i==#path then
        local t = Graph.ProjectXY(feet,s.exit,s.goal) or 1
        local z = s.exit.Z+(s.goal.Z-s.exit.Z)*math.max(0,math.min(1,t))
        return math.abs(feet.Z-z)<=height
    end
    return math.abs(feet.Z-path[i].Z)<=height
end

-- 仅本模块使用。供接入点查询与计时共用。
function Routing.Select(s,feet,limit,current)
    return Graph.SelectEdge(s.graph,feet,s.selection,limit,s.floorId,s.query,current)
end

-- 原路径仍可用时只更新目标判定。切换分支需连续确认，超距不受防抖延迟影响。
function Routing.Update(s,feet,now,limit)
    local r = s.route
    if limit<=0 then limit=math.huge end
    local directHeight = s.bDirect and s.path and s.selection.keepHeight or s.height
    local bInReach = (s.bTraceGoal or s.bTryDirect) and math.abs(feet.Z-s.goal.Z)<=directHeight
        and Graph.DistanceXYSq(feet,s.goal)<=math.min(limit,r.MaxConnectDistance)^2
    local bDirect = s.bTryDirect and bInReach
    local bDirectFallback = false
    if s.bTraceGoal then
        if bInReach then
            local graph
            bDirect,graph = Routing.AutoConnection(s,feet,now)
            if not bDirect then
                local cache = s.autoConnection
                if not cache.bHasExit then return false,"blocked_no_exit" end
                while graph do
                    if graph~=s.graph or s.bDirect or s.bRepath then
                        s.graph,s.bRepath,s.bDirect = graph,false,false
                        s.path,s.previous,s.branch,s.lastSearch,s.exit,s.bTail = nil,nil,nil,nil,nil,false
                    end
                    if Routing.UpdateGraph(s,feet,now,limit) then return true end
                    graph = s.crossingGraph(s,cache,feet)
                    cache.selected = graph
                end
                -- 有可见出口但都无法从玩家侧接入。只在直达高度和范围内兜底，保留射线被挡的事实。
                bDirect,bDirectFallback = true,true
            end
        elseif s.autoConnection and s.autoConnection.bInReach then
            -- 离开直达范围后，按原有路网的接入半径和楼层规则寻路。
            s.autoConnection.feet,s.autoConnection.bInReach=nil,false
            s.bRepath,s.path,s.bDirect,s.previous,s.branch,s.lastSearch = true,nil,false,nil,nil,nil
            s.exit,s.bTail=nil,false
        end
    end
    if bDirect then
        if not s.bDirect or not s.path then
            if s.bTraceGoal and r.bEnableGuideLog then
                ugcprint(string.format("[WorldGuide] %s %s distanceSq=%.1f",
                    tostring(r.RegisteredGuideId or r.GuideId),bDirectFallback and "direct_fallback" or "direct",
                    Graph.DistanceXYSq(feet,s.goal)))
            end
            s.previous,s.branch,s.lastSearch = nil,nil,nil
            s.path,s.first,s.bDirect = {s.goal,ids={},edges={}},1,true
            s.exit,s.bTail,s.lastPlanGoal = nil,false,s.goal
            s.pathVersion = s.pathVersion+1
        end
        return true
    end
    if not s.baseGraph then
        if math.abs(feet.Z-s.goal.Z)>directHeight then return false,"wrong_floor" end
        return false,"out_of_range"
    end
    if s.bRepath or not s.graph then
        s.graph = s.selectGraph(s)
        s.bRepath = not s.graph
        if not s.graph then return false,"no_exit" end
    end
    return Routing.UpdateGraph(s,feet,now,limit)
end

-- 仅本模块使用。用实际的楼层、范围、入口和当前边规则确认玩家侧接入。
function Routing.UpdateGraph(s,feet,now,limit)
    local config,r = s.selection,s.route
    if not s.bTraceGoal and s.path and not s.bDirect and s.bTail and s.first==#s.path and Routing.OnTail(s,feet,limit,config.keepHeight) then
        return true
    end
    -- 缓存、分支确认和到点保护共用当前边的投影结果，都不能续用已越界的边。
    local current = s.path and s.path.edges[s.first-1]
    local activeSq = current and Graph.CylinderDistance(s.graph,current,feet,config.keepHeight,s.floorId)
    local bCurrentValid = activeSq and activeSq<=limit*limit
    if bCurrentValid and s.lastSearch then
        if s.branch then
            if now<s.nextSearch then return true end
        elseif (activeSq>config.radius*config.radius)==s.bFallback
            and (now<s.nextSearch or Graph.DistanceSq(feet,s.lastSearch)<config.movementSq) then
            return true
        end
    end
    s.lastSearch,s.nextSearch = feet,now+config.interval
    local edge,target,d,bFallback = s.selectEdge(s,feet,limit,current)
    -- 当前边仍在持续半高内时，保留它以跨过接入高度边界或被过滤的入口。
    if bCurrentValid and (not edge or (current.to==s.graph.entry and target==current.from)) then
        s.branch,s.bFallback=nil,activeSq>config.radius*config.radius
        return true
    end
    if not edge then
        -- 入口本身就是下落或绳索的出发点时，已到达才能直接进入过渡，不绘制回入口的线。
        local entry=s.graph.entry
        local departure=entry and s.graph.nextEdges[entry]
        local level=departure and s.graph.floors[entry]
        if departure and departure.kind~="Walk"
            and (not s.floorId or s.floorId==0 or not level or level==0 or level==s.floorId)
            and Graph.Reached(nil,feet,s.graph.nodes[entry],math.min(s.arrival,limit),math.min(s.height,config.height)) then
            s.previous,s.branch,s.bFallback=nil,nil,false
            return Routing.SetPath(s,Graph.Path(s.graph,entry),1)
        end
        if not s.bTraceGoal and Routing.OnTail(s,feet,limit,config.height) then
            Routing.SetPath(s,{s.exit,ids={},edges={}},1)
            s.first=2
            return true
        end
        -- 空中、过渡由会话优先接管。仅高度不符时保留等待，不误报水平超距。
        local nearby = Graph.SearchEdges(s.graph,feet,math.huge,nil,s.query,limit,true)
        return false,nearby and "wrong_floor" or "out_of_range"
    end
    if edge==current then
        s.branch,s.bFallback=nil,bFallback
        return true
    end
    if bCurrentValid then
        if r.bDynamicRouting==false or (current.from==target
            and Graph.DistanceXYSq(feet,s.graph.nodes[target])<=s.arrival*s.arrival) then
            s.branch,s.bFallback=nil,activeSq>config.radius*config.radius
            return true
        end
        if s.branch~=edge or s.branchTarget~=target then
            s.branch,s.branchTarget,s.branchSince=edge,target,now
        end
        if now-s.branchSince<config.confirm then return true end
    end
    local path = s.findPath(s.graph,target)
    if not path then return false,"no_connection" end
    local first=1
    if edge.kind=="Walk" and edge.invXYSq then
        Graph.Prepend(path,s.graph.nodes[edge.from],edge.from,edge)
        first=2
    end
    Routing.SetPath(s,path,first)
    s.previous,s.bFallback=nil,bFallback
    local fa,fb=s.graph.floors[edge.from],s.graph.floors[edge.to]
    if fa and fa==fb then s.floorId=fa end
    if r.bEnableGuideLog and (not current or edge~=current) then
        ugcprint(string.format("[WorldGuide] %s %s edge=%d target=%d distanceSq=%.1f",
            tostring(r.RegisteredGuideId or r.GuideId),bFallback and "nearest" or "cylinder",
            edge.order,target-(r.RouteDataVersion==2 and 1 or 0),d))
    end
    return true
end

return Routing
