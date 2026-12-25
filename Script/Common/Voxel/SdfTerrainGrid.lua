local Grid = {}

Grid.ChunkSide = 8
Grid.DefaultCellSizeCm = 50
Grid.DefaultCellCount = 50
Grid.DefaultFaces = 32 -- Top only.

local faceBits = {1, 2, 4, 8, 16, 32}

function Grid.IsFinite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

-- 顶点血量与武器等级使用蓝图 int32 的正整数范围。
function Grid.PositiveInt(value)
    if Grid.IsFinite(value) and value >= 1 and value <= 2147483647 and value % 1 == 0 then return value end
end

function Grid.Clamp(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, value))
end

function Grid.Dimension(value)
    return Grid.IsFinite(value) and Grid.Clamp(math.floor(value), 1, 256) or Grid.DefaultCellCount
end

function Grid.Create(countX, countY, countZ, cellSize, faces, bEnableInterpolation)
    local size = Grid.IsFinite(cellSize) and Grid.Clamp(cellSize, 1, 1000) or Grid.DefaultCellSizeCm
    local mask = Grid.IsFinite(faces) and math.floor(faces) or Grid.DefaultFaces
    local solid = {Grid.Dimension(countX), Grid.Dimension(countY), Grid.Dimension(countZ)}
    local field = {
        spacing = size, band = 3 * size, exposed = {}, solid = solid,
        bEnableInterpolation = bEnableInterpolation == true,
        solidMin = {}, solidMax = {}, counts = {}, chunks = {}, pageCounts = {},
        origin = {}, pages = {}, edited = {}, cellMasks = {}, pageCount = 0,
    }
    for face, bit in ipairs(faceBits) do
        field.exposed[face] = math.floor(mask / bit) % 2 == 1
    end
    for axis = 1, 3 do
        field.solidMin[axis] = field.exposed[axis * 2 - 1] and 1 or 0
        field.solidMax[axis] = field.solidMin[axis] + solid[axis]
        field.counts[axis] = field.solidMax[axis] + (field.exposed[axis * 2] and 1 or 0)
        field.chunks[axis] = math.ceil(field.counts[axis] / Grid.ChunkSide)
        field.pageCounts[axis] = math.floor(field.counts[axis] / Grid.ChunkSide) + 1
        field.origin[axis] = -size * (field.solidMin[axis] + solid[axis] * 0.5)
    end
    field.origin[3] = -size * field.solidMax[3]
    return field
end

-- 逻辑盒按实心格裁剪。与不可挖格共用的边界格点保持原值，外露面仍可写入。
function Grid.CreateDigRegion(field, cellsX, cellsY, cellsZ, offsetX, offsetY, offsetZ)
    -- 已放置的旧实例可能把新增整数字段保留为 0，与构造脚本使用相同的默认格数。
    local size = {cellsX > 0 and cellsX or 10, cellsY > 0 and cellsY or 10, cellsZ > 0 and cellsZ or field.solid[3]}
    local offset = {offsetX, offsetY, math.max(0, offsetZ)}
    local region = {first={}, last={}, lower={}, upper={}, writeMin={}, writeMax={},
        inward={{}, {}, {}}}
    for axis = 1, 3 do
        local count = field.solid[axis]
        local start = math.floor((count - size[axis]) / 2) + offset[axis]
        if axis == 3 then start = count - offset[axis] - size[axis] end
        local first = field.solidMin[axis] + Grid.Clamp(start, 0, count)
        local last = field.solidMin[axis] + Grid.Clamp(start + size[axis], 0, count)
        region.first[axis], region.last[axis] = first, last
        region.lower[axis] = field.origin[axis] + first * field.spacing
        region.upper[axis] = field.origin[axis] + last * field.spacing
        region.writeMin[axis] = first == field.solidMin[axis] and 0 or first + 1
        region.writeMax[axis] = last == field.solidMax[axis] and field.counts[axis] or last - 1
        if first < region.writeMin[axis] then region.inward[axis][first] = first + 1 end
        if last > region.writeMax[axis] then region.inward[axis][last] = last - 1 end
        if first >= last or region.writeMin[axis] > region.writeMax[axis] then region.bEmpty = true end
    end
    return region
end

function Grid.GetSizeCm(field)
    return {X = field.solid[1] * field.spacing, Y = field.solid[2] * field.spacing,
        Z = field.solid[3] * field.spacing}
end

-- 局部厘米范围与写入格点范围不同。标记和禁放判断共用裁剪后的盒子。
function Grid.GetDigBounds(field)
    local region = field.digRegion
    if region then
        if region.bEmpty then return end
        return region.lower, region.upper
    end
    local size = Grid.GetSizeCm(field)
    return {-size.X/2, -size.Y/2, -size.Z}, {size.X/2, size.Y/2, 0}
end

function Grid.Position(field, x, y, z)
    local spacing, origin = field.spacing, field.origin
    return origin[1] + x * spacing, origin[2] + y * spacing, origin[3] + z * spacing
end

function Grid.InitialDistance(field, x, y, z)
    local exposed, lower, upper = field.exposed, field.solidMin, field.solidMax
    local distance = math.max(-3,
        exposed[1] and lower[1] - x or -3, exposed[2] and x - upper[1] or -3,
        exposed[3] and lower[2] - y or -3, exposed[4] and y - upper[2] or -3,
        exposed[5] and lower[3] - z or -3, exposed[6] and z - upper[3] or -3)
    return math.min(3, distance) * field.spacing
end

function Grid.PageKey(field, x, y, z)
    local floor, side = math.floor, Grid.ChunkSide
    return 1 + floor(x / side) + field.pageCounts[1] *
        (floor(y / side) + field.pageCounts[2] * floor(z / side))
end

-- 仅供本模块查找页内采样点使用。
function Grid.PageOffset(x, y, z)
    local side = Grid.ChunkSide
    return 1 + x % side + side * (y % side + side * (z % side))
end

function Grid.ChunkKey(field, x, y, z)
    return 1 + x + field.chunks[1] * (y + field.chunks[2] * z)
end

function Grid.Sample(field, x, y, z)
    local counts = field.counts
    if x >= 0 and y >= 0 and z >= 0 and x <= counts[1] and y <= counts[2] and z <= counts[3] then
        local page = field.pages[Grid.PageKey(field, x, y, z)]
        local value = page and page[Grid.PageOffset(x, y, z)]
        if value ~= nil then return value end
    end
    return Grid.InitialDistance(field, x, y, z)
end

-- 内侧相邻格点挖空后，将交点贴到可挖盒内边界。笔刷、血量和回滚仍读原始距离。
function Grid.SurfaceSample(field, x, y, z)
    local value = Grid.Sample(field, x, y, z)
    local region = field.digRegion
    if value >= 0 or not region or region.bEmpty then return value end
    local inward = region.inward
    local ix, iy, iz = inward[1][x], inward[2][y], inward[3][z]
    -- 棱和角同时向内取样，不能沿另一个受保护的面取样。
    if (ix or iy or iz) and Grid.Sample(field, ix or x, iy or y, iz or z) > 0 then return 0, true end
    return value
end

-- 仅当格子同时贴着至少两面内边界，且可写角点全部挖空，才移除对角线留下的楔形残块。
function Grid.IsOpenDigCorner(field, x, y, z)
    local region = field.digRegion
    if not region or region.bEmpty then return false end
    local first, last = region.first, region.last
    if x < first[1] or x >= last[1] or y < first[2] or y >= last[2] or z < first[3] or z >= last[3] then
        return false
    end
    local inward = region.inward
    local ix = inward[1][x] or inward[1][x+1]
    local iy = inward[2][y] or inward[2][y+1]
    local iz = inward[3][z] or inward[3][z+1]
    if not ((ix and iy) or (ix and iz) or (iy and iz)) then return false end
    return Grid.Sample(field, ix or x, iy or y, iz or z) > 0
        and Grid.Sample(field, ix or x+1, iy or y+1, iz or z+1) > 0
end

-- 用表面提取的同一条体对角线判断局部点是否在实体内。
function Grid.IsSolidAt(field, px, py, pz)
    local point = {px, py, pz}
    local cell, axes = {}, {}
    for axis = 1, 3 do
        local sample = (point[axis] - field.origin[axis]) / field.spacing
        if sample <= field.solidMin[axis] or sample >= field.solidMax[axis] then return false end
        local first = math.floor(sample)
        cell[axis], axes[axis] = first, {axis=axis, fraction=sample-first}
    end
    table.sort(axes, function(a,b) return a.fraction > b.fraction end)
    local sample = field.digRegion and Grid.SurfaceSample or Grid.Sample
    local x, y, z = cell[1], cell[2], cell[3]
    local value, bClipped, bHasAir = 0, false, false
    for index = 0, 3 do
        local high = index == 0 and 1 or axes[index].fraction
        local low = index == 3 and 0 or axes[index+1].fraction
        local distance, bBoundary = sample(field, cell[1], cell[2], cell[3])
        if high > low then
            if bBoundary then bClipped = true end
            if distance > 0 then bHasAir = true end
        end
        if not field.bEnableInterpolation then
            distance = distance < 0 and -1 or (distance > 0 and 1 or 0)
        end
        value = value + distance * (high-low)
        if index < 3 then
            local axis = axes[index+1].axis
            cell[axis] = cell[axis] + 1
        end
    end
    -- 未跨入空气时保留原实体，防止墙外与顶面交界的四面体全为零。
    return value < 0 or (bClipped and not bHasAir and not Grid.IsOpenDigCorner(field, x, y, z))
end

function Grid.Gradient(field, x, y, z)
    local sample = Grid.Sample
    return sample(field, x + 1, y, z) - sample(field, x - 1, y, z),
        sample(field, x, y + 1, z) - sample(field, x, y - 1, z),
        sample(field, x, y, z + 1) - sample(field, x, y, z - 1)
end

-- 每个采样点最多影响八个格子。仅符号或零值状态改变时丢弃对应掩码。
function Grid.InvalidateCellMasks(field, x, y, z, previous, value)
    local masks = field.cellMasks
    if not masks or ((previous <= 0) == (value <= 0) and (previous == 0) == (value == 0)) then return end
    local counts = field.counts
    local sizeX, sizeY = counts[1], counts[2]
    for cz = math.max(0, z - 1), math.min(z, counts[3] - 1) do
        for cy = math.max(0, y - 1), math.min(y, counts[2] - 1) do
            local row = sizeX * (cy + sizeY * cz)
            for cx = math.max(0, x - 1), math.min(x, sizeX - 1) do
                masks[row + cx] = nil
            end
        end
    end
end

function Grid.WriteSample(field, x, y, z, value, previous)
    if field.cellMasks then
        Grid.InvalidateCellMasks(field, x, y, z, previous or Grid.Sample(field, x, y, z), value)
    end
    local key = Grid.PageKey(field, x, y, z)
    local page = field.pages[key]
    if not page then
        page = {}
        field.pages[key] = page
        field.pageCount = field.pageCount + 1
    end
    page[Grid.PageOffset(x, y, z)] = value
end

function Grid.ChunkBounds(field, chunk)
    local side, counts = Grid.ChunkSide, field.counts
    local x, y, z = chunk[1] * side, chunk[2] * side, chunk[3] * side
    return {x, y, z}, {math.min(x + side, counts[1]), math.min(y + side, counts[2]),
        math.min(z + side, counts[3])}
end

function Grid.FaceInChunk(field, face, base, last)
    if not field.exposed[face] then return false end
    local axis = math.ceil(face / 2)
    local u, v = axis % 3 + 1, (axis + 1) % 3 + 1
    local layer = face % 2 == 0 and field.solidMax[axis] or field.solidMin[axis] - 1
    return base[axis] <= layer and layer < last[axis]
        and math.max(base[u], field.solidMin[u]) < math.min(last[u], field.solidMax[u])
        and math.max(base[v], field.solidMin[v]) < math.min(last[v], field.solidMax[v])
end

function Grid.InitialSurfaceChunks(field)
    local result = {}
    for z = 0, field.chunks[3] - 1 do
        for y = 0, field.chunks[2] - 1 do
            for x = 0, field.chunks[1] - 1 do
                local chunk = {x, y, z, key = Grid.ChunkKey(field, x, y, z)}
                local base, last = Grid.ChunkBounds(field, chunk)
                for face = 1, 6 do
                    if Grid.FaceInChunk(field, face, base, last) then
                        result[#result + 1] = chunk
                        break
                    end
                end
            end
        end
    end
    return result
end

function Grid.MarkDirty(field, dirty, seen, x, y, z)
    local floor, min, max, side = math.floor, math.min, math.max, Grid.ChunkSide
    local counts = field.counts
    local coreX0, coreX1 = floor(max(0, x - 1) / side), floor(min(counts[1] - 1, x) / side)
    local coreY0, coreY1 = floor(max(0, y - 1) / side), floor(min(counts[2] - 1, y) / side)
    local coreZ0, coreZ1 = floor(max(0, z - 1) / side), floor(min(counts[3] - 1, z) / side)
    local haloX0, haloX1 = floor(max(0, x - 2) / side), floor(min(counts[1] - 1, x + 1) / side)
    -- 与表面脏行使用相同的单轴扩张，跳过只与扩张盒的角或棱相交的区块。
    for cz = floor(max(0, z - 2) / side), floor(min(counts[3] - 1, z + 1) / side) do
        local bCoreZ = cz >= coreZ0 and cz <= coreZ1
        for cy = floor(max(0, y - 2) / side), floor(min(counts[2] - 1, y + 1) / side) do
            local bCoreY = cy >= coreY0 and cy <= coreY1
            if bCoreZ or bCoreY then
                local bCoreYZ = bCoreZ and bCoreY
                for cx = bCoreYZ and haloX0 or coreX0, bCoreYZ and haloX1 or coreX1 do
                    local key = Grid.ChunkKey(field, cx, cy, cz)
                    if not seen[key] then
                        dirty[#dirty + 1] = {cx, cy, cz, key = key, bWasEdited = field.edited[key] == true}
                        seen[key] = true
                        field.edited[key] = true
                    end
                end
            end
        end
    end
end

-- 只刷新共享受伤格点的显示网格。未切削的区块还没有内部切面。
function Grid.MarkWoundChunks(field, edit, x, y, z, bInterior, sampleKey)
    local floor, max, min, side = math.floor, math.max, math.min, Grid.ChunkSide
    local counts, lo, hi, exposed = field.counts, field.solidMin, field.solidMax, field.exposed
    for cz = floor(max(0, z - 1) / side), floor(min(counts[3] - 1, z) / side) do
        for cy = floor(max(0, y - 1) / side), floor(min(counts[2] - 1, y) / side) do
            for cx = floor(max(0, x - 1) / side), floor(min(counts[1] - 1, x) / side) do
                local key = Grid.ChunkKey(field, cx, cy, cz)
                -- 未切开的面只归外侧那层格子。共享格点的另一侧可能只画相反的面。
                local bVisible = field.edited[key] or not bInterior and (not field.bTrackCracks
                    or exposed[1] and x == lo[1] and cx == 0 or exposed[2] and x == hi[1] and cx == floor(x / side)
                    or exposed[3] and y == lo[2] and cy == 0 or exposed[4] and y == hi[2] and cy == floor(y / side)
                    or exposed[5] and z == lo[3] and cz == 0 or exposed[6] and z == hi[3] and cz == floor(z / side))
                if bVisible then
                    local chunk = edit.woundChunks[key]
                    if not chunk then
                        chunk = {cx, cy, cz, key=key, bVisualOnly=true}
                        if field.bTrackCracks then chunk.crackKeys = {} end
                        edit.woundChunks[key] = chunk
                    end
                    if chunk.crackKeys then chunk.crackKeys[sampleKey] = true end
                end
            end
        end
    end
end

function Grid.VertexKey(field, x, y, z)
    local counts = field.counts
    return x + (counts[1] + 1) * (y + (counts[2] + 1) * z)
end

-- 原始平面顶点与格点重合。内部切面由 Surface 在提取时记录实心端。
function Grid.SurfaceVertexKey(field, point)
    local origin, spacing = field.origin, field.spacing
    local x = math.floor((point.X - origin[1]) / spacing + 0.5)
    local y = math.floor((point.Y - origin[2]) / spacing + 0.5)
    local z = math.floor((point.Z - origin[3]) / spacing + 0.5)
    return Grid.VertexKey(field, x, y, z)
end

function Grid.IsWoundedSurfaceVertex(field, point)
    return field.vertexHealth[Grid.SurfaceVertexKey(field, point)] ~= nil
end

function Grid.IsFiniteVector(value)
    return value and Grid.IsFinite(value.X) and Grid.IsFinite(value.Y) and Grid.IsFinite(value.Z)
end

-- Box half-axes carry orientation and extent together in the edit record.
function Grid.GetBoxAxis(halfAxis)
    if not Grid.IsFiniteVector(halfAxis) then return end
    local length = math.sqrt(halfAxis.X ^ 2 + halfAxis.Y ^ 2 + halfAxis.Z ^ 2)
    if not Grid.IsFinite(length) or length <= 0 then return end
    return {X=halfAxis.X / length, Y=halfAxis.Y / length, Z=halfAxis.Z / length, length=length}
end

-- 仅供本模块使用，采样盒包含体素共用的格点。
function Grid.IsProtected(boxes, x, y, z)
    for _, box in ipairs(boxes) do
        if x >= box[1] and x <= box[4] and y >= box[2] and y <= box[5] and z >= box[3] and z <= box[6] then
            return true
        end
    end
    return false
end

-- 仅供本模块使用。同一击的多个形状共享扣血结果。
function Grid.ApplyVertexDamage(healthHit, edit, key)
    local remaining = healthHit.afterHit[key]
    if remaining ~= nil then return remaining == 0, false end

    local previous = healthHit.remaining[key]
    if edit.undo then edit.undo.health[key] = previous or 0 end
    remaining = math.max(0, (previous or healthHit.maxHealth) - healthHit.damage)
    healthHit.afterHit[key] = remaining
    healthHit.remaining[key] = remaining > 0 and remaining or nil
    edit.damagedSamples = edit.damagedSamples + 1
    return remaining == 0, remaining > 0 and (previous == nil or healthHit.bTrackCracks)
end

-- 按单个笔刷形状更新受影响且未受保护的采样点。
function Grid.ApplyBrushShape(field, shape, edit, seenChunks, seenSamples, protection, healthHit, classChanges)
    local center, radius = shape.center, shape.radius
    if not Grid.IsFiniteVector(center) then return end

    local band, spacing, origin = field.band, field.spacing, field.origin
    local padding = healthHit and 0 or band
    local minimumValue = -padding
    local bounds, boxX, boxY, boxZ, halfX, halfY, halfZ, inverseLengthSquared
    local reachSquared
    if shape.boxAxes then
        local halfAxes = shape.boxAxes
        boxX, boxY, boxZ = Grid.GetBoxAxis(halfAxes[1]), Grid.GetBoxAxis(halfAxes[2]), Grid.GetBoxAxis(halfAxes[3])
        if not (boxX and boxY and boxZ) then return end
        bounds = {
            padding + math.abs(halfAxes[1].X) + math.abs(halfAxes[2].X) + math.abs(halfAxes[3].X),
            padding + math.abs(halfAxes[1].Y) + math.abs(halfAxes[2].Y) + math.abs(halfAxes[3].Y),
            padding + math.abs(halfAxes[1].Z) + math.abs(halfAxes[2].Z) + math.abs(halfAxes[3].Z),
        }
    else
        if not Grid.IsFinite(radius) or radius <= 0 then return end
        local reach = radius + padding
        reachSquared = reach * reach
        if not Grid.IsFinite(reachSquared) then return end
        halfX, halfY, halfZ = 0, 0, 0
        if shape.halfAxis then
            if not Grid.IsFiniteVector(shape.halfAxis) then return end
            halfX, halfY, halfZ = shape.halfAxis.X, shape.halfAxis.Y, shape.halfAxis.Z
            local lengthSquared = halfX * halfX + halfY * halfY + halfZ * halfZ
            if not Grid.IsFinite(lengthSquared) then return end
            if lengthSquared > 0 then inverseLengthSquared = 1 / lengthSquared end
        end
        bounds = {reach + math.abs(halfX), reach + math.abs(halfY), reach + math.abs(halfZ)}
    end

    local region = field.digRegion
    if region and region.bEmpty then return end
    local coords, lower, upper = {center.X, center.Y, center.Z}, {}, {}
    for axis = 1, 3 do
        local lattice = (coords[axis] - origin[axis]) / spacing
        local extent = bounds[axis] / spacing
        if not Grid.IsFinite(lattice) or not Grid.IsFinite(extent) then return end
        lower[axis] = Grid.Clamp(math.ceil(lattice - extent), 0, field.counts[axis] + 1)
        upper[axis] = Grid.Clamp(math.floor(lattice + extent), -1, field.counts[axis])
        if region then
            -- 偏移形状本身与区域分离时，连同窄带一起跳过。
            local halfExtent = bounds[axis] - padding
            if coords[axis] + halfExtent < region.lower[axis] or coords[axis] - halfExtent > region.upper[axis] then return end
            lower[axis] = math.max(lower[axis], region.writeMin[axis])
            upper[axis] = math.min(upper[axis], region.writeMax[axis])
            if lower[axis] > upper[axis] then return end
        end
    end

    local boxes
    for _, box in pairs(protection or {}) do
        if box[1] <= upper[1] and box[4] >= lower[1] and box[2] <= upper[2] and box[5] >= lower[2]
            and box[3] <= upper[3] and box[6] >= lower[3] then
            boxes = boxes or {}
            boxes[#boxes + 1] = box
            edit.protected[box] = true
        end
    end

    local spanX, spanY = field.counts[1] + 1, field.counts[2] + 1
    for z = lower[3], upper[3] do
        local dz = origin[3] + z * spacing - center.Z
        for y = lower[2], upper[2] do
            local dy = origin[2] + y * spacing - center.Y
            local span
            for x = lower[1], upper[1] do
                local dx = origin[1] + x * spacing - center.X
                local value
                if boxX then
                    local qx = math.abs(dx * boxX.X + dy * boxX.Y + dz * boxX.Z) - boxX.length
                    local qy = math.abs(dx * boxY.X + dy * boxY.Y + dz * boxY.Z) - boxY.length
                    local qz = math.abs(dx * boxZ.X + dy * boxZ.Y + dz * boxZ.Z) - boxZ.length
                    local ox, oy, oz = math.max(qx, 0), math.max(qy, 0), math.max(qz, 0)
                    value = -math.sqrt(ox * ox + oy * oy + oz * oz) - math.min(math.max(qx, qy, qz), 0)
                else
                    local px, py, pz = dx, dy, dz
                    if inverseLengthSquared then
                        -- Project onto the capsule's center segment; its endpoints are the cap centers.
                        local t = Grid.Clamp((dx * halfX + dy * halfY + dz * halfZ) * inverseLengthSquared, -1, 1)
                        px, py, pz = dx - t * halfX, dy - t * halfY, dz - t * halfZ
                    end
                    local distanceSquared = px * px + py * py + pz * pz
                    if distanceSquared < reachSquared then value = radius - math.sqrt(distanceSquared) end
                end
                if value and value > minimumValue then
                    value = math.min(band, value)
                    local previous = Grid.Sample(field, x, y, z)
                    local key = (seenSamples or healthHit or classChanges) and x + spanX * (y + spanY * z)
                    -- 已在这次命中归零的顶点可以继续取组合笔刷中更大的切削值。
                    local bWouldCut = value > previous
                        and (not healthHit or previous <= 0 or healthHit.afterHit[key] == 0)
                    if bWouldCut and boxes and Grid.IsProtected(boxes, x, y, z) then
                        edit.protectedWrites = edit.protectedWrites + 1
                    elseif bWouldCut then
                        local bCut, bRefreshWound = true, false
                        if healthHit then bCut, bRefreshWound = Grid.ApplyVertexDamage(healthHit, edit, key) end
                        if edit.woundChunks and bRefreshWound and (previous == 0 or field.bTrackCracks) then
                            Grid.MarkWoundChunks(field, edit, x, y, z, previous < 0, key)
                        end
                        if bCut then
                            if edit.undo then
                                local samples = edit.undo.samples
                                samples[#samples + 1] = {x,y,z,previous}
                            end
                            Grid.WriteSample(field, x, y, z, value, previous)
                            if classChanges and not classChanges[key]
                                and ((previous <= 0) ~= (value <= 0) or (previous == 0) ~= (value == 0)) then
                                classChanges[key] = true
                                edit.classChangedSamples = edit.classChangedSamples + 1
                            end
                            if not seenSamples or not seenSamples[key] then
                                if seenSamples then seenSamples[key] = true end
                                edit.changedSamples = edit.changedSamples + 1
                                if span and span.lastX == x - 1 then
                                    span.lastX = x
                                else
                                    span = {firstX=x, lastX=x, y=y, z=z}
                                    edit.changedRows[#edit.changedRows + 1] = span
                                end
                                Grid.MarkDirty(field, edit.chunks, seenChunks, x, y, z)
                            end
                        end
                    end
                end
            end
        end
    end
end

function Grid.SubtractBrush(field, shapes, protection, vertexDamage, vertexMaxHealth, bTrackWounds, bJournal, bTrackClasses)
    local edit = {changedSamples=0, damagedSamples=0, protectedWrites=0, chunks={}, changedRows={}, protected={}}
    if bJournal then edit.undo = {samples={},health={},crackMaxHealth=field.crackMaxHealth} end
    if vertexDamage and bTrackWounds then edit.woundChunks = {} end
    local seenChunks, seenSamples = {}, #shapes > 1 and {} or nil
    local healthHit
    if vertexDamage then
        -- 默认血量隐含存储，只保留尚未归零的受伤顶点。
        field.vertexHealth = field.vertexHealth or {}
        healthHit = {remaining=field.vertexHealth, afterHit={}, damage=vertexDamage, maxHealth=vertexMaxHealth}
        if field.bTrackCracks then
            -- 满血取自专服操作，避免客户端误用地形蓝图的区域回退值。
            field.crackMaxHealth = vertexMaxHealth
            healthHit.bTrackCracks = true
        end
    end
    local classChanges = bTrackClasses and {}
    if classChanges then edit.classChangedSamples = 0 end
    for _, shape in ipairs(shapes) do
        Grid.ApplyBrushShape(field, shape, edit, seenChunks, seenSamples, protection, healthHit, classChanges)
    end
    return edit
end

-- 按相反顺序恢复一次客户端预测，复合笔刷可能多次写入同一采样点。
function Grid.UndoEdit(field, edit)
    local undo = edit.undo
    if not undo then return end
    for i = #undo.samples, 1, -1 do
        local sample = undo.samples[i]
        local x, y, z, previous = sample[1], sample[2], sample[3], sample[4]
        local key, offset = Grid.PageKey(field, x, y, z), Grid.PageOffset(x, y, z)
        local page = field.pages[key]
        if previous == Grid.InitialDistance(field, x, y, z) then
            if page then
                if page[offset] ~= nil then Grid.InvalidateCellMasks(field, x, y, z, page[offset], previous) end
                page[offset] = nil
                if not next(page) then field.pages[key], field.pageCount = nil, field.pageCount - 1 end
            end
        else
            Grid.WriteSample(field, x, y, z, previous)
        end
    end
    for key, previous in pairs(undo.health) do field.vertexHealth[key] = previous > 0 and previous or nil end
    if field.bTrackCracks then field.crackMaxHealth = undo.crackMaxHealth end
end

function Grid.SubtractSphere(field, center, radius)
    return Grid.SubtractBrush(field, {{center=center, radius=radius}})
end

return Grid
