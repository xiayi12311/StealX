local Grid = {}

Grid.ChunkSide = 8
Grid.DefaultCellSizeCm = 25
Grid.DefaultCellCount = 50
Grid.DefaultFaces = 32 -- Top only.

local faceBits = {1, 2, 4, 8, 16, 32}

function Grid.IsFinite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

function Grid.Clamp(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, value))
end

function Grid.Dimension(value)
    return Grid.IsFinite(value) and Grid.Clamp(math.floor(value), 1, 256) or Grid.DefaultCellCount
end

function Grid.Create(countX, countY, countZ, cellSize, faces)
    local size = Grid.IsFinite(cellSize) and Grid.Clamp(cellSize, 1, 1000) or Grid.DefaultCellSizeCm
    local mask = Grid.IsFinite(faces) and math.floor(faces) or Grid.DefaultFaces
    local solid = {Grid.Dimension(countX), Grid.Dimension(countY), Grid.Dimension(countZ)}
    local field = {
        spacing = size, band = 3 * size, exposed = {}, solid = solid,
        solidMin = {}, solidMax = {}, counts = {}, chunks = {}, pageCounts = {},
        origin = {}, pages = {}, edited = {}, pageCount = 0,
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

function Grid.GetSizeCm(field)
    return {X = field.solid[1] * field.spacing, Y = field.solid[2] * field.spacing,
        Z = field.solid[3] * field.spacing}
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

function Grid.Gradient(field, x, y, z)
    local sample = Grid.Sample
    return sample(field, x + 1, y, z) - sample(field, x - 1, y, z),
        sample(field, x, y + 1, z) - sample(field, x, y - 1, z),
        sample(field, x, y, z + 1) - sample(field, x, y, z - 1)
end

function Grid.WriteSample(field, x, y, z, value)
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
    -- One cell of extra overlap on each side feeds the central-difference normals.
    for cz = floor(max(0, z - 2) / side), floor(min(counts[3] - 1, z + 1) / side) do
        for cy = floor(max(0, y - 2) / side), floor(min(counts[2] - 1, y + 1) / side) do
            for cx = floor(max(0, x - 2) / side), floor(min(counts[1] - 1, x + 1) / side) do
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

function Grid.SubtractSphere(field, center, radius)
    local edit = {changedSamples = 0, chunks = {}, changedRows = {}}
    if not center or not Grid.IsFinite(center.X) or not Grid.IsFinite(center.Y)
        or not Grid.IsFinite(center.Z) or not Grid.IsFinite(radius) or radius <= 0 then
        return edit
    end
    local reach = radius + field.band
    if not Grid.IsFinite(reach) then return edit end
    local origin, spacing = field.origin, field.spacing
    local coords, lower, upper = {center.X, center.Y, center.Z}, {}, {}
    for axis = 1, 3 do
        local lattice = (coords[axis] - origin[axis]) / spacing
        local extent = reach / spacing
        if not Grid.IsFinite(lattice) or not Grid.IsFinite(extent) then return edit end
        lower[axis] = Grid.Clamp(math.ceil(lattice - extent), 0, field.counts[axis] + 1)
        upper[axis] = Grid.Clamp(math.floor(lattice + extent), -1, field.counts[axis])
    end
    local reachSquared, seen = reach * reach, {}
    for z = lower[3], upper[3] do
        local dz = origin[3] + z * spacing - center.Z
        for y = lower[2], upper[2] do
            local dy = origin[2] + y * spacing - center.Y
            local span
            for x = lower[1], upper[1] do
                local dx = origin[1] + x * spacing - center.X
                local distanceSquared = dx * dx + dy * dy + dz * dz
                if distanceSquared < reachSquared then
                    local value = math.min(field.band, radius - math.sqrt(distanceSquared))
                    if value > Grid.Sample(field, x, y, z) then
                        Grid.WriteSample(field, x, y, z, value)
                        edit.changedSamples = edit.changedSamples + 1
                        if span and span.lastX == x - 1 then
                            span.lastX = x
                        else
                            span = {firstX=x, lastX=x, y=y, z=z}
                            edit.changedRows[#edit.changedRows + 1] = span
                        end
                        Grid.MarkDirty(field, edit.chunks, seen, x, y, z)
                    end
                end
            end
        end
    end
    return edit
end

return Grid
