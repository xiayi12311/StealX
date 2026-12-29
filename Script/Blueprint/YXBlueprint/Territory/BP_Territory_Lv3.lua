---@class BP_Territory_Lv3_C:BP_Territory_Base_C
---@field UpgradeSign UChildActorComponent
---@field DIsplayTable_10 UChildActorComponent
---@field DIsplayTable_9 UChildActorComponent
---@field DIsplayTable_8 UChildActorComponent
---@field DIsplayTable_7 UChildActorComponent
---@field DIsplayTable_6 UChildActorComponent
---@field DIsplayTable_5 UChildActorComponent
---@field DIsplayTable_4 UChildActorComponent
---@field DIsplayTable_3 UChildActorComponent
---@field DIsplayTable_2 UChildActorComponent
---@field DIsplayTable_1 UChildActorComponent
---@field StaticMesh UStaticMeshComponent
--Edit Below--
local BP_Territory_Lv3 = {}

local Base = require("Script.Blueprint.YXBlueprint.Territory.BP_Territory_Base")
BP_Territory_Lv3 = setmetatable({}, {__index = Base})
BP_Territory_Lv3.__index = Base
Base.InitLayoutClass(BP_Territory_Lv3)

return BP_Territory_Lv3
