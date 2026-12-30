local Nav = {}

local Grid = {}
Grid.__index = Grid

local EPS = 1e-6
local SQRT2 = math.sqrt(2)
local DIRECTIONS = {
    {1, 0, 1}, {-1, 0, 1}, {0, 1, 1}, {0, -1, 1},
    {1, 1, SQRT2}, {1, -1, SQRT2}, {-1, 1, SQRT2}, {-1, -1, SQRT2},
}
local CACHE_LIMIT = 256
local CARDINALS = { {1, 0}, {-1, 0}, {0, 1}, {0, -1} }

local function IsFinite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function PointKey(p)
    return string.format("%.17g,%.17g,%.17g", p.X, p.Y, p.Z)
end

function Nav.New(minX, minY, maxX, maxY, step, maxRise, sample, clear, walkRadius, flatTolerance)
    if not (IsFinite(minX) and IsFinite(minY) and IsFinite(maxX) and IsFinite(maxY)
        and IsFinite(step) and IsFinite(maxRise)) or step <= 0 or maxRise < 0
        or maxX < minX or maxY < minY
        or type(sample) ~= "function" or type(clear) ~= "function" then
        return nil
    end
    local cols = math.floor((maxX - minX) / step + EPS) + 1
    local rows = math.floor((maxY - minY) / step + EPS) + 1
    local total = cols * rows
    local self = setmetatable({
        minX = minX, minY = minY,
        maxX = minX + (cols - 1) * step, maxY = minY + (rows - 1) * step,
        step = step, maxRise = maxRise, riseTolerance = maxRise + EPS,
        cols = cols, rows = rows, total = total,
        sample = sample, clear = clear,
        heights = {}, sampled = 0, built = false,
        walk = {}, walkReach = math.floor((walkRadius or 0) / step + EPS), flatTolerance = flatTolerance or 0,
        steps = {}, cache = {}, cacheCount = 0,
    }, Grid)
    return self
end

function Grid:Build(budget)
    if self.built then return true end
    local remaining = self.total - self.sampled
    if type(budget) ~= "number" then
        budget = remaining
    else
        budget = math.floor(budget)
        if budget <= 0 then return false end
        if budget > remaining then budget = remaining end
    end
    local heights, cols, step = self.heights, self.cols, self.step
    for _ = 1, budget do
        local index = self.sampled + 1
        self.sampled = index
        local ix = (index - 1) % cols
        local iy = math.floor((index - 1) / cols)
        local z = self.sample(self.minX + ix * step, self.minY + iy * step)
        if IsFinite(z) then
            heights[index] = z
        end
    end
    self.built = self.sampled >= self.total
    return self.built
end

function Grid:CellHeight(ix, iy)
    if ix < 0 or ix >= self.cols or iy < 0 or iy >= self.rows then return nil end
    return self.heights[iy * self.cols + ix + 1]
end

function Grid:NodePoint(ix, iy)
    local z = self:CellHeight(ix, iy)
    if z == nil then return nil end
    return {X = self.minX + ix * self.step, Y = self.minY + iy * self.step, Z = z}
end

-- 向下逐级检查，楼梯可累计下降，横向则需同层支撑。采样矩形外不推断悬崖。
local function HasWalkSupport(grid, ix, iy, z)
    local downX, downY, slopeX, slopeY = false, false, false, false
    for d = 1, #DIRECTIONS do
        local dir = DIRECTIONS[d]
        local dx, dy, prev = dir[1], dir[2], z
        for i = 1, math.floor(grid.walkReach / dir[3]) do
            local x, y = ix + dx * i, iy + dy * i
            if x < 0 or x >= grid.cols or y < 0 or y >= grid.rows then break end
            local h = grid:CellHeight(x, y)
            if not h or prev - h > grid.riseTolerance then return false end
            if d <= #CARDINALS then
                local delta = h - z
                if delta < -grid.flatTolerance then
                    if dx ~= 0 then downX = true else downY = true end
                elseif delta > grid.flatTolerance and h - prev <= grid.riseTolerance then
                    if dx ~= 0 then slopeX = true else slopeY = true end
                end
            end
            prev = math.min(prev, h)
        end
    end
    return not (downX and (downY or slopeY) or downY and slopeX)
end

function Grid:WalkHeight(ix, iy)
    local z = self:CellHeight(ix, iy)
    if not z or self.walkReach == 0 then return z end
    local index = iy * self.cols + ix + 1
    if self.walk[index] == nil then
        self.walk[index] = HasWalkSupport(self, ix, iy, z)
    end
    if self.walk[index] then return z end
end

-- 按网格覆盖的方式检查整段地形的落脚与相邻高差，避免平滑跨坑或穿坡。
function Grid:TerrainSegmentValid(a, b)
    local step = self.step
    local cx0 = (a.X - self.minX) / step + 0.5
    local cy0 = (a.Y - self.minY) / step + 0.5
    local cx1 = (b.X - self.minX) / step + 0.5
    local cy1 = (b.Y - self.minY) / step + 0.5
    local ix, iy = math.floor(cx0), math.floor(cy0)
    local tx, ty = math.floor(cx1), math.floor(cy1)
    local hCur = self:WalkHeight(ix, iy)
    if hCur == nil then return false end
    if ix == tx and iy == ty then return true end
    if self:WalkHeight(tx, ty) == nil then return false end
    local dx, dy = cx1 - cx0, cy1 - cy0
    local sx, sy = 0, 0
    local tMaxX, tMaxY = math.huge, math.huge
    local tDeltaX, tDeltaY = math.huge, math.huge
    if dx > 0 then
        sx = 1
        tMaxX = (ix + 1 - cx0) / dx
        tDeltaX = 1 / dx
    elseif dx < 0 then
        sx = -1
        tMaxX = (ix - cx0) / dx
        tDeltaX = -1 / dx
    end
    if dy > 0 then
        sy = 1
        tMaxY = (iy + 1 - cy0) / dy
        tDeltaY = 1 / dy
    elseif dy < 0 then
        sy = -1
        tMaxY = (iy - cy0) / dy
        tDeltaY = -1 / dy
    end
    local tol = self.riseTolerance
    local guard = math.abs(tx - ix) + math.abs(ty - iy)
    while (ix ~= tx or iy ~= ty) and guard > 0 do
        guard = guard - 1
        if math.abs(tMaxX - tMaxY) <= 1e-9 then
            if sx == 0 or sy == 0 then return false end
            local hx = self:WalkHeight(ix + sx, iy)
            if hx == nil or math.abs(hx - hCur) > tol then return false end
            local hy = self:WalkHeight(ix, iy + sy)
            if hy == nil or math.abs(hy - hCur) > tol then return false end
            local hd = self:WalkHeight(ix + sx, iy + sy)
            if hd == nil or math.abs(hd - hCur) > tol or math.abs(hd - hx) > tol
                or math.abs(hd - hy) > tol then return false end
            ix, iy, hCur = ix + sx, iy + sy, hd
            tMaxX = tMaxX + tDeltaX
            tMaxY = tMaxY + tDeltaY
        elseif tMaxX < tMaxY then
            ix = ix + sx
            local h = self:WalkHeight(ix, iy)
            if h == nil or math.abs(h - hCur) > tol then return false end
            hCur = h
            tMaxX = tMaxX + tDeltaX
        else
            iy = iy + sy
            local h = self:WalkHeight(ix, iy)
            if h == nil or math.abs(h - hCur) > tol then return false end
            hCur = h
            tMaxY = tMaxY + tDeltaY
        end
        -- 相邻高差合格也可能跨过坡顶或谷底，保留偏离直线的中间落脚点。
        if ix ~= tx or iy ~= ty then
            local t = ((ix + 0.5 - cx0) * dx + (iy + 0.5 - cy0) * dy) / (dx * dx + dy * dy)
            if math.abs(hCur - (a.Z + (b.Z - a.Z) * t)) > EPS then return false end
        end
    end
    return ix == tx and iy == ty
end

function Grid:SegmentValid(a, b)
    if not self:TerrainSegmentValid(a, b) then return false end
    return self.clear(a, b, self.maxRise)
end

-- 相邻边需高差合格；对角边还要求两条正交边可通行，阻止穿角。
function Grid:StepAllowed(ix, iy, nix, niy)
    if ix < 0 or ix >= self.cols or iy < 0 or iy >= self.rows
        or nix < 0 or nix >= self.cols or niy < 0 or niy >= self.rows then
        return false
    end
    local dx, dy = nix - ix, niy - iy
    if (dx == 0 and dy == 0) or dx < -1 or dx > 1 or dy < -1 or dy > 1 then return false end
    local ia = iy * self.cols + ix + 1
    local ib = niy * self.cols + nix + 1
    local lo, hi = ia, ib
    if lo > hi then lo, hi = hi, lo end
    local key = lo * self.total + hi
    local cached = self.steps[key]
    if cached ~= nil then return cached end
    local za, zb = self.heights[ia], self.heights[ib]
    local ok = za ~= nil and zb ~= nil and math.abs(za - zb) <= self.riseTolerance
    local a, b
    if ok then
        a = {X = self.minX + ix * self.step, Y = self.minY + iy * self.step, Z = za}
        b = {X = self.minX + nix * self.step, Y = self.minY + niy * self.step, Z = zb}
        if dx ~= 0 and dy ~= 0 then
            ok = self:StepAllowed(ix, iy, ix + dx, iy) and self:StepAllowed(ix, iy, ix, iy + dy)
        end
    end
    if ok then
        ok = self:TerrainSegmentValid(a, b)
    end
    if ok then
        ok = self.clear(a, b, self.maxRise) and true or false
    end
    self.steps[key] = ok
    return ok
end

-- 端点必须落在可行走网格内，且能清晰连接到附近地面节点。
function Grid:Connect(point)
    if type(point) ~= "table" then return nil end
    local x, y, z = point.X, point.Y, point.Z
    if not (IsFinite(x) and IsFinite(y) and IsFinite(z)) then return nil end
    if x < self.minX - EPS or x > self.maxX + EPS
        or y < self.minY - EPS or y > self.maxY + EPS then
        return nil
    end
    local cix = math.floor((x - self.minX) / self.step + 0.5)
    local ciy = math.floor((y - self.minY) / self.step + 0.5)
    if cix < 0 then cix = 0 elseif cix >= self.cols then cix = self.cols - 1 end
    if ciy < 0 then ciy = 0 elseif ciy >= self.rows then ciy = self.rows - 1 end
    local cellZ = self:CellHeight(cix, ciy)
    if cellZ == nil or math.abs(cellZ - z) > self.riseTolerance then return nil end
    local bestIx, bestIy, bestDist
    for oy = -1, 1 do
        for ox = -1, 1 do
            local ix, iy = cix + ox, ciy + oy
            local node = self:NodePoint(ix, iy)
            if node then
                local dx, dy = node.X - x, node.Y - y
                local dist = dx * dx + dy * dy
                if (not bestDist or dist < bestDist) and math.abs(node.Z - z) <= self.riseTolerance then
                    if self:SegmentValid(point, node) then
                        bestIx, bestIy, bestDist = ix, iy, dist
                    end
                end
            end
        end
    end
    if not bestIx then return nil end
    return bestIx, bestIy
end

-- 四邻接与对角步的高差、净空约束一致，分批泛洪即可判定连通性。
function Grid:PrepareReachable(point)
    self.reachable, self.reachQueue, self.reachDone = {}, {}, true
    if not self.built then return false end
    local ix, iy = self:Connect(point)
    if not ix then return false end
    local idx = iy * self.cols + ix + 1
    self.reachable[idx] = true
    self.reachQueue = {idx}
    self.reachHead = 1
    self.reachDone = false
    return true
end

function Grid:ExpandReachable(budget)
    if self.reachDone or not self.reachQueue then return true end
    local queue, reachable, cols, rows = self.reachQueue, self.reachable, self.cols, self.rows
    local head = self.reachHead
    if type(budget) ~= "number" then
        budget = #queue - head + 1
    else
        budget = math.floor(budget)
        if budget <= 0 then return false end
    end
    local processed = 0
    while head <= #queue and processed < budget do
        local idx = queue[head]
        head = head + 1
        processed = processed + 1
        local cx = (idx - 1) % cols
        local cy = math.floor((idx - 1) / cols)
        for d = 1, #CARDINALS do
            local dir = CARDINALS[d]
            local nx, ny = cx + dir[1], cy + dir[2]
            if nx >= 0 and nx < cols and ny >= 0 and ny < rows then
                local ni = ny * cols + nx + 1
                if not reachable[ni] and self:StepAllowed(cx, cy, nx, ny) then
                    reachable[ni] = true
                    queue[#queue + 1] = ni
                end
            end
        end
    end
    self.reachHead = head
    self.reachDone = head > #queue
    return self.reachDone
end

function Grid:IsReachable(ix, iy)
    if not self.reachDone or not self.reachable then return false end
    if ix < 0 or ix >= self.cols or iy < 0 or iy >= self.rows then return false end
    return self.reachable[iy * self.cols + ix + 1] == true
end

function Grid:Search(startIdx, goalIdx, goalIx, goalIy)
    local cols, rows = self.cols, self.rows
    local open = {}
    local gScore = {[startIdx] = 0}
    local cameFrom = {}
    local closed = {}
    local function Heuristic(ix, iy)
        local dx = math.abs(goalIx - ix)
        local dy = math.abs(goalIy - iy)
        return dx + dy + (SQRT2 - 2) * math.min(dx, dy)
    end
    local function Less(a, b)
        if a.f ~= b.f then return a.f < b.f end
        if a.g ~= b.g then return a.g > b.g end
        return a.idx < b.idx
    end
    local function Push(item)
        local i = #open + 1
        while i > 1 do
            local parent = math.floor(i / 2)
            local p = open[parent]
            if not Less(item, p) then break end
            open[i] = p
            i = parent
        end
        open[i] = item
    end
    local function Pop()
        local root = open[1]
        local last = table.remove(open)
        local count = #open
        if count > 0 then
            local i = 1
            while true do
                local child = i * 2
                if child > count then break end
                if child + 1 <= count and Less(open[child + 1], open[child]) then
                    child = child + 1
                end
                if not Less(open[child], last) then break end
                open[i] = open[child]
                i = child
            end
            open[i] = last
        end
        return root
    end
    local startIx, startIy = (startIdx - 1) % cols, math.floor((startIdx - 1) / cols)
    Push({idx = startIdx, g = 0, f = Heuristic(startIx, startIy)})
    while #open > 0 do
        local cur = Pop()
        local ci = cur.idx
        if not closed[ci] then
            closed[ci] = true
            if ci == goalIdx then
                local nodes = {}
                local at = goalIdx
                while at do
                    nodes[#nodes + 1] = at
                    if at == startIdx then break end
                    at = cameFrom[at]
                end
                if nodes[#nodes] ~= startIdx then return nil end
                local i, j = 1, #nodes
                while i < j do
                    nodes[i], nodes[j] = nodes[j], nodes[i]
                    i, j = i + 1, j - 1
                end
                return nodes
            end
            local cx = (ci - 1) % cols
            local cy = math.floor((ci - 1) / cols)
            for d = 1, #DIRECTIONS do
                local dir = DIRECTIONS[d]
                local nx, ny = cx + dir[1], cy + dir[2]
                if nx >= 0 and nx < cols and ny >= 0 and ny < rows then
                    local ni = ny * cols + nx + 1
                    if not closed[ni] and self:StepAllowed(cx, cy, nx, ny) then
                        local ng = cur.g + dir[3]
                        local old = gScore[ni]
                        if not old or ng < old - 1e-12 then
                            gScore[ni] = ng
                            cameFrom[ni] = ci
                            Push({idx = ni, g = ng, f = ng + Heuristic(nx, ny)})
                        end
                    end
                end
            end
        end
    end
    return nil
end

function Grid:Solve(start, goal)
    local six, siy = self:Connect(start)
    local gix, giy = self:Connect(goal)
    if not six or not gix then return nil end
    if self:SegmentValid(start, goal) then return {start, goal} end
    local cols = self.cols
    local startIdx = siy * cols + six + 1
    local goalIdx = giy * cols + gix + 1
    if self.reachable and not (self.reachable[startIdx] and self.reachable[goalIdx]) then
        return nil
    end
    local nodes
    if startIdx == goalIdx then
        nodes = {startIdx}
    else
        nodes = self:Search(startIdx, goalIdx, gix, giy)
        if not nodes then return nil end
    end
    local raw = {}
    local function Add(p)
        local last = raw[#raw]
        if not last or last.X ~= p.X or last.Y ~= p.Y or last.Z ~= p.Z then
            raw[#raw + 1] = p
        end
    end
    Add(start)
    for i = 1, #nodes do
        local idx = nodes[i]
        local ix = (idx - 1) % cols
        local iy = math.floor((idx - 1) / cols)
        Add(self:NodePoint(ix, iy))
    end
    Add(goal)
    local path = {raw[1]}
    local i = 1
    while i < #raw do
        local nextIndex = i + 1
        for j = #raw, i + 2, -1 do
            if self:SegmentValid(raw[i], raw[j]) then
                nextIndex = j
                break
            end
        end
        path[#path + 1] = raw[nextIndex]
        i = nextIndex
    end
    return path
end

function Grid:FindPath(start, goal)
    if not self.built then return nil end
    if type(start) ~= "table" or type(goal) ~= "table" then return nil end
    if not (IsFinite(start.X) and IsFinite(start.Y) and IsFinite(start.Z)
        and IsFinite(goal.X) and IsFinite(goal.Y) and IsFinite(goal.Z)) then
        return nil
    end
    local key = PointKey(start) .. "|" .. PointKey(goal)
    local cached = self.cache[key]
    if cached ~= nil then
        if cached == false then return nil end
        return cached
    end
    -- 调用方可能在下一次移动时复用坐标表。
    local result = self:Solve({X = start.X, Y = start.Y, Z = start.Z},
        {X = goal.X, Y = goal.Y, Z = goal.Z})
    if self.cacheCount >= CACHE_LIMIT then
        self.cache = {}
        self.cacheCount = 0
    end
    self.cache[key] = result or false
    self.cacheCount = self.cacheCount + 1
    return result
end

-- 查询位置使用脚底坐标，胶囊扫掠转到中心坐标。
function Nav.NewClientQueries(config)
    if UGCGameSystem.IsServer() or type(config) ~= "table" then return nil end
    local context = config.WorldContext
    local top, bottom = config.GroundTopZ, config.GroundBottomZ
    local radius, half = config.CapsuleRadius, config.CapsuleHalfHeight
    if context == nil or not (IsFinite(top) and IsFinite(bottom) and bottom < top)
        or not (IsFinite(radius) and radius > 0)
        or not (IsFinite(half) and half >= radius) then
        return nil
    end
    local ignored = {}
    if type(config.IgnoreActors) == "table" then
        for i = 1, #config.IgnoreActors do
            ignored[i] = config.IgnoreActors[i]
        end
    end
    -- UGC 单次查询封装缺少调试参数，客户端会逐次报绑定警告。
    local color = UGCObjectUtility.NewStruct("LinearColor")
    local channel = ETraceTypeQuery.TraceTypeQuery1
    local function sample(x, y)
        local bHit, hit = KismetSystemLibrary.LineTraceSingle(context,
            Vector.New(x, y, top), Vector.New(x, y, bottom), channel, false, ignored,
            EDrawDebugTrace.None, nil, true, color, color, 0)
        if bHit and hit and hit.bBlockingHit and hit.ImpactPoint then
            return hit.ImpactPoint.Z
        end
        return nil
    end
    -- 从脚底扣除可迈过的台阶高度并留 1 cm 间隙，保持头顶净空不变。
    local function clear(a, b, maxRise)
        local lift = math.min(((maxRise or 0) + 1) / 2, half - radius)
        local offset = half + lift
        local bHit, hit = KismetSystemLibrary.CapsuleTraceSingle(context,
            Vector.New(a.X, a.Y, a.Z + offset), Vector.New(b.X, b.Y, b.Z + offset),
            radius, half - lift, channel, false, ignored, EDrawDebugTrace.None, nil, true, color, color, 0)
        return bHit == false and not (hit and hit.bStartPenetrating)
    end
    return sample, clear
end

return Nav
