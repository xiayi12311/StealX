local Grid = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainGrid")
local Surface = {}

local corners = {
    {0,0,0}, {1,0,0}, {1,1,0}, {0,1,0},
    {0,0,1}, {1,0,1}, {1,1,1}, {0,1,1},
}
-- Use one body diagonal and identical face diagonals in all cells.
local tetrahedra = {
    {1,2,3,7}, {1,2,6,7}, {1,4,3,7}, {1,4,8,7}, {1,5,6,7}, {1,5,8,7},
}
local faceNormals = {
    {X=-1,Y=0,Z=0}, {X=1,Y=0,Z=0}, {X=0,Y=-1,Z=0},
    {X=0,Y=1,Z=0}, {X=0,Y=0,Z=-1}, {X=0,Y=0,Z=1},
}
local nodeSide = Grid.ChunkSide + 1
local nodeCount = nodeSide ^ 3
local nodeSlab = nodeSide * nodeSide
local edgeKeyCount = nodeCount * nodeCount
local vertexKeyStride = edgeKeyCount + nodeCount
local cornerOffsets, cornerBits = {}, {}
for index, corner in ipairs(corners) do
    cornerOffsets[index] = corner[1] + nodeSide * (corner[2] + nodeSide * corner[3])
    cornerBits[index] = 2 ^ (index - 1)
end
local cellCases = {}

function Surface.FindNeighbors()
    local neighbors = {}
    for id, tetrahedron in ipairs(tetrahedra) do
        neighbors[id] = {}
        for opposite = 1, 4 do
            local face = {}
            for index, corner in ipairs(tetrahedron) do
                if index ~= opposite then face[#face + 1] = corners[corner] end
            end
            local offset = {0, 0, 0}
            for axis = 1, 3 do
                local value = face[1][axis]
                if face[2][axis] == value and face[3][axis] == value then offset[axis] = 2 * value - 1 end
            end
            for otherId, other in ipairs(tetrahedra) do
                if otherId ~= id or offset[1] ~= 0 or offset[2] ~= 0 or offset[3] ~= 0 then
                    local matches, otherOpposite = 0, nil
                    for _, corner in ipairs(other) do
                        local p = corners[corner]
                        local x, y, z = p[1] + offset[1], p[2] + offset[2], p[3] + offset[3]
                        local bMatches = false
                        for _, q in ipairs(face) do
                            if x == q[1] and y == q[2] and z == q[3] then bMatches = true break end
                        end
                        if bMatches then matches = matches + 1 else otherOpposite = {x, y, z} end
                    end
                    if matches == 3 then
                        neighbors[id][opposite] = {offset = offset, node = otherOpposite}
                        break
                    end
                end
            end
            assert(neighbors[id][opposite], "missing neighbor for SDF tetrahedron")
        end
    end
    return neighbors
end

local neighbors = Surface.FindNeighbors()

function Surface.NewGeometry()
    return {vertices = {}, normals = {}, indices = {}, uv = {}, faces = {}, visitedCells = 0}
end

function Surface.AppendVertex(field, geometry, x, y, z, normal, face)
    local index = #geometry.vertices + 1
    geometry.vertices[index] = {X=x, Y=y, Z=z}
    geometry.normals[index] = normal
    geometry.faces[index] = face or 0
    local tolerance = field.spacing * 1e-5
    local bWallX = math.abs(normal.X) == 1 and math.abs(math.abs(x) - field.solid[1] * field.spacing / 2) <= tolerance
    local bWallY = math.abs(normal.Y) == 1 and math.abs(math.abs(y) - field.solid[2] * field.spacing / 2) <= tolerance
    geometry.uv[index] = {X=(bWallX and y or x) / 100, Y=((bWallX or bWallY) and z or y) / 100}
    return index
end

function Surface.AppendTriangle(geometry, a, b, c)
    local index = #geometry.indices
    -- The OE mesh API takes UE winding and zero-based vertex indices.
    geometry.indices[index + 1], geometry.indices[index + 2], geometry.indices[index + 3] = a - 1, c - 1, b - 1
end

function Surface.PlaneVertex(field, geometry, face, i, j)
    local axis = math.ceil(face / 2)
    local u, v = axis % 3 + 1, (axis + 1) % 3 + 1
    local p = {}
    p[axis], p[u], p[v] = face % 2 == 0 and field.solidMax[axis] or field.solidMin[axis], i, j
    local x, y, z = Grid.Position(field, p[1], p[2], p[3])
    return Surface.AppendVertex(field, geometry, x, y, z, faceNormals[face], face)
end

function Surface.BuildInitialChunk(field, base, last)
    local geometry = Surface.NewGeometry()
    for face = 1, 6 do
        if Grid.FaceInChunk(field, face, base, last) then
            local axis = math.ceil(face / 2)
            local u, v = axis % 3 + 1, (axis + 1) % 3 + 1
            local u0, v0 = math.max(base[u], field.solidMin[u]), math.max(base[v], field.solidMin[v])
            local u1, v1 = math.min(last[u], field.solidMax[u]), math.min(last[v], field.solidMax[v])
            local a = Surface.PlaneVertex(field, geometry, face, u0, v0)
            local b = Surface.PlaneVertex(field, geometry, face, u1, v0)
            local c = Surface.PlaneVertex(field, geometry, face, u1, v1)
            local d = Surface.PlaneVertex(field, geometry, face, u0, v1)
            if face % 2 ~= 0 then b, d = d, b end
            Surface.AppendTriangle(geometry, a, b, c)
            Surface.AppendTriangle(geometry, a, c, d)
        end
    end
    return geometry
end

-- 仅供本模块计算区块内的采样点索引。
function Surface.NodeIndex(x, y, z)
    return 1 + x + nodeSide * (y + nodeSide * z)
end

-- A lattice point can be shared by several intersecting tetrahedron edges.
function Surface.GradientAt(state, index, x, y, z)
    local gx = state.gradientX[index]
    if gx ~= nil then return gx, state.gradientY[index], state.gradientZ[index] end
    local gy, gz
    local base, last = state.base, state.last
    if not state.bSparseSamples and x > base[1] and y > base[2] and z > base[3]
        and x < last[1] and y < last[2] and z < last[3] then
        local values, slab = state.values, nodeSide * nodeSide
        gx = values[index + 1] - values[index - 1]
        gy = values[index + nodeSide] - values[index - nodeSide]
        gz = values[index + slab] - values[index - slab]
    else
        gx, gy, gz = Grid.Gradient(state.field, x, y, z)
    end
    state.gradientX[index], state.gradientY[index], state.gradientZ[index] = gx, gy, gz
    return gx, gy, gz
end

function Surface.ResolveEdge(state, a, b)
    local pa, pb = corners[a], corners[b]
    local cell = state.cell
    local ax, ay, az = cell[1] + pa[1], cell[2] + pa[2], cell[3] + pa[3]
    local bx, by, bz = cell[1] + pb[1], cell[2] + pb[2], cell[3] + pb[3]
    local i, j = state.node + cornerOffsets[a], state.node + cornerOffsets[b]
    if i > j then i, j = j, i; ax, bx, ay, by, az, bz = bx, ax, by, ay, bz, az end
    local key = (i - 1) * nodeCount + j
    local vertex = state.edges[key]
    if vertex then return vertex end
    local da, db = state.values[i], state.values[j]
    local endpoint = da == 0 and i or (db == 0 and j or nil)
    vertex = endpoint and state.endpoints[endpoint]
    if not vertex then
        local field, base = state.field, state.base
        ax, ay, az = ax + base[1], ay + base[2], az + base[3]
        bx, by, bz = bx + base[1], by + base[2], bz + base[3]
        local x, y, z = Grid.Position(field, ax, ay, az)
        local x2, y2, z2 = Grid.Position(field, bx, by, bz)
        local gx, gy, gz = Surface.GradientAt(state, i, ax, ay, az)
        local gx2, gy2, gz2 = Surface.GradientAt(state, j, bx, by, bz)
        local t = da / (da - db)
        local dx, dy, dz = x2 - x, y2 - y, z2 - z
        local nx, ny, nz = gx + (gx2 - gx) * t, gy + (gy2 - gy) * t, gz + (gz2 - gz) * t
        local squared = nx * nx + ny * ny + nz * nz
        if squared <= 1e-12 then
            local sign = da <= 0 and 1 or -1
            nx, ny, nz = dx * sign, dy * sign, dz * sign
            squared = nx * nx + ny * ny + nz * nz
        end
        local invLength = 1 / math.sqrt(squared)
        if db == 0 then x, y, z = x2, y2, z2 else x, y, z = x + dx * t, y + dy * t, z + dz * t end
        vertex = Surface.AppendVertex(field, state.geometry, x, y, z,
            {X=nx * invLength, Y=ny * invLength, Z=nz * invLength})
        if endpoint then state.endpoints[endpoint] = vertex end
        if state.geometry.keys then
            state.geometry.keys[vertex] = endpoint and edgeKeyCount + endpoint or key
        end
    end
    state.edges[key] = vertex
    return vertex
end

function Surface.FlatVertex(state, face, index)
    local cache = state.flat[face]
    local vertex = cache[index]
    if not vertex then
        local p = state.geometry.vertices[index]
        vertex = Surface.AppendVertex(state.field, state.geometry, p.X, p.Y, p.Z, faceNormals[face], face)
        cache[index] = vertex
        local keys = state.geometry.keys
        if keys then keys[vertex] = keys[index] + vertexKeyStride * face end
    end
    return vertex
end

function Surface.AddTriangle(state, a, b, c, ox, oy, oz)
    if a == b or b == c or c == a then return end
    local geometry = state.geometry
    local p, q, r = geometry.vertices[a], geometry.vertices[b], geometry.vertices[c]
    local ux, uy, uz = q.X - p.X, q.Y - p.Y, q.Z - p.Z
    local vx, vy, vz = r.X - p.X, r.Y - p.Y, r.Z - p.Z
    local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
    if nx * nx + ny * ny + nz * nz < 1e-10 then return end
    if nx * ox + ny * oy + nz * oz < 0 then b, c = c, b end
    local tolerance = state.planeTolerance
    for _, plane in ipairs(state.planes) do
        local axis, value, face = plane.axis, plane.value, plane.face
        if math.abs(p[axis] - value) <= tolerance and math.abs(q[axis] - value) <= tolerance
            and math.abs(r[axis] - value) <= tolerance then
            a, b, c = Surface.FlatVertex(state, face, a), Surface.FlatVertex(state, face, b),
                Surface.FlatVertex(state, face, c)
            break
        end
    end
    Surface.AppendTriangle(geometry, a, b, c)
end

function Surface.IsZeroThickness(state, tetrahedron, opposite, a, b, c)
    local values, node = state.values, state.node
    if values[node + cornerOffsets[a]] ~= 0 or values[node + cornerOffsets[b]] ~= 0
        or values[node + cornerOffsets[c]] ~= 0 then return false end
    local neighbor = neighbors[tetrahedron][opposite]
    local offsets, point = neighbor.offset, neighbor.node
    local bx, by, bz = state.base[1] + state.cell[1], state.base[2] + state.cell[2], state.base[3] + state.cell[3]
    local x, y, z = bx + offsets[1], by + offsets[2], bz + offsets[3]
    local field, counts = state.field, state.field.counts
    return x >= 0 and x < counts[1] and y >= 0 and y < counts[2] and z >= 0 and z < counts[3]
        and Grid.Sample(field, bx + point[1], by + point[2], bz + point[3]) > 0
end

-- Tetrahedron topology and outward winding depend only on the eight sample signs.
function Surface.BuildCellCase(mask)
    local result = {}
    for id, tetrahedron in ipairs(tetrahedra) do
        local inside, outside = {}, {}
        local ix, iy, iz, ox, oy, oz, opposite = 0, 0, 0, 0, 0, 0, 0
        for pos, corner in ipairs(tetrahedron) do
            local p = corners[corner]
            if math.floor(mask / cornerBits[corner]) % 2 == 1 then
                inside[#inside + 1] = corner
                ix, iy, iz = ix + p[1], iy + p[2], iz + p[3]
            else
                outside[#outside + 1], opposite = corner, pos
                ox, oy, oz = ox + p[1], oy + p[2], oz + p[3]
            end
        end
        local nInside, nOutside = #inside, #outside
        if nInside > 0 and nOutside > 0 then
            result[#result + 1] = {
                id = id, inside = inside, outside = outside, opposite = opposite,
                ox = ox * nInside - ix * nOutside, oy = oy * nInside - iy * nOutside,
                oz = oz * nInside - iz * nOutside,
            }
        end
    end
    return result
end

function Surface.EmitTet(state, case)
    local inside, outside = case.inside, case.outside
    local nInside, nOutside = #inside, #outside
    if nOutside == 1 and Surface.IsZeroThickness(state, case.id, case.opposite, inside[1], inside[2], inside[3]) then return end
    local ox, oy, oz = case.ox, case.oy, case.oz
    local edge, add = Surface.ResolveEdge, Surface.AddTriangle
    if nInside == 1 then
        add(state, edge(state, inside[1], outside[1]), edge(state, inside[1], outside[2]),
            edge(state, inside[1], outside[3]), ox, oy, oz)
    elseif nOutside == 1 then
        add(state, edge(state, inside[1], outside[1]), edge(state, inside[2], outside[1]),
            edge(state, inside[3], outside[1]), ox, oy, oz)
    else
        local a, b = edge(state, inside[1], outside[1]), edge(state, inside[1], outside[2])
        local c, d = edge(state, inside[2], outside[2]), edge(state, inside[2], outside[1])
        add(state, a, b, c, ox, oy, oz)
        add(state, a, c, d, ox, oy, oz)
    end
end

function Surface.EmitCell(state, mask, node, x, y, z)
    local case = cellCases[mask]
    if not case then
        case = Surface.BuildCellCase(mask)
        cellCases[mask] = case
    end
    state.node = node
    state.cell[1], state.cell[2], state.cell[3] = x, y, z
    for _, tetrahedron in ipairs(case) do Surface.EmitTet(state, tetrahedron) end
end

function Surface.CreateBuildState(field, base, last, geometry)
    local state = {geometry=geometry, field=field, base=base, last=last, values={}, edges={}, endpoints={},
        gradientX={}, gradientY={}, gradientZ={}, planes={}, flat={}, cell={}, planeTolerance=field.spacing * 1e-5}
    local axisNames = {"X", "Y", "Z"}
    for face = 1, 6 do
        if field.exposed[face] then
            local axis = math.ceil(face / 2)
            local node = face % 2 == 0 and field.solidMax[axis] or field.solidMin[axis]
            state.planes[#state.planes + 1] = {face=face, axis=axisNames[axis], value=field.origin[axis] + node * field.spacing}
            state.flat[face] = {}
        end
    end
    return state
end

function Surface.BuildChunk(field, chunk)
    local base, last = Grid.ChunkBounds(field, chunk)
    if not field.edited[chunk.key] then return Surface.BuildInitialChunk(field, base, last) end
    local geometry = Surface.NewGeometry()
    local state = Surface.CreateBuildState(field, base, last, geometry)
    local values, signs = state.values, {}
    local sizeX, sizeY, sizeZ = last[1] - base[1], last[2] - base[2], last[3] - base[3]
    local sample = Grid.Sample
    local baseX, baseY, baseZ = base[1], base[2], base[3]
    local insideCount = 0
    for z = 0, sizeZ do
        for y = 0, sizeY do
            local row = Surface.NodeIndex(0, y, z)
            for x = 0, sizeX do
                local node = row + x
                local value = sample(field, baseX + x, baseY + y, baseZ + z)
                local sign = value <= 0 and 1 or 0
                values[node], signs[node] = value, sign
                insideCount = insideCount + sign
            end
        end
    end
    geometry.visitedCells = sizeX * sizeY * sizeZ
    if insideCount == 0 or insideCount == (sizeX + 1) * (sizeY + 1) * (sizeZ + 1) then return geometry end
    for z = 0, sizeZ - 1 do
        for y = 0, sizeY - 1 do
            local row = Surface.NodeIndex(0, y, z)
            for x = 0, sizeX - 1 do
                local node = row + x
                local mask = 0
                for index = 1, 8 do
                    mask = mask + signs[node + cornerOffsets[index]] * cornerBits[index]
                end
                if mask ~= 0 and mask ~= 255 then
                    Surface.EmitCell(state, mask, node, x, y, z)
                end
            end
        end
    end
    return geometry
end

-- Merge dirty spans in chunk-local rows. Cell bounds are half-open.
function Surface.MarkCellRow(rows, base, last, firstX, lastX, y, z)
    local left, right = math.max(firstX, base[1]), math.min(lastX, last[1] - 1)
    if left > right or y < base[2] or y >= last[2] or z < base[3] or z >= last[3] then return end
    local row = Surface.NodeIndex(0, y - base[2], z - base[3])
    left, right = left - base[1], right - base[1]
    local span = rows[row]
    if span then
        span[1], span[2] = math.min(span[1], left), math.max(span[2], right)
    else
        rows[row] = {left, right}
    end
end

function Surface.MarkInitialCells(field, base, last, rows)
    for face = 1, 6 do
        if field.exposed[face] then
            local axis = math.ceil(face / 2)
            local layer = face % 2 == 0 and field.solidMax[axis] or field.solidMin[axis] - 1
            if base[axis] <= layer and layer < last[axis] then
                local first = {base[1], base[2], base[3]}
                local final = {last[1] - 1, last[2] - 1, last[3] - 1}
                first[axis], final[axis] = layer, layer
                for z = first[3], final[3] do
                    for y = first[2], final[2] do
                        Surface.MarkCellRow(rows, base, last, first[1], final[1], y, z)
                    end
                end
            end
        end
    end
end

-- A sample can affect a cell corner, its central differences, or a tetrahedron
-- sharing a face with the cell. All extra dependencies cross one axis at a time.
function Surface.MarkChangedCells(base, last, rows, changedRows)
    for _, span in ipairs(changedRows) do
        if span.y >= base[2] - 1 and span.y <= last[2] + 1 and span.z >= base[3] - 1
            and span.z <= last[3] + 1 and span.lastX >= base[1] - 1 and span.firstX <= last[1] + 1 then
            for z = span.z - 2, span.z + 1 do
                local bCoreZ = z == span.z - 1 or z == span.z
                local y0 = bCoreZ and span.y - 2 or span.y - 1
                local y1 = bCoreZ and span.y + 1 or span.y
                for y = y0, y1 do
                    local bCore = bCoreZ and (y == span.y - 1 or y == span.y)
                    local x0 = bCore and span.firstX - 2 or span.firstX - 1
                    local x1 = bCore and span.lastX + 1 or span.lastX
                    Surface.MarkCellRow(rows, base, last, x0, x1, y, z)
                end
            end
        end
    end
end

function Surface.RebuildCell(state, node, x, y, z, records)
    local values, field, base = state.values, state.field, state.base
    local mask = 0
    local worldX, worldY, worldZ = base[1] + x, base[2] + y, base[3] + z
    for index, corner in ipairs(corners) do
        local sampleIndex = node + cornerOffsets[index]
        local value = values[sampleIndex]
        if value == nil then
            value = Grid.Sample(field, worldX + corner[1], worldY + corner[2], worldZ + corner[3])
            values[sampleIndex] = value
        end
        if value <= 0 then mask = mask + cornerBits[index] end
    end
    if mask == 0 or mask == 255 then return nil end

    local geometry = state.geometry
    local first = #geometry.indices + 1
    Surface.EmitCell(state, mask, node, x, y, z)
    if first > #geometry.indices then return nil end
    local cell = {}
    for i = first, #geometry.indices do
        local vertex = geometry.indices[i] + 1
        local record = records[vertex]
        if not record then
            record = {key=geometry.keys[vertex], position=geometry.vertices[vertex],
                normal=geometry.normals[vertex], uv=geometry.uv[vertex], face=geometry.faces[vertex]}
            records[vertex] = record
        end
        cell[#cell + 1] = record
    end
    return cell
end

function Surface.AssembleChunk(cells, visitedCells)
    local geometry = Surface.NewGeometry()
    local ordered, indices = {}, {}
    for node in pairs(cells) do ordered[#ordered + 1] = node end
    table.sort(ordered)
    for _, node in ipairs(ordered) do
        for _, vertex in ipairs(cells[node]) do
            local index = indices[vertex.key]
            if index == nil then
                index = #geometry.vertices
                indices[vertex.key] = index
                geometry.vertices[index + 1] = vertex.position
                geometry.normals[index + 1] = vertex.normal
                geometry.uv[index + 1] = vertex.uv
                geometry.faces[index + 1] = vertex.face or 0
            end
            geometry.indices[#geometry.indices + 1] = index
        end
    end
    geometry.visitedCells = visitedCells
    return geometry
end

-- The untouched top plane has the same two triangles as the tetrahedron path.
-- Seed those cells directly on the first edit to an otherwise flat chunk.
function Surface.SeedFlatTop(field, base, last, rows, cells)
    local plane = field.solidMax[3]
    if plane < base[3] or plane >= last[3] then return end

    local geometry, records = Surface.NewGeometry(), {}
    local z = plane - base[3]
    local function vertex(x, y)
        local node = Surface.NodeIndex(x, y, z)
        local record = records[node]
        if not record then
            local wx, wy, wz = Grid.Position(field, base[1] + x, base[2] + y, plane)
            local index = Surface.AppendVertex(field, geometry, wx, wy, wz, faceNormals[6], 6)
            record = {key=edgeKeyCount + node + vertexKeyStride * 6, position=geometry.vertices[index],
                normal=geometry.normals[index], uv=geometry.uv[index], face=6}
            records[node] = record
        end
        return record
    end

    for y = 0, last[2] - base[2] - 1 do
        local row = Surface.NodeIndex(0, y, z)
        local dirty = rows[row]
        for x = 0, last[1] - base[1] - 1 do
            if not dirty or x < dirty[1] or x > dirty[2] then
                local a, b = vertex(x, y), vertex(x + 1, y)
                local c, d = vertex(x + 1, y + 1), vertex(x, y + 1)
                cells[row + x] = {a, c, b, a, d, c}
            end
        end
    end
end

function Surface.UpdateChunk(field, chunk, changedRows, cache)
    if not changedRows or chunk.bWasEdited == nil then
        cache[chunk.key] = nil
        return Surface.BuildChunk(field, chunk)
    end

    local base, last = Grid.ChunkBounds(field, chunk)
    local rows, cells, previous = {}, {}, cache[chunk.key]
    local exposed = field.exposed
    local bSeedFlatTop = not previous and not chunk.bWasEdited and exposed[6]
        and not (exposed[1] or exposed[2] or exposed[3] or exposed[4] or exposed[5])
    if previous then
        for node, cell in pairs(previous) do cells[node] = cell end
    elseif chunk.bWasEdited then
        -- An existing edited field may predate the cell cache.
        for z = base[3], last[3] - 1 do
            for y = base[2], last[2] - 1 do
                Surface.MarkCellRow(rows, base, last, base[1], last[1] - 1, y, z)
            end
        end
    elseif not bSeedFlatTop then
        Surface.MarkInitialCells(field, base, last, rows)
    end
    Surface.MarkChangedCells(base, last, rows, changedRows)
    if bSeedFlatTop then Surface.SeedFlatTop(field, base, last, rows, cells) end

    local scratch = Surface.NewGeometry()
    scratch.keys = {}
    local state = Surface.CreateBuildState(field, base, last, scratch)
    state.bSparseSamples = true
    local visited, records = 0, {}
    for z = 0, last[3] - base[3] - 1 do
        for y = 0, last[2] - base[2] - 1 do
            local row = 1 + y * nodeSide + z * nodeSlab
            local span = rows[row]
            if span then
                for x = span[1], span[2] do
                    local node = row + x
                    cells[node] = Surface.RebuildCell(state, node, x, y, z, records)
                end
                visited = visited + span[2] - span[1] + 1
            end
        end
    end
    local geometry = Surface.AssembleChunk(cells, visited)
    cache[chunk.key] = cells
    return geometry
end

return Surface
