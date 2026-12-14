local WorldGuideGraph = {}

local EdgeKinds = {Walk=true, Drop=true, Rope=true, Transfer=true}

function WorldGuideGraph.DistanceSq(a, b)
    local x, y, z = b.X-a.X, b.Y-a.Y, b.Z-a.Z
    return x*x + y*y + z*z
end

function WorldGuideGraph.DistanceXYSq(a, b)
    local x, y = b.X-a.X, b.Y-a.Y
    return x*x + y*y
end

function WorldGuideGraph.Distance(a, b)
    return math.sqrt(WorldGuideGraph.DistanceSq(a, b))
end

function WorldGuideGraph.Lerp(a, b, t)
    return {X=a.X+(b.X-a.X)*t, Y=a.Y+(b.Y-a.Y)*t, Z=a.Z+(b.Z-a.Z)*t}
end

function WorldGuideGraph.ProjectXY(position, a, b)
    local x, y = b.X-a.X, b.Y-a.Y
    local lengthSquared = x*x + y*y
    if lengthSquared < 1e-6 then return nil end
    return ((position.X-a.X)*x + (position.Y-a.Y)*y) / lengthSquared
end

-- 编号版本由蓝图显式提供。数组、路径和邻接表在 Lua 内统一从 1 开始。
function WorldGuideGraph.ParseEdges(raw, base)
    if base ~= 0 and base ~= 1 then return nil, "invalid_index_base" end
    if not raw or #raw == 0 then return nil, "empty_edges" end
    local edges = {}
    for row, value in ipairs(raw) do
        local from, op, to, suffix = tostring(value):match("^%s*(%d+)%s*([<>]+)%s*(%d+)%s*(.-)%s*$")
        if op~=">" and op~="<" and op~="<>" then return nil, "invalid_edge:"..row end
        local kind = suffix == "" and "Walk" or suffix:match("^@%s*(%a+)$")
        if not EdgeKinds[kind] or (op=="<>" and kind~="Walk") then return nil, "invalid_edge_kind:"..row end
        from, to = tonumber(from)+1-base, tonumber(to)+1-base
        if from < 1 or to < 1 then return nil, "invalid_edge_index:"..row end
        if op=="<" then from,to=to,from end
        -- 编辑器每行只采样一次。反向边和正向边共用采样，行号与内部边序号分开。
        edges[#edges+1] = {from=from,to=to,kind=kind,order=#edges+1,row=row}
        if op=="<>" then
            edges[#edges+1] = {from=to,to=from,kind=kind,order=#edges+1,row=row,bReverse=true}
        end
    end
    return edges
end

-- 静态包围盒树按边的中点分组，长边不按长度复制到多个格子中。
function WorldGuideGraph.BuildIndex(items)
    local left, right, bottom, top = math.huge, -math.huge, math.huge, -math.huge
    for _, edge in ipairs(items) do
        left, right = math.min(left, edge.minX), math.max(right, edge.maxX)
        bottom, top = math.min(bottom, edge.minY), math.max(top, edge.maxY)
    end
    local box = {left=left, right=right, bottom=bottom, top=top}
    if #items <= 8 then
        box.items = items
    else
        box.bSplitX = right-left >= top-bottom
        if box.bSplitX then
            table.sort(items, function(a,b) return a.minX+a.maxX < b.minX+b.maxX end)
        else
            table.sort(items, function(a,b) return a.minY+a.maxY < b.minY+b.maxY end)
        end
        local low, high, middle = {}, {}, math.floor(#items/2)
        local pivot = items[middle]
        box.split = box.bSplitX and (pivot.minX+pivot.maxX)/2 or (pivot.minY+pivot.maxY)/2
        for i, edge in ipairs(items) do
            if i <= middle then low[i] = edge else high[i-middle] = edge end
        end
        box.low, box.high = WorldGuideGraph.BuildIndex(low), WorldGuideGraph.BuildIndex(high)
    end
    return box
end

-- 仅本模块使用。沿终点到玩家的线段取第一个同层交点，t=0 在终点，t=1 在玩家。
function WorldGuideGraph.CrossingTime(edge,goal,dx,dy,dz,lengthSq,height)
    local x,y = edge.ax-goal.X,edge.ay-goal.Y
    local det = dx*edge.dy-dy*edge.dx
    local t,u
    if math.abs(det)>1e-6 then
        t = (x*edge.dy-y*edge.dx)/det
        u = (x*dy-y*dx)/det
        if t < -1e-7 or t > 1.0000001 or u < -1e-7 or u > 1.0000001 then return nil end
    else
        if math.abs(x*dy-y*dx)>1e-6 then return nil end
        -- 共线时先裁剪重叠区间，再按两条线的高度差裁剪。
        local a = (x*dx+y*dy)/lengthSq
        local span = (edge.dx*dx+edge.dy*dy)/lengthSq
        if math.abs(span)<1e-12 then return nil end
        local lo,hi = math.max(0,math.min(a,a+span)),math.min(1,math.max(a,a+span))
        if lo>hi then return nil end
        local slope = dz-edge.dz/span
        if math.abs(slope)>1e-9 then
            local z = edge.az-goal.Z-a*edge.dz/span
            local t1,t2 = (z-height)/slope,(z+height)/slope
            lo,hi = math.max(lo,math.min(t1,t2)),math.min(hi,math.max(t1,t2))
            if lo>hi then return nil end
        end
        t,u = lo,(lo-a)/span
    end
    if math.abs(goal.Z+dz*t-edge.az-edge.dz*u)>height+1e-6 then return nil end
    return math.max(0,math.min(1,t))
end

-- 只查线段包围盒覆盖的静态步行边。顺序按离终点的比例，经过公共节点时按原边序稳定排序。
function WorldGuideGraph.GoalCrossings(graph,goal,feet,height)
    local dx,dy,dz = feet.X-goal.X,feet.Y-goal.Y,feet.Z-goal.Z
    local lengthSq = dx*dx+dy*dy
    local hits = {}
    if lengthSq<1e-6 then return hits end
    local left,right = math.min(goal.X,feet.X),math.max(goal.X,feet.X)
    local bottom,top = math.min(goal.Y,feet.Y),math.max(goal.Y,feet.Y)
    local function visit(box)
        if box.left>right or box.right<left or box.bottom>top or box.top<bottom then return end
        if box.items then
            for _,edge in ipairs(box.items) do
                if edge.kind=="Walk" and not edge.bReverse and edge.invXYSq then
                    local t = WorldGuideGraph.CrossingTime(edge,goal,dx,dy,dz,lengthSq,height)
                    if t then hits[#hits+1]={edge=edge,t=t} end
                end
            end
        else
            visit(box.low)
            visit(box.high)
        end
    end
    visit(graph.index)
    table.sort(hits,function(a,b)
        if a.t==b.t then return a.edge.order<b.edge.order end
        return a.t<b.t
    end)
    return hits
end

-- 多出口时按“到出口的图上代价 + 出口到目标的连接长度”反向计算。
-- 代价和下一跳属于本次目标，拓扑及空间索引可由多次引导共享。
function WorldGuideGraph.WithGoals(graph, exitCosts)
    local costs, nextEdges, queue = {}, {}, {}
    local count, goal = 0, nil
    for node, cost in pairs(exitCosts) do
        if not graph.nodes[node] or cost < 0 then return nil, "invalid_goal" end
        count, goal = count+1, node
        costs[node] = cost
    end
    if count == 0 then return nil, "empty_goals" end
    if count > 1 then goal = nil end
    if graph.bSingleChain and goal then
        -- 每个节点最多一个出口，反向遍历一次即可。与终点断开的环不会进入队列。
        queue[1] = goal
        local head = 1
        while head <= #queue do
            local node = queue[head]
            head = head + 1
            for _, edge in ipairs(graph.incoming[node]) do
                if not costs[edge.from] then
                    costs[edge.from] = costs[node] + edge.length
                    nextEdges[edge.from] = edge
                    queue[#queue+1] = edge.from
                end
            end
        end
    else
        -- 最小堆，取出时丢弃已被更短路径替代的旧项。
        local function push(node, cost)
            local index = #queue+1
            while index > 1 do
                local parent = math.floor(index/2)
                if queue[parent].cost <= cost then break end
                queue[index], index = queue[parent], parent
            end
            queue[index] = {node=node, cost=cost}
        end
        for node, cost in pairs(costs) do push(node, cost) end
        while #queue > 0 do
            local first, last = queue[1], table.remove(queue)
            if #queue > 0 then
                local index = 1
                while index*2 <= #queue do
                    local child = index*2
                    if queue[child+1] and queue[child+1].cost < queue[child].cost then child = child+1 end
                    if queue[child].cost >= last.cost then break end
                    queue[index], index = queue[child], child
                end
                queue[index] = last
            end
            if first.cost == costs[first.node] then
                for _, edge in ipairs(graph.incoming[first.node]) do
                    local from, candidate = edge.from, first.cost+edge.length
                    if not costs[from] or candidate < costs[from]-1e-6 then
                        costs[from], nextEdges[from] = candidate, edge
                        push(from, candidate)
                    elseif nextEdges[from] and math.abs(candidate-costs[from]) <= 1e-6
                        and edge.order < nextEdges[from].order then
                        nextEdges[from] = edge
                    end
                end
            end
        end
    end
    if graph.entry then
        if not costs[graph.entry] then return nil, "unreachable_goal" end
    else
        local bReachable = false
        for node in pairs(costs) do
            if #graph.incoming[node]>0 then bReachable=true break end
        end
        if not bReachable then return nil,"unreachable_goal" end
    end
    return {
        nodes=graph.nodes, edges=graph.edges, entry=graph.entry, goal=goal, floors=graph.floors,
        incoming=graph.incoming, outgoing=graph.outgoing, index=graph.index,
        bSingleChain=graph.bSingleChain, costs=costs, nextEdges=nextEdges,
    }
end

function WorldGuideGraph.WithGoal(graph, goal)
    if not graph.nodes[goal] then return nil, "invalid_goal" end
    if graph.goal == goal and graph.costs[goal] == 0 then return graph end
    return WorldGuideGraph.WithGoals(graph, {[goal]=0})
end

function WorldGuideGraph.Build(nodes, edges, entry, goal, floors, monitor)
    if not nodes or (entry and not nodes[entry]) then return nil, "invalid_entry" end
    if not nodes[goal] or entry == goal then return nil, "invalid_goal" end
    if not edges or #edges == 0 then return nil, "empty_edges" end
    local stat = monitor and monitor.links
    local started = stat and stat.clock()
    local incoming, outgoing, items = {}, {}, {}
    local bSingleChain = true
    for i = 1, #nodes do incoming[i], outgoing[i] = {}, {} end
    for order, edge in ipairs(edges) do
        local a, b = nodes[edge.from], nodes[edge.to]
        if not a or not b then return nil, "invalid_edge_index:"..order end
        edge.kind = edge.kind or "Walk"
        if not EdgeKinds[edge.kind] then return nil, "invalid_edge_kind:"..order end
        edge.order, edge.length = order, WorldGuideGraph.Distance(a,b)
        if edge.length <= 0.01 or edge.from == edge.to then return nil, "zero_length_edge:"..order end
        edge.minX, edge.maxX = math.min(a.X,b.X), math.max(a.X,b.X)
        edge.minY, edge.maxY = math.min(a.Y,b.Y), math.max(a.Y,b.Y)
        edge.ax, edge.ay, edge.az = a.X,a.Y,a.Z
        edge.dx, edge.dy, edge.dz = b.X-a.X, b.Y-a.Y, b.Z-a.Z
        local lengthSq = edge.dx*edge.dx + edge.dy*edge.dy
        edge.invXYSq = lengthSq >= 1e-6 and 1/lengthSq or nil
        local ins, outs = incoming[edge.to], outgoing[edge.from]
        ins[#ins+1], outs[#outs+1], items[order] = edge, edge, edge
        if #outs > 1 then bSingleChain = false end
    end
    if stat then stat:Record(started) end
    stat = monitor and monitor.index
    started = stat and stat.clock()
    local index = WorldGuideGraph.BuildIndex(items)
    if stat then stat:Record(started) end
    stat = monitor and monitor.costs
    started = stat and stat.clock()
    local graph,reason = WorldGuideGraph.WithGoals({
        nodes=nodes, edges=edges, entry=entry, floors=floors or {}, index=index,
        incoming=incoming, outgoing=outgoing, bSingleChain=bSingleChain,
    }, {[goal]=0})
    if stat then stat:Record(started) end
    return graph,reason
end

-- 按水平最近点插值坡面高度。不能沿斜坡滑向远处的同高点，否则跨层也会接入。
function WorldGuideGraph.CylinderDistance(graph,edge,feet,height,floorId)
    local fa,fb = graph.floors[edge.from],graph.floors[edge.to]
    if floorId and floorId ~= 0 and fa and fa ~= 0 and fa == fb and fa ~= floorId then return nil end
    local x,y = feet.X-edge.ax,feet.Y-edge.ay
    local t = edge.invXYSq and (x*edge.dx+y*edge.dy)*edge.invXYSq or 0
    t = math.max(0,math.min(1,t))
    local z = math.abs(feet.Z-edge.az-edge.dz*t)
    if z>height+1e-6 then return nil end -- 投影舍入误差不排除恰好在边界上的点。
    local dx,dy = x-edge.dx*t,y-edge.dy*t
    return dx*dx+dy*dy,t,z
end

-- 只将可到终点的步行边送入候选集。特殊边只允许在入口或出口接入，绝不沿空中连线选路。
function WorldGuideGraph.SearchEdges(graph,feet,height,floorId,q,radius,bNearest)
    local bestSq = radius*radius
    local count,best,bestT,bestZ,bestNode = 0,nil,nil,nil,nil
    local function consider(edge,d,t,z,target)
        -- 只有由节点定位起点盒的路线才有 entry。先排除回指入口的候选，再比较最近距离。
        if target==graph.entry or not d or d>bestSq then return end
        if bNearest then
            if not best or d<bestSq or (d==bestSq and (z<bestZ or
                (z==bestZ and edge.order<best.order))) then
                best,bestSq,bestT,bestZ,bestNode = edge,d,t,z,target
            end
        else
            count = count+1
            local item = q[count]
            if not item then item={} q[count]=item end
            item.edge,item.d,item.t,item.z,item.target = edge,d,t,z,target
            if not best or d<q[best].d or (d==q[best].d and z<q[best].z) then best=count end
        end
    end
    local function anchor(edge,id,t)
        local level = graph.floors[id]
        if floorId and floorId~=0 and level and level~=0 and floorId~=level then return end
        local p = graph.nodes[id]
        local z = math.abs(feet.Z-p.Z)
        if z<=height then consider(edge,WorldGuideGraph.DistanceXYSq(feet,p),t,z,id) end
    end
    local function visit(box)
        local x = math.max(box.left-feet.X,feet.X-box.right,0)
        local y = math.max(box.bottom-feet.Y,feet.Y-box.top,0)
        if x*x+y*y>bestSq then return end
        if box.items then
            for _,edge in ipairs(box.items) do
                if graph.costs[edge.to] and edge.from~=graph.goal then
                    if edge.kind=="Walk" and edge.invXYSq then
                        local d,t,z = WorldGuideGraph.CylinderDistance(graph,edge,feet,height,floorId)
                        consider(edge,d,t,z,edge.to)
                    else
                        anchor(edge,edge.from,0)
                        anchor(edge,edge.to,1)
                    end
                end
            end
        elseif (box.bSplitX and feet.X or feet.Y)<=box.split then
            visit(box.low)
            visit(box.high)
        else
            visit(box.high)
            visit(box.low)
        end
    end
    visit(graph.index)
    if bNearest then return best,bestNode,bestSq,bestT end
    return count,best
end

-- 仅供本模块使用。相同节点由最近边表示，总代价相同时保持选择稳定。
function WorldGuideGraph.CandidateBefore(a,b)
    if a.cost~=b.cost then return a.cost<b.cost end
    if a.d~=b.d then return a.d<b.d end
    if a.z~=b.z then return a.z<b.z end
    return a.target<b.target
end

-- 圆柱外先找最近的路段，再限定第二次查询范围，避免把整张图纳入排序。
function WorldGuideGraph.SelectEdge(graph,feet,settings,limit,floorId,q,current)
    if limit<=0 then limit=math.huge end
    local radius = math.min(settings.radius,limit)
    local count,nearest = WorldGuideGraph.SearchEdges(graph,feet,settings.height,floorId,q,radius,false)
    local bFallback = count==0
    if bFallback then
        if radius==limit then return nil,nil,limit*limit,true end
        local edge,_,d = WorldGuideGraph.SearchEdges(graph,feet,settings.height,floorId,q,limit,true)
        if not edge then return nil,nil,d,true end
        radius=math.min(limit,math.sqrt(d)+(settings.margin or math.sqrt(settings.marginSq))+0.001)
        count,nearest=WorldGuideGraph.SearchEdges(graph,feet,settings.height,floorId,q,radius,false)
        if count==0 then return nil,nil,d,true end
    end
    local nearestSq = q[nearest].d
    local byNode,list = q.byNode or {},q.list or {}
    q.byNode,q.list=byNode,list
    for id in pairs(byNode) do byNode[id]=nil end
    for i=#list,1,-1 do list[i]=nil end
    local active
    for i=1,count do
        local c = q[i]
        local delta = c.d-nearestSq-settings.marginSq
        if delta<=0 or delta*delta<=4.0*settings.marginSq*nearestSq then
            local prev=byNode[c.target]
            if not prev then
                c.slot=#list+1
                list[c.slot],byNode[c.target]=c,c
            elseif c.edge==current or (prev.edge~=current and (c.d<prev.d or
                (c.d==prev.d and (c.z<prev.z or (c.z==prev.z and c.edge.order<prev.edge.order))))) then
                c.slot=prev.slot
                list[c.slot],byNode[c.target]=c,c
            end
            if c.edge==current then active=c end
        end
    end
    if #list==1 then
        local only=list[1]
        return only.edge,only.target,only.d,bFallback
    end
    local best
    for _,c in ipairs(list) do
        c.cost=graph.costs[c.target]+WorldGuideGraph.Distance(feet,graph.nodes[c.target])
        if not best or WorldGuideGraph.CandidateBefore(c,best) then best=c end
    end
    if settings.blocked then
        table.sort(list,WorldGuideGraph.CandidateBefore)
        -- 最后一个有效节点直接兜底。已被挡住的方向不能被切换优势重新选中。
        best=list[#list]
        for i=1,#list-1 do
            local c=list[i]
            if not settings.blocked(feet,graph.nodes[c.target]) then best=c break end
        end
    elseif active and active.cost-best.cost<settings.advantage then
        best=active
    end
    return best.edge,best.target,best.d,bFallback
end

-- path[i] 为坐标，ids[i] 为节点号，edges[i] 表示 i 到 i+1。
function WorldGuideGraph.Path(graph, first)
    if not graph.costs[first] then return nil end
    local path = {ids={}, edges={}}
    local node = first
    for index = 1, #graph.nodes do
        path[index], path.ids[index] = graph.nodes[node], node
        local edge = graph.nextEdges[node]
        if not edge then return path end
        path.edges[index], node = edge, edge.to
    end
end

function WorldGuideGraph.Prepend(path, point, nodeId, edge)
    for index = #path, 1, -1 do
        path[index+1], path.ids[index+1], path.edges[index+1] = path[index], path.ids[index], path.edges[index]
    end
    path[1], path.ids[1], path.edges[1] = point, nodeId, edge
    return path
end

function WorldGuideGraph.Reached(previous, feet, point, radius, height)
    local t = previous and WorldGuideGraph.ProjectXY(point, previous, feet)
    if not t or t >= 1 then
        return math.abs(feet.Z-point.Z) <= height and WorldGuideGraph.DistanceXYSq(feet,point) <= radius*radius
    end
    t = math.max(0,t)
    local dx, dy = previous.X+(feet.X-previous.X)*t-point.X, previous.Y+(feet.Y-previous.Y)*t-point.Y
    return dx*dx+dy*dy <= radius*radius and math.abs(previous.Z+(feet.Z-previous.Z)*t-point.Z) <= height
end

-- 靠近当前步行边时，从脚下投影开始沿原边取样。偏离过大仍从玩家直连下一点。
function WorldGuideGraph.SampleOrigin(start,edge,b,spacing)
    local t = ((b.X-start.X)*edge.dx+(b.Y-start.Y)*edge.dy)*edge.invXYSq
    if t < 0 or t > 1 then return start,false end
    local x,y,z = b.X-edge.dx*t,b.Y-edge.dy*t,b.Z-edge.dz*t
    local dx,dy = start.X-x,start.Y-y
    local tolerance = math.min(25,spacing*0.5)
    if dx*dx+dy*dy > tolerance*tolerance or math.abs(start.Z-z) > 25 then return start,false end
    if x == start.X and y == start.Y and z == start.Z then return start,true end
    return {X=x,Y=y,Z=z},true
end

-- 每条客户端路径以当前目标点固定采样位置，前进时只补入视距内新出现的点。
-- 过渡边前截断，步行边将采样位置和对应的静态边一并交给贴图池。
function WorldGuideGraph.Sample(start, path, first, spacing, lookAhead, limit)
    local samples, travelled, nextDistance = {}, 0, spacing
    if spacing <= 0 or spacing > lookAhead or (limit and limit < 1) then return samples end
    local a = start
    for index = first, #path do
        local b = path[index]
        local edge = path.edges and path.edges[index-1]
        if edge and (edge.kind ~= "Walk" or not edge.invXYSq) then break end
        local bFixed = edge ~= nil
        if index == first and edge then
            a,bFixed = WorldGuideGraph.SampleOrigin(start,edge,b,spacing)
        end
        local length = index ~= first and edge and (index == 2 and path.joinLength or edge.length)
            or WorldGuideGraph.Distance(a,b)
        if index == first and (edge or (path.edges and path.edges[index])) then
            -- 初次仍从一个间距开始。后续保留到下游节点的余量，不随脚步平移整条线。
            if path.anchorIndex ~= first or path.anchorSpacing ~= spacing then
                path.anchorIndex,path.anchorSpacing,path.anchorLength = first,spacing,length
            else
                nextDistance = (length-path.anchorLength) % spacing
                if nextDistance < 0.01 then nextDistance = spacing end
            end
        end
        if length > 1e-6 then
            local finish = travelled+length
            while nextDistance <= finish do
                samples[#samples+1] = {
                    point=WorldGuideGraph.Lerp(a,b,(nextDistance-travelled)/length),
                    x=bFixed and edge.dx or b.X-a.X, y=bFixed and edge.dy or b.Y-a.Y,
                    bFixed=bFixed, edge=edge,
                }
                nextDistance = nextDistance + spacing
                if nextDistance > lookAhead or (limit and #samples >= limit) then return samples end
            end
            travelled = finish
        end
        a = b
    end
    return samples
end

function WorldGuideGraph.ValidId(id)
    return type(id) == "string" and #id <= 64 and id:match("^[%w_%-]+$") ~= nil
end

function WorldGuideGraph.IsCompleted(completed, id)
    return type(completed) == "string" and completed:find("|"..id.."|", 1, true) ~= nil
end

function WorldGuideGraph.AddCompleted(completed, id)
    return (completed or "").."|"..id.."|"
end

return WorldGuideGraph
