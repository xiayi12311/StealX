---@class DisplayTest_C:AActor
---@field Box UBoxComponent
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type DisplayTest_C
local DisplayTest = {}

-- 摆放点相对「台面顶部」的额外高度（cm）：产物陷进台面填正数、悬空填负数
DisplayTest.DisplayOffsetZ = 0

--[[
function DisplayTest:ReceiveBeginPlay()
    DisplayTest.SuperClass.ReceiveBeginPlay(self)
end
--]]

--[[
function DisplayTest:ReceiveTick(DeltaTime)
    DisplayTest.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

--[[
function DisplayTest:ReceiveEndPlay()
    DisplayTest.SuperClass.ReceiveEndPlay(self) 
end
--]]

--[[
function DisplayTest:GetReplicatedProperties()
    return
end
--]]

--[[
function DisplayTest:GetAvailableServerRPCs()
    return
end
--]]

-- [Editor Generated Lua] function define Begin:
function DisplayTest:LuaInit()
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

function DisplayTest:Box_OnComponentBeginOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex, bFromSweep, SweepResult)
	return nil;
end

function DisplayTest:Box_OnComponentEndOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex)
	return nil;
end

-- [Editor Generated Lua] function define End;

function DisplayTest:GetDisplayMesh()
    return self.StaticMesh
end

return DisplayTest
