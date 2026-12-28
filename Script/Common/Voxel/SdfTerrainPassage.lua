local Grid = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainGrid")
local Passage = {}

-- 每个轴共享一组截面。坐标沿出口向入口递进，末段不足一步仍采样。
function Passage.Create(grid, scale, config, clock)
    if config.bEnablePassageCheck ~= true then return end
    local box = grid.digRegion
    if box and box.bEmpty then return end
    local lo, hi = box and box.first or grid.solidMin, box and box.last or grid.solidMax
    local step = math.max(1, math.floor(config.PassageSampleStep or 3))
    local free = config.PassageFreeRadiusCm or 250
    local state = {grid=grid, axes={}, clock=clock, cell=grid.spacing*scale,
        bDynamic=config.bPassageUseAreaRadius == true, fixed=free > 0 and free or math.huge,
        budget=math.max(0.01, config.PassageBudgetMs or 0.5)*0.001,
        offset=config.bPassageCheckOffset ~= false and (config.PassageMaxOffsetCells or 6) or 0}
    for axis, enabled in ipairs({config.bPassageAxisX == true, config.bPassageAxisY == true,
        config.bPassageAxisZ ~= false}) do
        local bHigh = hi[axis] == grid.solidMax[axis] and grid.exposed[2*axis]
        local bLow = lo[axis] == grid.solidMin[axis] and grid.exposed[2*axis-1]
        if enabled and (bHigh or bLow) then
            local u, v = axis%3+1, (axis+1)%3+1
            local stride = hi[u]-lo[u]+3
            local a = {axis=axis, u=u, v=v, u0=lo[u]-1, v0=lo[v]-1, stride=stride, free=state.fixed,
                width=stride-2, height=hi[v]-lo[v]+1, levels={}, planes={}, dirty={}, ropes={}, diagonals={}}
            local depth = hi[axis]-lo[axis]
            for j=0,math.ceil(depth/step) do
                local delta = math.min(depth, j*step)
                a.levels[j+1] = bHigh and hi[axis]-delta or lo[axis]+delta
            end
            state.axes[axis] = a
        end
    end
    if next(state.axes) then return state end
end

-- 仅供本模块使用。改变免检阈值时保留绑定格点，旧的免检半径只是下界，不能用于更大的宝物。
function Passage.SetLimit(state, a, limit)
    if limit == a.free then return end
    a.free = limit
    a.job, a.planes, a.dirty = nil, {}, {}
    a.pending = nil
    for _,rope in pairs(a.ropes) do
        rope.bFree = rope.radius ~= nil and rope.radius >= limit
        if not rope.bFree then a.pending, state.bPending = true, true end
    end
end

-- 区域刷新时重新确定免检值。跨区大件曾经提高的计算精度沿用至本区最大值变化。
function Passage.SetAreaRadius(state, axis, radius)
    local a = state and state.axes[axis]
    if not a or not state.bDynamic then return end
    a.areaMax = radius
    local limit = radius and radius > 0 and radius or state.fixed
    if limit ~= a.areaLimit then
        a.areaLimit = limit
        Passage.SetLimit(state,a,limit)
    end
end

-- 只在首次有绳时从权威场读取开口，涵盖此前的所有挖掘。绑定点使用入洞接触点。
function Passage.Register(state, axis, key, point)
    local a = state and state.axes[axis]
    if not a or not point then return end
    local rope = a.ropes[key]
    if not rope then
        local g = state.grid
        rope = {u=(point[a.u]-g.origin[a.u])/g.spacing-a.u0,
            v=(point[a.v]-g.origin[a.v])/g.spacing-a.v0}
        a.ropes[key], a.pending, state.bPending = rope, true, true
        if a.job and a.job.phase == "bind" then a.job = nil end
    end
    return rope
end

-- 仅供本模块使用。最后一根待检绳消失或整条路径免检时释放截面，保留各绳结果。
function Passage.Trim(a)
    for _,rope in pairs(a.ropes) do
        if not rope.bFree then return end
    end
    a.job, a.pending, a.planes, a.dirty = nil, nil, {}, {}
    -- 免检只释放截面，跨区大件重新测量时仍需原斜线。最后一根绳移除时才清空。
    if not next(a.ropes) then a.diagonals = {} end
end

function Passage.Unregister(state, axis, key)
    local a = state and state.axes[axis]
    if a and a.ropes[key] then
        a.ropes[key] = nil
        if a.job and a.job.phase == "bind" then a.job = nil end
        Passage.Trim(a)
    end
end

-- 仅供本模块使用。原始外表面距离为零。紧邻内层已挖空时，网格会剔除该处的零厚度面。
function Passage.Inward(g, axis, level)
    if level == g.solidMin[axis] and g.exposed[2*axis-1] then return level+1 end
    if level == g.solidMax[axis] and g.exposed[2*axis] then return level-1 end
end

-- 只重建被写到的截面。夹层发生改变也要复查穿透，纯扣血不会排队。
function Passage.Invalidate(state, edit)
    if not state or edit.changedSamples == 0 then return end
    for axis,a in pairs(state.axes) do
        if a.pending or a.planes[1] then
            local changed = {}
            for _,row in ipairs(edit.changedRows) do
                if axis == 1 then
                    for x=row.firstX,row.lastX do changed[x] = true end
                else
                    changed[axis == 2 and row.y or row.z] = true
                end
            end
            for n,level in ipairs(a.levels) do
                local inward = Passage.Inward(state.grid,axis,level)
                if changed[level] or (inward and changed[inward]) then a.dirty[n] = true end
            end
            a.job, a.pending, state.bPending = nil, true, true
        end
    end
end

-- 仅供本模块使用。四周保留一圈实体哨兵，阻止跨行连通。
function Passage.Sample(job)
    local a, p, grid = job.a, job.plane, job.state.grid
    local coords = job.coords
    local inward = Passage.Inward(grid,a.axis,p.level)
    local y = job.row
    coords[a.v] = a.v0+y
    for x=1,a.width do
        coords[a.u] = a.u0+x
        coords[a.axis] = p.level
        local value = Grid.Sample(grid,coords[1],coords[2],coords[3])
        if value == 0 and inward then
            coords[a.axis] = inward
            value = Grid.Sample(grid,coords[1],coords[2],coords[3])
        end
        if value > 0 then
            local i = y*a.stride+x
            p.ids[i], p.open[#p.open+1] = true, i
        end
    end
    job.row = y+1
    if y == a.height then
        job.phase, job.cursor, job.queue, job.head = "regions", 1, {}, 1
    end
end

-- 仅供本模块使用。只沿四邻边扩张，旧免检点归入哪个新区，哪个新区便无需再测距。
function Passage.Regions(job)
    local p, old = job.plane, job.old
    local queue = job.queue
    for _=1,64 do
        local i = queue[job.head]
        if i then
            job.head = job.head+1
            local r = p.ids[i]
            local previous = old and old.ids[i]
            if previous and previous.bFree and previous.center == i and not r.bFree then
                r.bFree, r.center, r.radius = true, i, previous.radius
                p.toMeasure = p.toMeasure-1
            end
            for _,delta in ipairs(job.neighbors) do
                local neighbor = i+delta
                if p.ids[neighbor] == true then
                    p.ids[neighbor], queue[#queue+1] = r, neighbor
                end
            end
        else
            local index = p.open[job.cursor]
            if not index then
                job.queue, job.cursor = nil, 1
                if p.toMeasure > 0 then
                    job.phase, job.dist = "distance", {}
                else
                    job.phase = "links"
                end
                return
            end
            job.cursor = job.cursor+1
            if p.ids[index] == true then
                local r = {radius=0, capacity=0}
                p.ids[index], p.regions[#p.regions+1], queue[#queue+1] = r, r, index
                p.toMeasure = p.toMeasure+1
            end
        end
    end
end

-- 仅供本模块使用。八邻域只用于估算半径，正邻权重 1，对角权重 √2。
-- 距离缺省为零表示实体。对角接触的不同区域隔着两个实体，斜向不会比正邻更近。
function Passage.Distance(job)
    local p, d, state = job.plane, job.dist, job.state
    local sign = job.bReverse and -1 or 1
    local stride = sign*job.a.stride
    for _=1,64 do
        local i = p.open[job.cursor]
        if not i then
            if job.bReverse then
                job.phase, job.dist, job.cursor = "links", nil, 1
            else
                job.bReverse, job.cursor = true, #p.open
            end
            return
        end
        local r = p.ids[i]
        if not r.bFree then
            local value = math.min(d[i] or math.huge, math.min(d[i-sign] or 0,d[i-stride] or 0)+1,
                math.min(d[i-stride-sign] or 0,d[i-stride+sign] or 0)+1.41421356237)
            d[i] = value
            if job.bReverse and value*state.cell > r.radius then
                r.radius, r.center = value*state.cell, i
            end
        end
        job.cursor = job.cursor+sign
    end
end

-- 仅供本模块使用。直线只查询本地 SDF，避开物理碰撞异步生成以及其他 Actor 的影响。
function Passage.Clear(job, lower, upper)
    local a, grid, coords = job.a, job.state.grid, job.coords
    local z, dz = job.plane.level, job.upper.level-job.plane.level
    local x, y = lower%a.stride, math.floor(lower/a.stride)
    if lower == upper then
        coords[a.u], coords[a.v] = x+a.u0, y+a.v0
        for i=1,math.abs(dz)-1 do
            coords[a.axis] = z+(dz > 0 and i or -i)
            if Grid.Sample(grid,coords[1],coords[2],coords[3]) <= 0 then return false end
        end
        return true
    end
    local dx,dy = upper%a.stride-x, math.floor(upper/a.stride)-y
    local steps = math.max(math.abs(dx),math.abs(dy),math.abs(dz))*2
    for i=1,steps-1 do
        local t = i/steps
        coords[a.u], coords[a.v], coords[a.axis] = a.u0+x+dx*t, a.v0+y+dy*t, z+dz*t
        local px,py,pz = Grid.Position(grid,coords[1],coords[2],coords[3])
        if Grid.IsSolidAt(grid,px,py,pz) then return false end
    end
    return true
end

-- 仅供本模块使用。同一截面合并后使用整个连通区的半径，保留所有可达分支中最宽的一条。
function Passage.Link(r, parent)
    local capacity = math.min(r.radius,parent.capacity)
    if capacity > r.capacity then r.capacity, r.parent = capacity, parent end
end

-- 仅供本模块使用。切削只增加空气，先前验证过的斜线在本代仍然成立，即使两端中心已改变。
function Passage.Links(job)
    local p, upper = job.plane, job.upper
    if upper then
        local diagonal = job.a.diagonals[job.n]
        for _=1,32 do
            local i = p.open[job.cursor]
            if not i then break end
            job.cursor = job.cursor+1
            local r, parent = p.ids[i], upper.ids[i]
            local prior = diagonal and diagonal[i]
            if prior and upper.ids[prior] then Passage.Link(r,upper.ids[prior]) end
            if parent and r.capacity < math.min(parent.capacity,r.radius) and Passage.Clear(job,i,i) then
                Passage.Link(r,parent)
            end
        end
        if p.open[job.cursor] then return end
    end
    job.phase, job.cursor = "paths", 1
end

-- 仅供本模块使用。无有效投影时寻找最近可直达的上层区域。候选多时分批检查。
function Passage.Paths(job)
    local p, upper, a = job.plane, job.upper, job.a
    local r = p.regions[job.cursor]
    if not r then
        a.planes[job.n], a.dirty[job.n] = p, nil
        job.n, job.phase = job.n+1, "next"
        return
    end
    -- 首次测完保留真正的中心作为斜向连通候选，避免小阈值让边缘首点充当圆心。
    r.bFree = r.radius >= a.free
    if not upper then
        r.capacity = r.radius
    elseif not r.parent and job.state.offset > 0 then
        local i, stride = r.center, a.stride
        local limit = job.state.offset^2
        for _=1,8 do
            local parent = upper.regions[job.candidate]
            if not parent then break end
            job.candidate = job.candidate+1
            if parent.capacity > 0 then
                local j = parent.center
                local dist = (j%stride-i%stride)^2+(math.floor(j/stride)-math.floor(i/stride))^2
                if dist <= limit and (not job.best or dist < job.best) and Passage.Clear(job,i,j) then
                    job.best, job.nearest = dist, parent
                end
            end
        end
        if upper.regions[job.candidate] then return end
        if job.nearest then
            Passage.Link(r,job.nearest)
            -- 按层只保留已验证的格点对，不持有旧区域或旧半径。
            local diagonal = a.diagonals[job.n] or {}
            diagonal[i] = job.nearest.center
            a.diagonals[job.n] = diagonal
        end
    end
    job.cursor, job.candidate, job.best, job.nearest = job.cursor+1, 1, nil, nil
end

-- 仅供本模块使用。首次绑定选能走通全程的最近入口格点。后续只看同一格点所属区域。
function Passage.Bind(job)
    local a, p = job.a, job.plane
    local key, rope = next(a.ropes,job.key)
    if not key then
        a.pending, a.job = nil, nil
        Passage.Trim(a)
        return
    end
    if not rope.bFree then
        if not rope.anchor then
            for _=1,64 do
                local i = p.open[job.cursor]
                if not i then break end
                job.cursor = job.cursor+1
                if p.ids[i].capacity > 0 then
                    local dist = (i%a.stride-rope.u)^2+(math.floor(i/a.stride)-rope.v)^2
                    if not job.best or dist < job.best then job.best, job.anchor = dist, i end
                end
            end
            if p.open[job.cursor] then return end
            rope.anchor = job.anchor
        end
        local r = p.ids[rope.anchor]
        rope.radius = r and r.capacity > 0 and r.capacity or nil
        rope.bFree = rope.radius ~= nil and rope.radius >= a.free
        if job.state.bDebug then
            rope.path = {}
            while r do
                local i = r.center
                local xyz = {}
                xyz[a.axis] = a.levels[#a.levels-#rope.path]
                xyz[a.u],xyz[a.v] = a.u0+i%a.stride, a.v0+math.floor(i/a.stride)
                local x,y,z = Grid.Position(job.state.grid,xyz[1],xyz[2],xyz[3])
                rope.path[#rope.path+1] = {x,y,z,r.radius}
                r = r.parent
            end
        end
    end
    job.key, job.cursor, job.best, job.anchor = key, 1, nil, nil
end

-- 仅供本模块使用。未改动截面复用分区与半径，仅更新跨层关系。
function Passage.Next(job)
    local a, n = job.a, job.n
    if not a.levels[n] then
        job.phase, job.cursor = "bind", 1
        return
    end
    job.upper, job.old, job.candidate = a.planes[n-1], a.planes[n], 1
    if not job.old or a.dirty[n] then
        job.plane = {level=a.levels[n], ids={}, open={}, regions={}, toMeasure=0}
        job.row, job.bReverse, job.phase = 1, false, "sample"
    else
        job.plane = job.old
        for _,r in ipairs(job.plane.regions) do r.capacity, r.parent = 0, nil end
        job.phase, job.cursor = "links", 1
    end
end

local phases = {next=Passage.Next, sample=Passage.Sample, regions=Passage.Regions, distance=Passage.Distance,
    links=Passage.Links, paths=Passage.Paths, bind=Passage.Bind}

-- 默认分帧执行。结算时仅补齐所需轴的剩余任务，禁止使用上一版的半径。
function Passage.Advance(state, syncAxis)
    if not state or not state.bPending then return end
    local clock, monitor = state.clock, state.monitor
    local start = clock()
    local now = start
    for axis,a in pairs(state.axes) do
        if not syncAxis or axis == syncAxis then
            while a.pending do
                local job = a.job
                if not job then
                    job = {state=state, a=a, n=1, phase="next", coords={}, neighbors={-1,1,-a.stride,a.stride}}
                    a.job = job
                end
                local phase = job.phase
                phases[phase](job)
                local finish = clock()
                if monitor then monitor:Record(phase,finish-now) end
                now = finish
                if not syncAxis and now-start >= state.budget then return end
            end
        end
    end
    if monitor and syncAxis then monitor:Record("sync",now-start) end
    for _,a in pairs(state.axes) do if a.pending then return end end
    state.bPending = false
    if monitor then monitor:Flush() end
end

function Passage.Read(state, axis, key, requiredRadius)
    local a = state and state.axes[axis]
    local rope = a and a.ropes[key]
    if not rope then return end
    if state.bDynamic and requiredRadius and requiredRadius > a.free then
        Passage.SetLimit(state,a,requiredRadius)
    end
    if not rope.bFree and a.pending then Passage.Advance(state,axis) end
    return rope.radius, rope.bFree, rope.path, a.free < math.huge and a.free or 0, a.areaMax
end

function Passage.Destroy(state)
    if not state then return end
    if state.monitor then state.monitor:Destroy() end
    state.axes, state.bPending = {}, false
end

return Passage
