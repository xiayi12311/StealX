local Mesh = {}

-- The vertices follow the winding of UE4's GenerateBoxMesh. The
-- mathematical cross product of the ordered edges points inward.
Mesh.Faces = {
    { x =  1, y =  0, z =  0, corners = { {1, 0, 0}, {1, 0, 1}, {1, 1, 1}, {1, 1, 0} } },
    { x = -1, y =  0, z =  0, corners = { {0, 0, 0}, {0, 1, 0}, {0, 1, 1}, {0, 0, 1} } },
    { x =  0, y =  1, z =  0, corners = { {0, 1, 0}, {1, 1, 0}, {1, 1, 1}, {0, 1, 1} } },
    { x =  0, y = -1, z =  0, corners = { {0, 0, 0}, {0, 0, 1}, {1, 0, 1}, {1, 0, 0} } },
    { x =  0, y =  0, z =  1, corners = { {0, 0, 1}, {0, 1, 1}, {1, 1, 1}, {1, 0, 1} } },
    { x =  0, y =  0, z = -1, corners = { {0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0} } },
}

local uvs = { {X = 0, Y = 0}, {X = 0, Y = 1}, {X = 1, Y = 1}, {X = 1, Y = 0} }

function Mesh.NewGeometry()
    return { vertices = {}, indices = {}, normals = {}, uv = {} }
end

function Mesh.AppendFace(geometry, face, x, y, z, sizeX, sizeY, sizeZ)
    local vertices = geometry.vertices
    local indices = geometry.indices
    local first = #vertices
    local normal = { X = face.x, Y = face.y, Z = face.z }
    for index, corner in ipairs(face.corners) do
        local vertex = first + index
        vertices[vertex] = {
            X = x + corner[1] * sizeX,
            Y = y + corner[2] * sizeY,
            Z = z + corner[3] * sizeZ,
        }
        geometry.normals[vertex] = normal
        geometry.uv[vertex] = uvs[index]
    end

    -- Native triangle indices are zero-based, unlike the Lua array keys.
    local index = #indices
    indices[index + 1] = first
    indices[index + 2] = first + 1
    indices[index + 3] = first + 3
    indices[index + 4] = first + 1
    indices[index + 5] = first + 2
    indices[index + 6] = first + 3
end

-- 仅供本模块使用
function Mesh.MakeNativeVectors(values, bTwoDimensions)
    local result = {}
    for index, vector in ipairs(values) do
        if bTwoDimensions then
            result[index] = UGCMathUtility.MakeVector2D(vector.X, vector.Y)
        else
            result[index] = UGCMathUtility.MakeVector(vector.X, vector.Y, vector.Z)
        end
    end
    return result
end

-- The current OE editor reflects these members but does not emit their Lua
-- stubs. Try the UE4 section signature with plain arrays first. The typed
-- vector fallback still uses a Lua table for each array argument.
local bindings = {
    { method = "CreateMeshSection_LinearColor", bNativeVectors = false },
    { method = "CreateMeshSection", bNativeVectors = false },
    { method = "CreateMeshSection_LinearColor", bNativeVectors = true },
    { method = "CreateMeshSection", bNativeVectors = true },
}

-- 仅供本模块使用
function Mesh.SubmitSection(component, geometry, binding, section, bCreateCollision, profile)
    local method = component[binding.method]
    assert(method ~= nil, binding.method .. " is unavailable in the Lua runtime")
    local prepareStartedAt = profile and profile.clock()
    local vertices, normals, uv = geometry.vertices, geometry.normals, geometry.uv
    if binding.bNativeVectors then
        vertices = Mesh.MakeNativeVectors(vertices, false)
        normals = Mesh.MakeNativeVectors(normals, false)
        uv = Mesh.MakeNativeVectors(uv, true)
    end
    local startedAt = profile and profile.clock()
    if profile then
        profile.values.mesh_prepare = (profile.values.mesh_prepare or 0) + startedAt - prepareStartedAt
    end
    method(component, section, vertices, geometry.indices, normals, uv, {}, {}, bCreateCollision)
    if profile then
        local elapsed = profile.clock() - startedAt
        local phase = bCreateCollision and "mesh_create_with_collision" or "mesh_create_visual"
        profile.values[phase] = (profile.values[phase] or 0) + elapsed
        local chunk = profile.currentMeshChunk
        if chunk then
            local sections = chunk.sections
            sections[#sections + 1] = {index=section, bCollision=bCreateCollision, create=elapsed,
                prepare=startedAt - prepareStartedAt, triangles=#geometry.indices / 3, vertices=#geometry.vertices}
        end
    end

    local bCountAvailable, count = pcall(function()
        return component:GetNumSections()
    end)
    if bCountAvailable and type(count) == "number" then
        assert(count > 0, "mesh section was not created")
    end
end

function Mesh.ClearSection(component, section, bCollision, profile)
    local chunk = profile and profile.currentMeshChunk
    local startedAt = chunk and profile.clock()
    component:ClearMeshSection(section)
    if chunk then
        local sections = chunk.sections
        sections[#sections + 1] = {index=section, bCollision=bCollision, clear=profile.clock() - startedAt}
    end
end

function Mesh.Submit(state, geometry, section, profile)
    section = section or 0
    local component = state.component
    assert(component, "ProceduralMeshComponent is required")

    if #geometry.indices == 0 then
        Mesh.ClearSection(component, section, not state.bDisableCollision, profile)
        return { quads = 0, triangles = 0, vertices = 0 }
    end

    local binding = state.meshBinding
    local bCreateCollision = not state.bDisableCollision
    if binding then
        Mesh.SubmitSection(component, geometry, binding, section, bCreateCollision, profile)
    else
        local errors = {}
        for _, candidate in ipairs(bindings) do
            local bOk, err = pcall(Mesh.SubmitSection, component, geometry, candidate, section, bCreateCollision, profile)
            if bOk then
                binding = candidate
                state.meshBinding = candidate
                break
            end
            local vectors = candidate.bNativeVectors and "native vectors" or "table vectors"
            errors[#errors + 1] = candidate.method .. " (" .. vectors .. "): " .. tostring(err)
        end
        assert(binding, "procedural mesh submission failed: " .. table.concat(errors, " | "))
    end

    return {
        quads = #geometry.indices / 6,
        triangles = #geometry.indices / 3,
        vertices = #geometry.vertices,
        method = binding.method,
        bNativeVectors = binding.bNativeVectors,
    }
end

return Mesh
