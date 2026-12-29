-- Alpha fog fix
-- Turns on alpha testing only for the meshes listed below, so that MGE XE's
-- depth pass skips their see-through pixels.

-- Package
local alphaFix  = {}

-- Part of the mesh path or object ID, in lower case = alpha threshold (0-255).
-- Higher cuts more of the faint pixels.
local WHITELIST = {
    ["furn_web"] = 100,
    ["glowbug"]  = 50,
    ["flies"]    = 50,
}

local BLEND     = 0x0001
local TEST      = 0x0200
local FUNC      = 0x1C00 -- test function bits
local GREATER   = 4 * 0x0400

function alphaFix.fix(object, threshold)
    local alpha = object.alphaProperty
    if not alpha then return false end

    local flags = alpha.propertyFlags
    if bit.band(flags, BLEND) == 0 or bit.band(flags, TEST) ~= 0 then
        return false
    end

    alpha.propertyFlags = bit.bor(bit.band(flags, bit.bnot(FUNC)), TEST, GREATER)
    alpha.alphaTestRef = threshold
    return true
end

function alphaFix.getThreshold(object)
    local id = (object.id or ""):lower()
    local mesh = (object.mesh or ""):lower()
    for name, threshold in pairs(WHITELIST) do
        -- plain text match, no Lua patterns
        if id:find(name, 1, true) or mesh:find(name, 1, true) then
            return threshold
        end
    end
end

function alphaFix.onSceneNodeCreated(e)
    local threshold = alphaFix.getThreshold(e.reference.object)
    if not threshold then return end

    local root = e.reference.sceneNode
    if not root then return end

    local changed = alphaFix.fix(root, threshold)
    if root.children then
        for node in root:traverse() do
            changed = alphaFix.fix(node, threshold) or changed
        end
    end

    if changed then
        root:updateProperties()
    end
end

return alphaFix
