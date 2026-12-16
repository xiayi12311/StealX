---@class BP_DisplayTable_Base_C:AActor
---@field Box UBoxComponent
---@field STCustomMesh USTCustomMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type BP_DisplayTable_Base_C
local BP_DisplayTable_Base = {}

-- 摆放点相对「台面顶部」的额外高度（cm）：产物陷进台面填正数、悬空填负数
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

return BP_DisplayTable_Base
