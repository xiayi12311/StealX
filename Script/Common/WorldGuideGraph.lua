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
    for order, value in ipairs(raw) do
        local from, to, suffix = tostring(value):match("^%s*(%d+)%s*>%s*(%d+)%s*(.-)%s*$")
        if not from then return nil, "invalid_edge:"..order end
        local kind = suffix == "" and "Walk" or suffix:match("^@%s*(%a+)$")
        if not EdgeKinds[kind] then return nil, "invalid_edge_kind:"..order end
        from, to = tonumber(from)+1-base, tonumber(to)+1-base
        if from < 1 or to < 1 then return nil, "invalid_edge_index:"..order end
        edges[order] = {from=from, to=to, kind=kind, order=order}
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
    if not costs[graph.entry] then return nil, "unreachable_goal" end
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

function WorldGuideGraph.Build(nodes, edges, entry, goal, floors)
    if not nodes or not nodes[entry] then return nil, "invalid_entry" end
    if not nodes[goal] or entry == goal then return nil, "invalid_goal" end
    if not edges or #edges == 0 then return nil, "empty_edges" end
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
        edge.invZ = edge.dz ~= 0 and 1/edge.dz or nil
        local ins, outs = incoming[edge.to], outgoing[edge.from]
        ins[#ins+1], outs[#outs+1], items[order] = edge, edge, edge
        if #outs > 1 then bSingleChain = false end
    end
    return WorldGuideGraph.WithGoals({
        nodes=nodes, edges=edges, entry=entry, floors=floors or {}, index=WorldGuideGraph.BuildIndex(items),
        incoming=incoming, outgoing=outgoing, bSingleChain=bSingleChain,
    }, {[goal]=0})
end

-- 有限高度圆柱与路段。先按高度裁剪 t 的范围，再求水平投影。
-- 跨楼层的步行边整段有效，只有独立楼层才使用层号排除重叠路线。
function WorldGuideGraph.CylinderDistance(graph,edge,feet,height,floorId)
    local a = graph.nodes[edge.from]
    local fa,fb = graph.floors[edge.from],graph.floors[edge.to]
    if floorId and floorId ~= 0 and fa and fa ~= 0 and fa == fb and fa ~= floorId then return nil end
    local lo,hi = 0,1
    local z = feet.Z-a.Z
    if edge.invZ then
        local t1,t2 = (z-height)*edge.invZ,(z+height)*edge.invZ
        if t1>t2 then t1,t2=t2,t1 end
        lo,hi = math.max(0,t1),math.min(1,t2)
        if lo>hi then return nil end
    elseif math.abs(z)>height then
        return nil
    end
    local x,y = feet.X-a.X,feet.Y-a.Y
    local t = edge.invXYSq and (x*edge.dx+y*edge.dy)*edge.invXYSq or lo
    t = math.max(lo,math.min(hi,t))
    local dx,dy = x-edge.dx*t,y-edge.dy*t
    return dx*dx+dy*dy,t,math.abs(z-edge.dz*t)
end

-- 只将可到终点的步行边送入候选集。特殊边只允许在入口或出口接入，绝不沿空中连线选路。
function WorldGuideGraph.SearchEdges(graph,feet,height,floorId,q,radius,bNearest)
    local bestSq = radius*radius
    local count,best,bestT,bestZ,bestNode = 0,nil,nil,nil,nil
    local function consider(edge,d,t,z,target)
        if not d or d>bestSq then return end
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

-- 接入宽度决定比较哪些路段的剩余代价，候选和最近边回退都必须在本次引导或恢复半径内。
-- q 为会话复用的候选数组。最近候选确定后再比较代价，结果不依赖包围盒树的遍历顺序。
function WorldGuideGraph.SelectEdge(graph,feet,settings,limit,floorId,q,current)
    if limit<=0 then limit=math.huge end
    local radius = math.min(settings.radius,limit)
    local count,nearest = WorldGuideGraph.SearchEdges(graph,feet,settings.height,floorId,q,radius,false)
    if count==0 then
        if radius==limit then return nil,nil,limit*limit,true end
        local edge,target,d = WorldGuideGraph.SearchEdges(graph,feet,settings.height,floorId,q,limit,true)
        return edge,target,d,true
    end
    local best,active
    local nearestSq = q[nearest].d
    for i=1,count do
        local c = q[i]
        local delta = 1.0*c.d-nearestSq-settings.marginSq
        if delta<=0 or delta*delta<=4.0*settings.marginSq*nearestSq then
            local edge = c.edge
            c.cost = graph.costs[c.target]
            if edge.kind=="Walk" then c.cost = c.cost+(1-c.t)*edge.length end
            if edge==current then active=c end
            if not best or c.cost<best.cost or (c.cost==best.cost and
                (c.d<best.d or (c.d==best.d and (c.z<best.z or
                (c.z==best.z and edge.order<best.edge.order))))) then best=c end
        end
    end
    if active and active.cost-best.cost<settings.advantage then best=active end
    return best.edge,best.target,best.d,false
end

-- path[i] 保持坐标数组兼容。ids[i] 是节点号，edges[i] 表示 i 到 i+1。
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
