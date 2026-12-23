---@class Test_Visitor1_C:YX_VisitorBase_C
--Edit Below--
local Test_Visitor1 = {}

local Base = require("Script.Blueprint.YXBlueprint.SpecialCharacter.YX_VisitorBase")
Test_Visitor1 = setmetatable({}, {__index = Base})
Test_Visitor1.__index = Base

return Test_Visitor1
