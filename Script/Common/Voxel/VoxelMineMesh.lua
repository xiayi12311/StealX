local Mesh = {}

function Mesh.NewGeometry()
    return { vertices = {}, indices = {}, normals = {}, uv = {} }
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
function Mesh.SubmitSection(component, geometry, binding, section, bCreateCollision)
    local method = component[binding.method]
    assert(method ~= nil, binding.method .. " is unavailable in the Lua runtime")
    local vertices, normals, uv = geometry.vertices, geometry.normals, geometry.uv
    if binding.bNativeVectors then
        vertices = Mesh.MakeNativeVectors(vertices, false)
        normals = Mesh.MakeNativeVectors(normals, false)
        uv = Mesh.MakeNativeVectors(uv, true)
    end
    method(component, section, vertices, geometry.indices, normals, uv, {}, geometry.tangents or {}, bCreateCollision)

    local bCountAvailable, count = pcall(function()
        return component:GetNumSections()
    end)
    if bCountAvailable and type(count) == "number" then
        assert(count > 0, "mesh section was not created")
    end
end

function Mesh.ClearSection(component, section)
    component:ClearMeshSection(section)
end

function Mesh.Submit(state, geometry, section)
    section = section or 0
    local component = state.component
    assert(component, "ProceduralMeshComponent is required")

    if #geometry.indices == 0 then
        Mesh.ClearSection(component, section)
        return { quads = 0, triangles = 0, vertices = 0 }
    end

    local binding = state.meshBinding
    local bCreateCollision = not state.bDisableCollision
    if state.bSkipTangents then geometry.tangents = nil end
    if binding and (not geometry.tangents or state.bTangentsAccepted) then
        Mesh.SubmitSection(component, geometry, binding, section, bCreateCollision)
    else
        binding = nil
        local errors = {}
        for _, candidate in ipairs(bindings) do
            local bOk, err = pcall(Mesh.SubmitSection, component, geometry, candidate, section, bCreateCollision)
            if bOk then
                binding = candidate
                state.meshBinding = candidate
                if geometry.tangents then state.bTangentsAccepted = true end
                break
            end
            local vectors = candidate.bNativeVectors and "native vectors" or "table vectors"
            errors[#errors + 1] = candidate.method .. " (" .. vectors .. "): " .. tostring(err)
        end
        -- 仅当此端所有绑定都拒绝切线数组时，按原签名重试一次，避免整块地形消失。
        if not binding and geometry.tangents then
            state.bSkipTangents = true
            geometry.tangents = nil
            return Mesh.Submit(state, geometry, section)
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
