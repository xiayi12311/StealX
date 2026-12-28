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
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")

-- 摆放点相对「台面顶部」的额外高度（cm）：宝物陷进台面填正数、悬空填负数
BP_DisplayTable_Base.DisplayOffsetZ = StealXConfig.Territory.DisplayOffsetZ
 
function BP_DisplayTable_Base:ReceiveBeginPlay()
    BP_DisplayTable_Base.SuperClass.ReceiveBeginPlay(self)
    self:TryRegisterStand()
end

function BP_DisplayTable_Base:TryRegisterStand()
    local State = UGCGameSystem.GetGameState()
    if UE.IsValid(State) and State.RegisterDisplayTable then
        State:RegisterDisplayTable(self)
        return
    end
    self.StandRetry = UGCTimerUtility.CreateLuaTimer(StealXConfig.Treasure.RegistryRetry, function()
        if not UE.IsValid(self) or not self.StandRetry then return end
        self.StandRetry = nil
        self:TryRegisterStand()
    end, false)
end

function BP_DisplayTable_Base:ReceiveEndPlay()
    if self.StandRetry then
        UGCTimerUtility.RemoveLuaTimer(self.StandRetry)
        self.StandRetry = nil
    end
    if UE.IsValid(self.DisplayRegistry) then self.DisplayRegistry:UnregisterDisplayTable(self) end
    self.DisplayBounds = nil
    BP_DisplayTable_Base.SuperClass.ReceiveEndPlay(self)
end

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

local RowSpacing, RowStagger = StealXConfig.Territory.RowSpacing, StealXConfig.Territory.RowStagger

function BP_DisplayTable_Base:GetVisitPoints()
    if UGCGameSystem.IsServer() then return end
    if self.VisitPoints then return self.VisitPoints end

    local Points = {}
    local function AddSide(Count, Arrows)
        local First = #Points + 1
        local Out = { X = 0, Y = 0, Z = 0 }
        for Index = 1, math.min(Count or 0, 3) do
            local Arrow = Arrows[Index]
            if UGCObjectUtility.IsObjectValid(Arrow) then
                local Yaw = math.rad(Arrow:K2_GetComponentRotation().Yaw)
                Out.X, Out.Y = Out.X - math.cos(Yaw), Out.Y - math.sin(Yaw)
                Points[#Points + 1] = { Row = 1, Arrow = Arrow, Location = Arrow:K2_GetComponentLocation() }
            end
        end
        -- 同侧用平均朝向向外平移，避免扇形箭头把后排推到相邻展台。
        if First > #Points or VectorHelper.LengthSquared(Out) < 0.001 then return end
        Out = VectorHelper.Normalize(Out)
        for Index = First, #Points do
            local Front = Points[Index]
            for Row = 2, StealXConfig.Territory.VisitRows do
                local Offset = VectorHelper.MulNumber(Out, (Row - 1) * RowSpacing)
                if Row == 2 then
                    Offset.X = Offset.X - Out.Y * RowStagger
                    Offset.Y = Offset.Y + Out.X * RowStagger
                end
                Points[#Points + 1] = { Row = Row, Location = VectorHelper.Add(Front.Location, Offset) }
            end
        end
    end
    AddSide(self.LeftVisitCount, { self.Left_01, self.Left_02, self.Left_03 })
    AddSide(self.RightVisitCount, { self.Right_01, self.Right_02, self.Right_03 })
    self.VisitPoints = Points
    return Points
end

return BP_DisplayTable_Base
