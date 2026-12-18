---@class BP_DisplayTable_Base_C:AActor
---@field Right_03 UArrowComponent
---@field Right_02 UArrowComponent
---@field Right_01 UArrowComponent
---@field Left_03 UArrowComponent
---@field Left_02 UArrowComponent
---@field Left_01 UArrowComponent
---@field Box UBoxComponent
---@field STCustomMesh USTCustomMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field LeftVisitCount int32
---@field RightVisitCount int32
---@field TableID int32
--Edit Below--
---@type BP_DisplayTable_Base_C
local BP_DisplayTable_Base = {}

-- 摆放点相对「台面顶部」的额外高度（cm）：宝物陷进台面填正数、悬空填负数
BP_DisplayTable_Base.DisplayOffsetZ = 0
 
--[[
function BP_DisplayTable_Base:ReceiveBeginPlay()
    BP_DisplayTable_Base.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function BP_DisplayTable_Base:ReceiveTick(DeltaTime)
    BP_DisplayTable_Base.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function BP_DisplayTable_Base:ReceiveEndPlay()
    BP_DisplayTable_Base.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function BP_DisplayTable_Base:GetReplicatedProperties()
    return
end
--]]

--[[
function BP_DisplayTable_Base:GetAvailableServerRPCs()
    return
end
--]]

-- [Editor Generated Lua] function define Begin:
function BP_DisplayTable_Base:LuaInit()
	if self.bInitDoOnce then
		return;
	end
	self.bInitDoOnce = true;
	-- [Editor Generated Lua] BindingProperty Begin:
	-- [Editor Generated Lua] BindingProperty End;
	
	-- [Editor Generated Lua] BindingEvent Begin:
	self.Box.OnComponentBeginOverlap:Add(self.Box_OnComponentBeginOverlap, self);
	self.Box.OnComponentEndOverlap:Add(self.Box_OnComponentEndOverlap, self);
	-- [Editor Generated Lua] BindingEvent End;
end

function BP_DisplayTable_Base:Box_OnComponentBeginOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex, bFromSweep, SweepResult)
	return nil;
end

function BP_DisplayTable_Base:Box_OnComponentEndOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex)
	return nil;
end

-- [Editor Generated Lua] function define End;

function BP_DisplayTable_Base:GetDisplayMesh()
    return self.STCustomMesh
end

function BP_DisplayTable_Base:GetVisitPoints()
    if UGCGameSystem.IsServer() then return end
    if self.VisitPoints then return self.VisitPoints end

    local Points = {}
    local function AddSide(Side, Count, Arrows)
        for Index = 1, math.min(Count or 0, 3) do
            local Arrow = Arrows[Index]
            if UGCObjectUtility.IsObjectValid(Arrow) then
                Points[#Points + 1] = { Side = Side, Index = Index, Arrow = Arrow }
            end
        end
    end
    AddSide("Left", self.LeftVisitCount, { self.Left_01, self.Left_02, self.Left_03 })
    AddSide("Right", self.RightVisitCount, { self.Right_01, self.Right_02, self.Right_03 })
    self.VisitPoints = Points
    return Points
end

return BP_DisplayTable_Base
