---@class Test_Visitor_C:YX_VisitorBase_C
--Edit Below--
local Test_Visitor = {}

local Base = require("Script.Blueprint.YXBlueprint.SpecialCharacter.YX_VisitorBase")
Test_Visitor = setmetatable({}, {__index = Base})
Test_Visitor.__index = Base

return Test_Visitor
