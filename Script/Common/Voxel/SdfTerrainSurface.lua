local Grid = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainGrid")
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
local cornerOffsets, cornerBits, singleCornerMasks = {}, {}, {}
for index, corner in ipairs(corners) do
    cornerOffsets[index] = corner[1] + nodeSide * (corner[2] + nodeSide * corner[3])
    cornerBits[index] = 2 ^ (index - 1)
    singleCornerMasks[cornerBits[index]] = true
end
local cellCases, alternatingFaces = {}, {}
local cubeFaces = {
    {1,2,3,4}, {5,6,7,8}, {1,2,6,5}, {4,3,7,8}, {1,4,8,5}, {2,3,7,6},
}
local updateRowsPerStep = 2
local assemblyCellsPerStep = 16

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
    return {vertices = {}, normals = {}, indices = {}, uv = {}, faces = {}, projectionAxes = {}, visitedCells = 0}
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
    local vertex = Surface.AppendVertex(field, geometry, x, y, z, faceNormals[face], face)
    if field.bTrackCracks then
        geometry.healthKeys = geometry.healthKeys or {}
        geometry.healthKeys[vertex] = Grid.VertexKey(field, p[1], p[2], p[3])
    end
    return vertex
end

-- 仅供本模块使用。原始大平面只在可挖区域边界切段，受伤后仍按格细分。
function Surface.NextPlaneEdge(i, last, axis, region, bSubdivide)
    if bSubdivide then return i + 1 end
    if region then
        if i < region.first[axis] then return math.min(last, region.first[axis]) end
        if i < region.last[axis] then return math.min(last, region.last[axis]) end
    end
    return last
end

-- 仅供本模块使用。常规底面和裂纹分帧细分共用面边界、顶点顺序和绕序。
function Surface.PlaneBounds(field, face, base, last)
    local axis = math.ceil(face / 2)
    local u, v = axis % 3 + 1, (axis + 1) % 3 + 1
    local u0, v0 = math.max(base[u], field.solidMin[u]), math.max(base[v], field.solidMin[v])
    local u1, v1 = math.min(last[u], field.solidMax[u]), math.min(last[v], field.solidMax[v])
    return u0, v0, u1, v1, u, v
end

-- Fixed exit faces use the original terrain's local coordinates, outside its editable samples.
function Surface.BuildExitExtension(field, length, center, width, depth)
    local half = field.solid[1] * field.spacing / 2
    local left, right = center - width / 2, center + width / 2
    if width <= 0 or left <= -half or right >= half or depth <= 0 or depth >= length then return end
    local edge = field.solid[2] * field.spacing / 2
    local lip, far = edge + depth, edge + length
    local bottom = -field.solid[3] * field.spacing
    local geometry = Surface.NewGeometry()
    geometry.bFixed = true
    local function quad(face, plane, u0, v0, u1, v1, interior)
        local axis = math.ceil(face / 2)
        local point = {}
        point[axis] = plane
        local function vertex(u, v)
            point[axis % 3 + 1], point[(axis + 1) % 3 + 1] = u, v
            return Surface.AppendVertex(field, geometry, point[1], point[2], point[3],
                faceNormals[face], interior and 0 or face)
        end
        local a, b, c, d = vertex(u0,v0), vertex(u1,v0), vertex(u1,v1), vertex(u0,v1)
        if face % 2 ~= 0 then b, d = d, b end
        Surface.AppendTriangle(geometry, a, b, c)
        Surface.AppendTriangle(geometry, a, c, d)
    end
    -- The original +Y cap stays in place. Only emit the exposed perimeter of the extension.
    local function strip(x0, x1, start)
        if field.exposed[6] then quad(6, 0, x0, start, x1, far) end
        if field.exposed[5] then quad(5, bottom, x0, start, x1, far) end
        if field.exposed[4] then quad(4, far, bottom, x0, 0, x1) end
    end
    strip(-half, left, edge)
    strip(left, right, lip)
    strip(right, half, edge)
    if field.exposed[1] then quad(1, -half, edge, bottom, far, 0) end
    if field.exposed[2] then quad(2, half, edge, bottom, far, 0) end
    quad(2, left, edge, bottom, lip, 0, true)
    quad(1, right, edge, bottom, lip, 0, true)
    quad(3, lip, bottom, left, 0, right, true)
    return geometry
end

function Surface.AppendPlaneQuad(field, geometry, face, i, j, nextU, nextV)
    local a = Surface.PlaneVertex(field, geometry, face, i, j)
    local b = Surface.PlaneVertex(field, geometry, face, nextU, j)
    local c = Surface.PlaneVertex(field, geometry, face, nextU, nextV)
    local d = Surface.PlaneVertex(field, geometry, face, i, nextV)
    if face % 2 ~= 0 then b, d = d, b end
    Surface.AppendTriangle(geometry, a, b, c)
    Surface.AppendTriangle(geometry, a, c, d)
end

-- 外表面单独存裂纹小格，已有格子只追加不重排。原始显示和碰撞仍用大面。
function Surface.PrepareCrackSubdivision(chunk, previous, changed, pending)
    local plane = previous and previous.crackPlane
    if plane and changed and not pending then
        local bCovered = true
        for key in pairs(changed) do
            if not plane.covered[key] then bCovered = false break end
        end
        if bCovered then return end
    end
    -- 合并命中可能补到已经过的行。重新检查行，已生成的小格与反查表仍有效。
    local work = pending or {geometry=plane and previous}
    work.chunk, work.face = chunk, nil
    return work
end

-- 仅本模块使用。遍历区块外露面，定位下一张面的扫描起点。
-- 只有四角至少有一个受伤格点的小格才需要候选三角。
function Surface.NextCrackFace(field, work)
    for face = (work.face or 0) + 1, 6 do
        if Grid.FaceInChunk(field, face, work.base, work.last) then
            local axis = math.ceil(face / 2)
            local u0, v0, u1, v1, u, v = Surface.PlaneBounds(field, face, work.base, work.last)
            local plane = face % 2 == 0 and field.solidMax[axis] or field.solidMin[axis]
            local stride = work.stride
            work.face, work.u0, work.row, work.u1, work.v1 = face, u0, v0, u1, v1
            work.du, work.dv = stride[u], stride[v]
            work.firstKey = plane * stride[axis] + u0 * stride[u] + v0 * stride[v]
            work.firstCell = (face - 1) * Grid.ChunkSide * Grid.ChunkSide
            return true
        end
    end
    return false
end

-- 每步最多生成一行。格子按需追加，分档时按面、行、列恢复原顺序，避免命中顺序影响段比对。
function Surface.StepCrackSubdivision(field, work)
    if not work.geometry then
        local geometry = Surface.NewGeometry()
        local order = {}
        geometry.crackPlane = {cells={}, covered={}, order=order}
        geometry.crackLess = function(a, b) return order[a] < order[b] end
        geometry.crackLinks = {}
        work.geometry = geometry
    end
    local geometry, health = work.geometry, field.vertexHealth
    if not work.face then
        work.base, work.last = Grid.ChunkBounds(field, work.chunk)
        local nx, ny = field.counts[1]+1, field.counts[2]+1
        work.stride = {1, nx, nx*ny}
        if not Surface.NextCrackFace(field, work) then return geometry end
    end
    local cells, order = geometry.crackPlane.cells, geometry.crackPlane.order
    local start = #geometry.indices + 1
    repeat
        local face, j, du, dv = work.face, work.row, work.du, work.dv
        local key, cell = work.firstKey, work.firstCell
        for i = work.u0, work.u1 - 1 do
            if not cells[cell] and (health[key] or health[key+du] or health[key+dv] or health[key+du+dv]) then
                local first = #geometry.indices + 1
                Surface.AppendPlaneQuad(field, geometry, face, i, j, i+1, j+1)
                order[first], order[first+3] = cell*2, cell*2+1
                cells[cell] = true
            end
            key, cell = key+du, cell+1
        end
        work.firstKey, work.firstCell = work.firstKey+dv, work.firstCell+Grid.ChunkSide
        work.row = j+1
        if work.row >= work.v1 and not Surface.NextCrackFace(field, work) then
            work.bDone = true
            break
        end
    until #geometry.indices >= start
    if #geometry.indices >= start then
        work.bAddedCells = true
        Surface.IndexCrackRange(geometry, geometry.crackLinks, start, #geometry.indices)
    end
    if work.bDone then return geometry end
end

function Surface.BuildInitialChunk(field, base, last, bSubdivide, digFaces)
    local geometry = Surface.NewGeometry()
    for face = 1, 6 do
        if Grid.FaceInChunk(field, face, base, last) then
            local u0, v0, u1, v1, u, v = Surface.PlaneBounds(field, face, base, last)
            local region = digFaces and digFaces[face] and field.digRegion
            local j = v0
            while j < v1 do
                local nextV = Surface.NextPlaneEdge(j, v1, v, region, bSubdivide)
                local i = u0
                while i < u1 do
                    local nextU = Surface.NextPlaneEdge(i, u1, u, region, bSubdivide)
                    Surface.AppendPlaneQuad(field, geometry, face, i, j, nextU, nextV)
                    i = nextU
                end
                j = nextV
            end
        end
    end
    return geometry
end

-- 原始大面跨界时单独生成显示几何。已切削区块的三角形本来就不跨格。
function Surface.DigRegionGeometry(field, chunk, geometry, digFaces)
    if field.edited[chunk.key] or #geometry.indices == 0 then return geometry end
    local base, last = Grid.ChunkBounds(field, chunk)
    local firstEdge, lastEdge = field.digRegion.first, field.digRegion.last
    for face in pairs(digFaces) do
        if Grid.FaceInChunk(field, face, base, last) then
            local axis = math.ceil(face / 2)
            local u, v = axis % 3 + 1, (axis + 1) % 3 + 1
            local u0, u1 = math.max(base[u], field.solidMin[u]), math.min(last[u], field.solidMax[u])
            local v0, v1 = math.max(base[v], field.solidMin[v]), math.min(last[v], field.solidMax[v])
            if u0 < lastEdge[u] and u1 > firstEdge[u] and v0 < lastEdge[v] and v1 > firstEdge[v]
                and (u0 < firstEdge[u] or u1 > lastEdge[u] or v0 < firstEdge[v] or v1 > lastEdge[v]) then
                return Surface.BuildInitialChunk(field, base, last, false, digFaces)
            end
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
    if state.bZeroDetail then
        local counts = state.counts
        counts.zeroGradientRecomputes = (counts.zeroGradientRecomputes or 0) + 1
    end
    local gy, gz
    local base, last = state.base, state.last
    -- 贴边只调整交点。法线始终取原始距离梯度，避免引入额外的脏格依赖。
    if not state.bSparseSamples and not state.bClipped and x > base[1] and y > base[2] and z > base[3]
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

function Surface.ResolveEdge(state, a, b, prepared)
    -- 格点索引足够确定共享边，命中缓存后无需计算端点坐标。
    if prepared then a,b = prepared.a,prepared.b end
    local i, j = state.node + cornerOffsets[a], state.node + cornerOffsets[b]
    if not prepared and i > j then
        i, j = j, i
        a, b = b, a
    end
    local key = (i - 1) * nodeCount + j
    local vertex = state.edges[key]
    if state.bZeroDetail then
        local counts = state.counts
        local metric = vertex and "zeroEdgeHits" or "zeroEdgeMisses"
        counts[metric] = (counts[metric] or 0) + 1
    end
    if vertex then return vertex end
    local da, db, endpoint
    if prepared then
        endpoint = prepared.endpoint == 1 and i or (prepared.endpoint == 2 and j or nil)
    else
        da, db = state.values[i], state.values[j]
        endpoint = da == 0 and i or (db == 0 and j or nil)
    end
    vertex = endpoint and state.endpoints[endpoint]
    if not vertex then
        local field, base, cell = state.field, state.base, state.cell
        local pa, pb = corners[a], corners[b]
        local ax, ay, az = cell[1] + pa[1] + base[1], cell[2] + pa[2] + base[2], cell[3] + pa[3] + base[3]
        local bx, by, bz = cell[1] + pb[1] + base[1], cell[2] + pb[2] + base[2], cell[3] + pb[3] + base[3]
        local nx, ny, nz
        local t = 0.5
        if endpoint == i then
            nx, ny, nz = Surface.GradientAt(state, i, ax, ay, az)
            t = 0
        elseif endpoint == j then
            nx, ny, nz = Surface.GradientAt(state, j, bx, by, bz)
            t = 1
        else
            local gx, gy, gz = Surface.GradientAt(state, i, ax, ay, az)
            local gx2, gy2, gz2 = Surface.GradientAt(state, j, bx, by, bz)
            if field.bEnableInterpolation then t = da / (da - db) end
            nx, ny, nz = gx + (gx2 - gx) * t, gy + (gy2 - gy) * t, gz + (gz2 - gz) * t
        end
        local x, y, z
        local squared = nx * nx + ny * ny + nz * nz
        if prepared then
            x, y, z = Grid.Position(field,base[1]+cell[1]+prepared.X,
                base[2]+cell[2]+prepared.Y,base[3]+cell[3]+prepared.Z)
            if squared <= 1e-12 then
                local scale = field.spacing * prepared.sign
                nx, ny, nz = (bx-ax)*scale, (by-ay)*scale, (bz-az)*scale
                squared = nx * nx + ny * ny + nz * nz
            end
        else
            x, y, z = Grid.Position(field, ax, ay, az)
            local x2, y2, z2 = Grid.Position(field, bx, by, bz)
            local dx, dy, dz = x2 - x, y2 - y, z2 - z
            if squared <= 1e-12 then
                local sign = da <= 0 and 1 or -1
                nx, ny, nz = dx * sign, dy * sign, dz * sign
                squared = nx * nx + ny * ny + nz * nz
            end
            if db == 0 then
                x, y, z = x2, y2, z2
            elseif not field.bEnableInterpolation and not endpoint then
                x, y, z = Grid.Position(field, (ax + bx) * 0.5, (ay + by) * 0.5, (az + bz) * 0.5)
            else
                x, y, z = x + dx * t, y + dy * t, z + dz * t
            end
        end
        local invLength = 1 / math.sqrt(squared)
        vertex = Surface.AppendVertex(field, state.geometry, x, y, z,
            {X=nx * invLength, Y=ny * invLength, Z=nz * invLength})
        if field.bTrackCracks then
            -- 即使开启插值、交点更靠近空气端，也只引用仍存在的实心端格点。
            local keys = state.geometry.healthKeys or {}
            state.geometry.healthKeys = keys
            if (prepared and prepared.sign > 0) or (not prepared and da <= 0) then
                keys[vertex] = Grid.VertexKey(field, ax, ay, az)
            else
                keys[vertex] = Grid.VertexKey(field, bx, by, bz)
            end
        end
        if endpoint then
            state.endpoints[endpoint] = vertex
            local counts = state.counts
            if counts then counts.zeroEndpointVertices = (counts.zeroEndpointVertices or 0) + 1 end
        end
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
        local healthKeys = state.geometry.healthKeys
        if healthKeys then healthKeys[vertex] = healthKeys[index] end
        local keys = state.geometry.keys
        if keys then keys[vertex] = keys[index] + vertexKeyStride * face end
    end
    return vertex
end

-- 单位格顶点和世界格顶点共用退化与绕序判定。
function Surface.TriangleWinding(p, q, r, ox, oy, oz)
    local ux, uy, uz = q.X - p.X, q.Y - p.Y, q.Z - p.Z
    local vx, vy, vz = r.X - p.X, r.Y - p.Y, r.Z - p.Z
    local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
    if nx * nx + ny * ny + nz * nz < 1e-10 then return 0 end
    return nx * ox + ny * oy + nz * oz < 0 and -1 or 1
end

function Surface.AddTriangle(state, a, b, c, ox, oy, oz, winding)
    if a == b or b == c or c == a or winding == 0 then return end
    local geometry = state.geometry
    local p, q, r = geometry.vertices[a], geometry.vertices[b], geometry.vertices[c]
    winding = winding or Surface.TriangleWinding(p,q,r,ox,oy,oz)
    if winding == 0 then return end
    if winding < 0 then b, c = c, b end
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

function Surface.IsZeroThickness(state, tetrahedron, opposite, a, b, c, bKnownZeroFace)
    local values, node = state.values, state.node
    if not bKnownZeroFace and (values[node + cornerOffsets[a]] ~= 0 or values[node + cornerOffsets[b]] ~= 0
        or values[node + cornerOffsets[c]] ~= 0) then return false end
    local diagnostics = state.counts
    if diagnostics then diagnostics.zeroThicknessCandidates = (diagnostics.zeroThicknessCandidates or 0) + 1 end
    local neighbor = neighbors[tetrahedron][opposite]
    local offsets, point = neighbor.offset, neighbor.node
    local bx, by, bz = state.base[1] + state.cell[1], state.base[2] + state.cell[2], state.base[3] + state.cell[3]
    local x, y, z = bx + offsets[1], by + offsets[2], bz + offsets[3]
    local field, counts = state.field, state.field.counts
    local bRejected = x >= 0 and x < counts[1] and y >= 0 and y < counts[2] and z >= 0 and z < counts[3]
        and (Grid.Sample(field, bx + point[1], by + point[2], bz + point[3]) > 0
            or (field.digRegion and Grid.IsOpenDigCorner(field, x, y, z)))
    if bRejected and diagnostics then diagnostics.zeroThicknessRejected = (diagnostics.zeroThicknessRejected or 0) + 1 end
    return bRejected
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

function Surface.EmitTet(state, case, edge, add, prepared)
    local inside, outside = case.inside, case.outside
    local nInside, nOutside = #inside, #outside
    if not state.bTemplate and (prepared and prepared.bZeroFace or not prepared and nOutside == 1)
        and Surface.IsZeroThickness(state,case.id,case.opposite,inside[1],inside[2],inside[3],prepared ~= nil) then return end
    local ox, oy, oz = case.ox, case.oy, case.oz
    edge, add = edge or Surface.ResolveEdge, add or Surface.AddTriangle
    local a, b, c, d
    if prepared then
        local edges = prepared.edges
        a, b = edge(state,nil,nil,edges[1]), edge(state,nil,nil,edges[2])
        c = edge(state,nil,nil,edges[3])
        if edges[4] then d = edge(state,nil,nil,edges[4]) end
    elseif nInside == 1 then
        a, b = edge(state, inside[1], outside[1]), edge(state, inside[1], outside[2])
        c = edge(state, inside[1], outside[3])
    elseif nOutside == 1 then
        a, b = edge(state, inside[1], outside[1]), edge(state, inside[2], outside[1])
        c = edge(state, inside[3], outside[1])
    else
        a, b = edge(state, inside[1], outside[1]), edge(state, inside[1], outside[2])
        c, d = edge(state, inside[2], outside[2]), edge(state, inside[2], outside[1])
    end
    add(state,a,b,c,ox,oy,oz,prepared and prepared.triangles[1])
    if d then add(state,a,c,d,ox,oy,oz,prepared and prepared.triangles[2]) end
end

-- 仅供模块初始化，使用同一套四面体拓扑生成单位格的中点模板。
function Surface.BuildFixedCase(case, normalIds)
    local template = {bTemplate=true, edges={}, triangles={}}
    local function resolveEdge(state, a, b)
        -- EmitTet 总是先给实心端，排序后再用边键无法区分实心与空气。
        local solid = corners[a]
        if a > b then a, b = b, a end
        local key = (a - 1) * 8 + b
        local vertex = state.edges[key]
        if not vertex then
            local p, q = corners[a], corners[b]
            vertex = {X=(p[1]+q[1])*0.5, Y=(p[2]+q[2])*0.5, Z=(p[3]+q[3])*0.5,
                a=cornerOffsets[a], b=cornerOffsets[b], solid=solid}
            state.edges[key] = vertex
        end
        return vertex
    end
    local function addTriangle(state, a, b, c, ox, oy, oz)
        local ux, uy, uz = b.X-a.X, b.Y-a.Y, b.Z-a.Z
        local vx, vy, vz = c.X-a.X, c.Y-a.Y, c.Z-a.Z
        local nx, ny, nz = uy*vz-uz*vy, uz*vx-ux*vz, ux*vy-uy*vx
        if nx*ox + ny*oy + nz*oz < 0 then
            b, c, nx, ny, nz = c, b, -nx, -ny, -nz
        end
        local inverse = 1 / math.sqrt(nx*nx + ny*ny + nz*nz)
        local normal = {X=nx*inverse, Y=ny*inverse, Z=nz*inverse}
        local absoluteX, absoluteY, absoluteZ = math.abs(nx), math.abs(ny), math.abs(nz)
        local axis = absoluteZ >= absoluteX and absoluteZ >= absoluteY and 3 or (absoluteX >= absoluteY and 1 or 2)
        local normalKey = string.format("%.8g,%.8g,%.8g", normal.X + 0, normal.Y + 0, normal.Z + 0)
        local normalId = normalIds[normalKey]
        if not normalId then
            normalIds.count = normalIds.count + 1
            normalId = normalIds.count
            normalIds[normalKey] = normalId
        end
        state.triangles[#state.triangles + 1] = {a=a,b=b,c=c,normal=normal,normalId=normalId,axis=axis}
    end
    for _, tetrahedron in ipairs(case) do Surface.EmitTet(template, tetrahedron, resolveEdge, addTriangle) end
    return template.triangles
end

local fixedCases = {}
do
    local normalIds = {count=0}
    for mask = 0, 255 do
        local case = Surface.BuildCellCase(mask)
        cellCases[mask] = case
        fixedCases[mask] = Surface.BuildFixedCase(case, normalIds)
        local signs, count = {}, 0
        for index = 1, 8 do signs[index] = math.floor(mask / cornerBits[index]) % 2 end
        for _, face in ipairs(cubeFaces) do
            local a, b, c, d = signs[face[1]], signs[face[2]], signs[face[3]], signs[face[4]]
            if a == c and b == d and a ~= b then count = count + 1 end
        end
        alternatingFaces[mask] = count
    end
end

-- 仅供本模块预计算含零格的交点和绕序，边的访问顺序与通用路径一致。
function Surface.BuildZeroCase(mask, zeroMask)
    local zeros = {}
    for index, bit in ipairs(cornerBits) do zeros[index] = math.floor(zeroMask/bit)%2 == 1 end
    local prepared, buildState = {}, {bTemplate=true}
    for _, case in ipairs(cellCases[mask]) do
        local inside = case.inside
        local part = {edges={},triangles={},
            bZeroFace=#case.outside==1 and zeros[inside[1]] and zeros[inside[2]] and zeros[inside[3]]}
        local function resolve(_,a,b)
            if cornerOffsets[a] > cornerOffsets[b] then a,b=b,a end
            local p,q = corners[a],corners[b]
            local endpoint = zeros[a] and 1 or (zeros[b] and 2 or nil)
            local t = endpoint == 1 and 0 or (endpoint == 2 and 1 or 0.5)
            local value = {a=a,b=b,endpoint=endpoint,sign=math.floor(mask/cornerBits[a])%2==1 and 1 or -1,
                X=p[1]+(q[1]-p[1])*t,Y=p[2]+(q[2]-p[2])*t,Z=p[3]+(q[3]-p[3])*t}
            part.edges[#part.edges+1] = value
            return value
        end
        local function add(_,a,b,c,ox,oy,oz)
            part.triangles[#part.triangles+1] = Surface.TriangleWinding(a,b,c,ox,oy,oz)
        end
        Surface.EmitTet(buildState,case,resolve,add)
        prepared[case.id] = part
    end
    return prepared
end

local zeroCaseTemplates = {}
do
    -- 50 cm 固定命中重放中频率最高的 24 种。高字节为零角掩码，低字节为非正角掩码。
    local keys = {
        0xF0F0, 0xC0C0, 0x0909, 0x9090, 0x9099, 0xC0CC, 0x0606, 0x6060,
        0x6066, 0x0CCC, 0x0C0C, 0xE0E0, 0xD0D0, 0xD0DD, 0x0999, 0xE0EE,
        0x0666, 0x0D0D, 0x4044, 0x0E0E, 0x8088, 0x0DDD, 0x7070, 0xB0B0,
    }
    for _, key in ipairs(keys) do zeroCaseTemplates[key] = Surface.BuildZeroCase(key%256,math.floor(key/256)) end
end

-- 仅供本模块放置模板顶点，按共享格边和面法线去重。
function Surface.FixedVertex(state, point, triangle)
    local a, b = state.node + point.a, state.node + point.b
    local key = (math.min(a, b) - 1) * nodeCount + math.max(a, b) + vertexKeyStride * (6 + triangle.normalId)
    local vertex = state.edges[key]
    if state.bFixedDetail then
        local counts = state.counts
        local metric = vertex and "fixedVertexHits" or "fixedNewVertices"
        counts[metric] = (counts[metric] or 0) + 1
    end
    if not vertex then
        local base, cell = state.base, state.cell
        local x, y, z = Grid.Position(state.field, base[1] + cell[1] + point.X,
            base[2] + cell[2] + point.Y, base[3] + cell[3] + point.Z)
        vertex = Surface.AppendVertex(state.field, state.geometry, x, y, z, triangle.normal)
        if state.field.bTrackCracks then
            local solid = point.solid
            local keys = state.geometry.healthKeys or {}
            state.geometry.healthKeys = keys
            keys[vertex] = Grid.VertexKey(state.field, base[1]+cell[1]+solid[1],
                base[2]+cell[2]+solid[2], base[3]+cell[3]+solid[3])
        end
        state.edges[key] = vertex
        if state.geometry.keys then state.geometry.keys[vertex] = key end
    end
    return vertex
end

-- 仅供本模块处理挖空的盒角。按原四面体的外侧三角形封边，保留与邻格一致的对角线。
function Surface.EmitDigCorner(state)
    local values, node = state.values, state.node
    local air
    for i, offset in ipairs(cornerOffsets) do
        if values[node + offset] > 0 then air = i break end
    end
    if not air then return end
    for id, tet in ipairs(tetrahedra) do
        for opposite, neighbor in ipairs(neighbors[id]) do
            local offset = neighbor.offset
            if offset[1] ~= 0 or offset[2] ~= 0 or offset[3] ~= 0 then
                local a, b, c = tet[opposite%4+1], tet[(opposite+1)%4+1], tet[(opposite+2)%4+1]
                if values[node+cornerOffsets[a]] == 0 and values[node+cornerOffsets[b]] == 0
                    and values[node+cornerOffsets[c]] == 0
                    and not Surface.IsZeroThickness(state, id, opposite, a, b, c, true) then
                    Surface.AddTriangle(state, Surface.ResolveEdge(state,a,air), Surface.ResolveEdge(state,b,air),
                        Surface.ResolveEdge(state,c,air), -offset[1], -offset[2], -offset[3])
                end
            end
        end
    end
end

-- 仅供本模块生成单格表面，零值格点沿用跨格退化检查。
function Surface.EmitCell(state, mask, node, x, y, z, zeroMask)
    local bHasZero = zeroMask ~= 0
    if bHasZero and singleCornerMasks[mask] then
        local counts = state.counts
        if counts then counts.isolatedZeroCells = (counts.isolatedZeroCells or 0) + 1 end
        return
    end
    state.node = node
    state.cell[1], state.cell[2], state.cell[3] = x, y, z
    local bInterpolate = state.field.bEnableInterpolation
    local bUseFixed = not bInterpolate and not bHasZero
    local counts, profile = state.counts, state.profile
    local template
    if bHasZero and not bInterpolate then
        local key = mask + zeroMask*256
        template = zeroCaseTemplates[key]
        if counts and template then counts.zeroTemplateCells = (counts.zeroTemplateCells or 0) + 1 end
        if profile and profile.zeroMasks then
            local masks = profile.zeroMasks
            masks[key] = (masks[key] or 0)+1
            state.bZeroDetail = true
        end
    end
    if counts then
        local faceCount = alternatingFaces[mask]
        counts.mixedCells = (counts.mixedCells or 0) + 1
        if bHasZero then
            counts.zeroCells = (counts.zeroCells or 0) + 1
            if not bInterpolate then counts.zeroFallbackCells = (counts.zeroFallbackCells or 0) + 1 end
        end
        -- 棋盘面仅用于诊断。共用的四面体对角线已经选定连接方式。
        if faceCount > 0 then
            counts.alternatingCells = (counts.alternatingCells or 0) + 1
            counts.alternatingFaces = (counts.alternatingFaces or 0) + faceCount
        end
        if bUseFixed then
            counts.fixedCells = (counts.fixedCells or 0)+1
            if state.bFixedDetail then counts.fixedTriangles = (counts.fixedTriangles or 0)+#fixedCases[mask] end
        end
    end
    if state.field.digRegion and mask == zeroMask
        and Grid.IsOpenDigCorner(state.field, state.base[1]+x, state.base[2]+y, state.base[3]+z) then
        Surface.EmitDigCorner(state)
    elseif bUseFixed then
        local geometry = state.geometry
        for _, triangle in ipairs(fixedCases[mask]) do
            geometry.projectionAxes[#geometry.indices + 1] = triangle.axis
            Surface.AppendTriangle(geometry, Surface.FixedVertex(state, triangle.a, triangle),
                Surface.FixedVertex(state, triangle.b, triangle), Surface.FixedVertex(state, triangle.c, triangle))
        end
    else
        for _, tetrahedron in ipairs(cellCases[mask]) do
            Surface.EmitTet(state,tetrahedron,nil,nil,template and template[tetrahedron.id])
        end
    end
    if state.bZeroDetail then state.bZeroDetail = nil end
end

function Surface.CreateBuildState(field, base, last, geometry, profile)
    local state = {geometry=geometry, field=field, base=base, last=last, values={}, edges={}, endpoints={},
        sample=field.digRegion and Grid.SurfaceSample or Grid.Sample,
        profile=profile, counts=profile and profile.counts, bFixedDetail=profile and profile.bFixedDetail,
        gradientX={}, gradientY={}, gradientZ={}, planes={}, flat={}, cell={}, planeTolerance=field.spacing * 1e-5}
    local exposed = field.exposed
    if not (exposed[1] or exposed[2] or exposed[3] or exposed[4]) then
        state.topCell = exposed[6] and field.solidMax[3] - base[3] or nil
        state.bottomCell = exposed[5] and field.solidMin[3] - base[3] - 1 or nil
        state.planeVertices = {}
    end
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

function Surface.BuildChunk(field, chunk, profile)
    local base, last = Grid.ChunkBounds(field, chunk)
    if not field.edited[chunk.key] then return Surface.BuildInitialChunk(field, base, last) end
    local geometry = Surface.NewGeometry()
    local state = Surface.CreateBuildState(field, base, last, geometry, profile)
    local values, signs = state.values, {}
    local sizeX, sizeY, sizeZ = last[1] - base[1], last[2] - base[2], last[3] - base[3]
    local sample = state.sample
    local baseX, baseY, baseZ = base[1], base[2], base[3]
    local insideCount = 0
    for z = 0, sizeZ do
        for y = 0, sizeY do
            local row = Surface.NodeIndex(0, y, z)
            for x = 0, sizeX do
                local node = row + x
                local value, bClipped = sample(field, baseX + x, baseY + y, baseZ + z)
                if bClipped then state.bClipped = true end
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
                local mask, zeroMask = 0, 0
                for index = 1, 8 do
                    local sampleIndex = node + cornerOffsets[index]
                    mask = mask + signs[sampleIndex] * cornerBits[index]
                    if values[sampleIndex] == 0 then zeroMask = zeroMask + cornerBits[index] end
                end
                if mask ~= 0 and mask ~= 255 then
                    Surface.EmitCell(state, mask, node, x, y, z, zeroMask)
                end
            end
        end
    end
    return geometry
end

-- Mark exact cells in a chunk-local row. Cell bounds are half-open.
function Surface.MarkCellRow(rows, base, last, firstX, lastX, y, z)
    local left, right = math.max(firstX, base[1]), math.min(lastX, last[1] - 1)
    if left > right or y < base[2] or y >= last[2] or z < base[3] or z >= last[3] then return end
    local row = Surface.NodeIndex(0, y - base[2], z - base[3])
    left, right = left - base[1], right - base[1]
    local cells = rows[row]
    if not cells then cells = {}; rows[row] = cells end
    for x = left, right do cells[x] = true end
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

-- 仅供模块提取表面。插值和零值回退仍然读取当前的标量值。
function Surface.LoadCellSamples(state, node, worldX, worldY, worldZ, bClassify)
    local values, field = state.values, state.field
    local mask, zeroMask = 0, 0
    for index, corner in ipairs(corners) do
        local sampleIndex = node + cornerOffsets[index]
        local value = values[sampleIndex]
        if value == nil then
            value = state.sample(field, worldX + corner[1], worldY + corner[2], worldZ + corner[3])
            values[sampleIndex] = value
        end
        if bClassify then
            if value <= 0 then mask = mask + cornerBits[index] end
            if value == 0 then zeroMask = zeroMask + cornerBits[index] end
        end
    end
    return mask, zeroMask
end

-- 仅供模块共用平面角点。键和通用路径吸附后得到的键一致。
function Surface.PlaneCellVertex(state, face, x, y, z)
    local node = Surface.NodeIndex(x, y, z)
    local record = state.planeVertices[node]
    if not record then
        local field, base = state.field, state.base
        local wx, wy, wz = Grid.Position(field, base[1] + x, base[2] + y, base[3] + z)
        local normal = faceNormals[face]
        record = {key=edgeKeyCount + node + vertexKeyStride * face, position={X=wx,Y=wy,Z=wz},
            normal=normal, uv={X=wx/100,Y=wy/100}, face=face}
        if field.bTrackCracks then
            record.healthKey = Grid.VertexKey(field, base[1] + x, base[2] + y, base[3] + z)
        end
        state.planeVertices[node] = record
    end
    return record
end

-- 仅供模块生成水平面的两片三角形，保持与六四面体的对角线一致。
function Surface.PlaneCell(state, face, x, y, z)
    local plane = face == 6 and z or z + 1
    local a = Surface.PlaneCellVertex(state, face, x, y, plane)
    local b = Surface.PlaneCellVertex(state, face, x + 1, y, plane)
    local c = Surface.PlaneCellVertex(state, face, x + 1, y + 1, plane)
    local d = Surface.PlaneCellVertex(state, face, x, y + 1, plane)
    if face == 6 then return {a, c, b, a, d, c} end
    return {a, b, c, a, c, d}
end

-- 仅供模块识别仍有实体支撑的原始水平面。外侧初始为正，减法只会增大 SDF。
function Surface.HasUncutPlane(state, node, x, y, z, face)
    local bTop = face == 6
    local planeNode = bTop and node or node + nodeSlab
    local inward = bTop and -1 or 1
    local planeZ = bTop and z or z + 1
    local field, values = state.field, state.values
    for dy = 0, 1 do
        for dx = 0, 1 do
            local key = planeNode + dx + dy * nodeSide
            local value = values[key]
            if value == nil then
                value = state.sample(field, x + dx, y + dy, planeZ)
                values[key] = value
            end
            if value ~= 0 then return false end
        end
    end
    for dy = 0, 1 do
        for dx = 0, 1 do
            local key = planeNode + dx + dy * nodeSide + inward * nodeSlab
            local value = values[key]
            if value == nil then
                value = state.sample(field, x + dx, y + dy, planeZ + inward)
                values[key] = value
            end
            if value > 0 then return false end
        end
    end
    return true
end

function Surface.RebuildCell(state, node, x, y, z, records, previous)
    local field, base = state.field, state.base
    local worldX, worldY, worldZ = base[1] + x, base[2] + y, base[3] + z
    local masks = field.cellMasks
    local key = worldX + field.counts[1] * (worldY + field.counts[2] * worldZ)
    local code = masks and masks[key]
    -- 固定模板的顶点、法线和绕序只由本格的掩码决定。
    if code and previous and previous.fixedMask == code and not field.bEnableInterpolation then
        local counts = state.counts
        if counts then counts.reusedFixedCells = (counts.reusedFixedCells or 0) + 1 end
        return previous
    end
    local face = z == state.topCell and 6 or (z == state.bottomCell and 5 or nil)
    if face and Surface.HasUncutPlane(state, node, worldX, worldY, worldZ, face) then
        local counts = state.counts
        if counts then
            counts.mixedCells = (counts.mixedCells or 0) + 1
            counts.zeroCells = (counts.zeroCells or 0) + 1
            counts.flatPlaneCells = (counts.flatPlaneCells or 0) + 1
            state.profile.rebuiltTriangles = (state.profile.rebuiltTriangles or 0) + 2
        end
        return Surface.PlaneCell(state, face, x, y, z)
    end
    local mask, zeroMask
    if code then
        zeroMask, mask = math.floor(code/256), code%256
        local diagnostics = state.counts
        if diagnostics then diagnostics.maskCacheHits = (diagnostics.maskCacheHits or 0) + 1 end
        if mask == 0 or mask == 255 then return nil end
        if (zeroMask ~= 0 or field.bEnableInterpolation) and not (zeroMask ~= 0 and singleCornerMasks[mask]) then
            Surface.LoadCellSamples(state, node, worldX, worldY, worldZ, false)
        end
    else
        mask, zeroMask = Surface.LoadCellSamples(state, node, worldX, worldY, worldZ, true)
        if masks then masks[key] = mask + zeroMask*256 end
        if mask == 0 or mask == 255 then return nil end
    end

    local geometry = state.geometry
    local first = #geometry.indices + 1
    Surface.EmitCell(state, mask, node, x, y, z, zeroMask)
    if first > #geometry.indices then return nil end
    local cell = {}
    if zeroMask == 0 and not field.bEnableInterpolation then cell.fixedMask = mask end
    for i = first, #geometry.indices do
        local vertex = geometry.indices[i] + 1
        local record = records[vertex]
        if not record then
            record = {key=geometry.keys[vertex], position=geometry.vertices[vertex],
                normal=geometry.normals[vertex], uv=geometry.uv[vertex], face=geometry.faces[vertex]}
            if geometry.healthKeys then record.healthKey = geometry.healthKeys[vertex] end
            records[vertex] = record
        end
        cell[#cell + 1] = record
        local axis = geometry.projectionAxes[i]
        if axis then
            cell.projectionAxes = cell.projectionAxes or {}
            cell.projectionAxes[#cell] = axis
        end
    end
    return cell
end

-- 仅供模块按稳定的格子次序分批组装区块，保留跨批次的顶点索引。
function Surface.AssembleChunkBatch(update)
    local geometry, cells, ordered, indices = update.geometry, update.cells, update.ordered, update.indices
    local last = math.min(#ordered, update.nextCell + assemblyCellsPerStep - 1)
    for i = update.nextCell, last do
        local cell = cells[ordered[i]]
        for i, vertex in ipairs(cell) do
            if cell.projectionAxes then geometry.projectionAxes[#geometry.indices + 1] = cell.projectionAxes[i] end
            local index = indices[vertex.key]
            if index == nil then
                index = #geometry.vertices
                indices[vertex.key] = index
                geometry.vertices[index + 1] = vertex.position
                geometry.normals[index + 1] = vertex.normal
                geometry.uv[index + 1] = vertex.uv
                geometry.faces[index + 1] = vertex.face or 0
                if vertex.healthKey then
                    geometry.healthKeys = geometry.healthKeys or {}
                    geometry.healthKeys[index + 1] = vertex.healthKey
                    -- 切面会重排顶点序号。只有沿用原格子的记录，才能复用其偏移位置。
                    geometry.crackRecords = geometry.crackRecords or {}
                    geometry.crackRecords[index + 1] = vertex
                end
            end
            geometry.indices[#geometry.indices + 1] = index
        end
    end
    update.nextCell = last + 1
    return update.nextCell > #ordered
end

-- 仅供模块在首次挖掘时填充脏区之外的原始水平面。
function Surface.SeedFlatFace(state, face, z, rows, cells)
    local base, last = state.base, state.last
    if not z or z < 0 or z >= last[3] - base[3] then return 0 end
    local seeded = 0
    for y = 0, last[2] - base[2] - 1 do
        local row = Surface.NodeIndex(0, y, z)
        local affected = rows[row]
        for x = 0, last[1] - base[1] - 1 do
            if not affected or not affected[x] then
                cells[row + x] = Surface.PlaneCell(state, face, x, y, z)
                seeded = seeded + 1
            end
        end
    end
    return seeded
end

function Surface.BeginChunkUpdate(field, chunk, changedRows, cache, profile)
    if not changedRows or chunk.bWasEdited == nil then
        cache[chunk.key] = nil
        local geometry = Surface.BuildChunk(field, chunk, profile)
        return {geometry=geometry, bDone=true}
    end

    local base, last = Grid.ChunkBounds(field, chunk)
    local rows, cells, previous = {}, {}, cache[chunk.key]
    local scratch = Surface.NewGeometry()
    scratch.keys = {}
    local state = Surface.CreateBuildState(field, base, last, scratch, profile)
    state.bSparseSamples = true
    local bSeedPlanes = not previous and not chunk.bWasEdited and (state.topCell ~= nil or state.bottomCell ~= nil)
    if previous then
        for node, cell in pairs(previous) do cells[node] = cell end
    elseif chunk.bWasEdited then
        -- An existing edited field may predate the cell cache.
        for z = base[3], last[3] - 1 do
            for y = base[2], last[2] - 1 do
                Surface.MarkCellRow(rows, base, last, base[1], last[1] - 1, y, z)
            end
        end
    elseif not bSeedPlanes then
        Surface.MarkInitialCells(field, base, last, rows)
    end
    Surface.MarkChangedCells(base, last, rows, changedRows)
    if bSeedPlanes then
        local top = Surface.SeedFlatFace(state, 6, state.topCell, rows, cells)
        local bottom = Surface.SeedFlatFace(state, 5, state.bottomCell, rows, cells)
        if profile then
            local counts = profile.counts
            counts.seededTopCells = (counts.seededTopCells or 0) + top
            counts.seededBottomCells = (counts.seededBottomCells or 0) + bottom
        end
    end
    local rowKeys = {}
    for row in pairs(rows) do rowKeys[#rowKeys + 1] = row end
    table.sort(rowKeys)
    return {key=chunk.key, cache=cache, state=state, cells=cells, rows=rows, rowKeys=rowKeys, records={},
        nextRow=1, sizeX=last[1] - base[1], visited=0, surfaced=0, profile=profile}
end

-- 每次推进少量格子行或组装单元。未完成的数据由调度任务持有。
function Surface.StepChunkUpdate(update)
    if update.bDone then return update.geometry end
    local profile = update.profile
    local rows, rowKeys, cells = update.rows, update.rowKeys, update.cells
    if update.nextRow <= #rowKeys then
        local last = math.min(#rowKeys, update.nextRow + updateRowsPerStep - 1)
        for index = update.nextRow, last do
            local row = rowKeys[index]
            local z, y = math.floor((row - 1) / nodeSlab), math.floor((row - 1) % nodeSlab / nodeSide)
            local affected = rows[row]
            for x = 0, update.sizeX - 1 do
                if affected[x] then
                    local node = row + x
                    cells[node] = Surface.RebuildCell(update.state, node, x, y, z, update.records, cells[node])
                    update.visited = update.visited + 1
                    if profile and cells[node] then update.surfaced = update.surfaced + 1 end
                end
            end
        end
        update.nextRow = last + 1
        return
    end

    if not update.ordered then
        local ordered = {}
        for node in pairs(cells) do ordered[#ordered + 1] = node end
        table.sort(ordered)
        update.ordered, update.indices, update.nextCell = ordered, {}, 1
        update.geometry = Surface.NewGeometry()
        update.geometry.visitedCells = update.visited
    end
    local bDone = Surface.AssembleChunkBatch(update)
    if bDone then
        if profile then
            profile.surfaceCells = (profile.surfaceCells or 0) + update.surfaced
            profile.rebuiltTriangles = (profile.rebuiltTriangles or 0) + #update.state.geometry.indices / 3
        end
        update.cache[update.key] = cells
        update.bDone = true
        return update.geometry
    end
end

function Surface.UpdateChunk(field, chunk, changedRows, cache, profile)
    local update = Surface.BeginChunkUpdate(field, chunk, changedRows, cache, profile)
    local geometry
    repeat geometry = Surface.StepChunkUpdate(update) until geometry
    return geometry
end

-- 平面追加时只索引新增行。切开后的网格在首次扣血时分批建表，完成后才发布。
local crackBatchSize = 64

-- 仅本模块使用。把指定索引范围内的三角形登记到对应的血量格点。
function Surface.IndexCrackRange(geometry, links, first, last)
    local indices, keys = geometry.indices, geometry.healthKeys
    for i = first, last, 3 do
        for j = i, i+2 do
            local key = keys[indices[j]+1]
            local list = links[key]
            if not list then list = {}; links[key] = list end
            if list[#list] ~= i then list[#list+1] = i end
        end
    end
end

function Surface.IndexCrackBatch(job)
    local geometry = job.geometry
    local links = job.links or {}
    local first = job.cursor or 1
    local last = math.min(first + 3 * crackBatchSize - 1, #geometry.indices)
    Surface.IndexCrackRange(geometry, links, first, last)
    if last == #geometry.indices then
        geometry.crackLinks = links
        job.cursor, job.links = nil, nil
    else
        job.cursor, job.links = last+1, links
    end
end

function Surface.CollectCrackBatch(job)
    local links, affected = job.geometry.crackLinks, job.affected
    for _ = 1, crackBatchSize do
        local key = next(job.changed, job.cursor)
        job.cursor = key
        if not key then
            job.bCollected = true
            return
        end
        local list = links[key]
        if list then
            -- 0 代表受影响但暂不显示，分类后原位存入新档号。
            for _, i in ipairs(list) do affected[i] = 0 end
        end
    end
end

-- 换面和回滚全量分组，普通扣血只计算受影响三角。游标是三角在索引数组中的首位。
function Surface.ClassifyCrackBatch(job)
    local geometry, health, maximum = job.geometry, job.health, job.maximum
    local indices, faces, keys = geometry.indices, geometry.faces, geometry.healthKeys
    local affected, groups, stages = job.affected, job.groups, job.stages
    local limit, ceil = 3 * maximum, math.ceil
    local last = #indices
    local i = job.cursor
    for n = 1, crackBatchSize do
        if affected then i = next(affected, i) else i = i and i+3 or 1 end
        if not i or i > last then
            job.bClassified, job.cursor = true, nil
            return n-1
        end
        local a, b, c = indices[i]+1, indices[i+1]+1, indices[i+2]+1
        local damage = limit - (health[keys[a]] or maximum)
            - (health[keys[b]] or maximum) - (health[keys[c]] or maximum)
        if damage > 0 then
            local stage = math.min(stages, ceil(damage * stages / limit))
            if job.bSeparateInterior and faces[a] == 0 then stage = stage + stages end
            if affected then affected[i] = stage end
            local group = groups[stage]
            if not group then group = {}; groups[stage] = group end
            group[#group+1] = i
        end
    end
    job.cursor = i
    return crackBatchSize
end

-- 保留未命中部分，每次最多整理一档。按索引恢复顺序，以便跳过不变的材质段。
function Surface.StepCrackGroups(job)
    if job.changed and not job.bCollected then
        if not job.geometry.crackLinks then
            Surface.IndexCrackBatch(job)
            return
        end
        job.affected = job.affected or {}
        Surface.CollectCrackBatch(job)
        if not job.bCollected then return end
    end
    if not job.bClassified then
        local count = Surface.ClassifyCrackBatch(job)
        -- 只记录实际读取三点血量的次数，合并旧档和建立索引不计入。
        if job.evaluated then job.evaluated = job.evaluated + count end
        if not job.bClassified then return end
        if not job.affected and not job.geometry.crackPlane then return true end
    end
    local stage = job.mergeStage or 1
    while stage <= job.stageCount do
        local old = job.affected and job.previous and job.previous[stage]
        local group = job.groups[stage]
        if old then
            local first = job.cursor or 1
            local last = math.min(#old, first+crackBatchSize-1)
            for i = first, last do
                local index = old[i]
                local nextStage = job.affected[index]
                if nextStage == nil then
                    if not group then group = {}; job.groups[stage] = group end
                    group[#group+1] = index
                elseif nextStage ~= stage then
                    job.bLeftStage = true
                end
            end
            if last < #old then
                job.cursor, job.mergeStage = last+1, stage
                return
            end
        end
        -- 旧段无三角离开且总数相同，直接沿用已提交的有序段及其详细统计缓存。
        if old and not job.bLeftStage and group and #old == #group then
            job.groups[stage] = old
        elseif group and #group > 1 then
            table.sort(group, job.geometry.crackLess)
        end
        job.mergeStage, job.cursor, job.bLeftStage = stage+1, nil, nil
        if group then return stage == job.stageCount end
        stage = stage + 1
    end
    return true
end

return Surface
