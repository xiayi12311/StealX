-- 固定路线的几何数据和最短代价由蓝图实例共享。重选只读图，不做场景查询。
local Routing = {}
local Graph = UGCGameSystem.UGCRequire("Script.Common.WorldGuideGraph")
local Monitor = UGCGameSystem.UGCRequire("Script.Common.WorldGuideMonitor")

function Routing.InLayer(s,a,b)
    return math.abs(a.Z-b.Z)<=s.height
end

function Routing.Configure(s)
    local r = s.route
    local margin = math.max(0,tonumber(r.CandidateToleranceCm) or 50)
    local movement = math.max(0,tonumber(r.ReselectMoveCm) or 30)
    s.selection = {
        radius=math.max(0,tonumber(r.JoinWidth) or 300),
        height=math.max(0,tonumber(r.DetectionHalfHeightCm) or 150),
        marginSq=margin*margin, movementSq=movement*movement,
        interval=math.max(0.03,r.BranchCheckInterval or 0.2),
        advantage=math.max(0,r.SwitchDistanceAdvantage or 0),
        confirm=math.max(0,r.SwitchConfirmTime or 0),
    }
    s.query = {}
end

-- 移动终点仅在需要改接出口时重算反向代价，固定终点始终复用原表。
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

function Routing.SetPath(s,path,first)
    if not path then return false end
    s.exit = path[#path]
    s.bTail = Graph.DistanceSq(s.exit,s.goal)>1
    if s.bTail then path[#path+1]=s.goal end
    s.path,s.first,s.bDirect = path,first,false
    s.branch,s.lastDraw,s.lastPlanGoal = nil,nil,s.goal
    return true
end

-- 只用于直达目标和地图固定出口以外的动态末段。
function Routing.OnTail(s,feet,limit)
    if not s.bTail or not s.exit then return false end
    local t = Graph.ProjectXY(feet,s.exit,s.goal)
    if not t or t<=0 then return false end
    t=math.min(1,t)
    local p = Graph.Lerp(s.exit,s.goal,t)
    return math.abs(feet.Z-p.Z)<=s.selection.height and Graph.DistanceXYSq(feet,p)<=limit*limit
end

function Routing.Select(s,feet,limit,current)
    return Graph.SelectEdge(s.graph,feet,s.selection,limit,s.floorId,s.query,current)
end

-- 原路径仍可用时只更新目标判定。切换分支需连续确认，超距不受防抖延迟影响。
function Routing.Update(s,feet,now,limit)
    local config,r = s.selection,s.route
    if limit<=0 then limit=math.huge end
    if s.bTryDirect and Routing.InLayer(s,feet,s.goal)
        and Graph.DistanceXYSq(feet,s.goal)<=math.min(limit,r.MaxConnectDistance)^2 then
        if not s.bDirect then
            s.path,s.first,s.bDirect = {s.goal,ids={},edges={}},1,true
            s.exit,s.bTail,s.lastPlanGoal,s.lastDraw = nil,false,s.goal,nil
        end
        return true
    end
    if not s.baseGraph then
        if not Routing.InLayer(s,feet,s.goal) then return false,"wrong_floor" end
        return false,"out_of_range"
    end
    if s.bRepath or not s.graph then
        s.graph = Monitor.Measure(s.monitor and s.monitor.exits,Routing.SelectGraph,s)
        s.bRepath = not s.graph
        if not s.graph then return false,"no_exit" end
    end
    if s.path and not s.bDirect and s.bTail and s.first==#s.path and Routing.OnTail(s,feet,limit) then
        return true
    end
    -- 缓存、分支确认和到点保护共用当前边的投影结果，都不能续用已越界的边。
    local current = s.path and s.path.edges[s.first-1]
    local activeSq = current and Graph.CylinderDistance(s.graph,current,feet,config.height,s.floorId)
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
    local stat = s.monitor and s.monitor.join
    local started = stat and stat.clock()
    local edge,target,d,bFallback = Routing.Select(s,feet,limit,current)
    if stat then stat:Record(started) end
    if not edge then
        if Routing.OnTail(s,feet,limit) then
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
    local path = Monitor.Measure(s.monitor and s.monitor.path,Graph.Path,s.graph,target)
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
        print(string.format("[WorldGuide] %s %s edge=%d target=%d distanceSq=%.1f",
            tostring(r.RegisteredGuideId or r.GuideId),bFallback and "nearest" or "cylinder",
            edge.order,target-(r.RouteDataVersion==2 and 1 or 0),d))
    end
    return true
end

return Routing
