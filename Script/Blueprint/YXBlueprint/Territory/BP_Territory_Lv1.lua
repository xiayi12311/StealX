---@class BP_Territory_Lv1_C:BP_Territory_Base_C
---@field UpgradeSign UChildActorComponent
---@field DIsplayTable_6 UChildActorComponent
---@field DIsplayTable_5 UChildActorComponent
---@field DIsplayTable_4 UChildActorComponent
---@field DIsplayTable_3 UChildActorComponent
---@field DIsplayTable_2 UChildActorComponent
---@field DIsplayTable_1 UChildActorComponent
---@field StaticMesh UStaticMeshComponent
--Edit Below--
local BP_Territory_Lv1 = {}

local Base = require("Script.Blueprint.YXBlueprint.Territory.BP_Territory_Base")
BP_Territory_Lv1 = setmetatable({}, {__index = Base})
BP_Territory_Lv1.__index = Base
Base.InitTerritoryClass(BP_Territory_Lv1)

return BP_Territory_Lv1
