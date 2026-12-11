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

--- 展台内是否已经有产物（按产物落在摆放点附近判定）
--- 这里的判定放在 YXEggComponent 里做（要扫全场景宝物），本类只提供摆放点

--- 取摆放点：直接用展台 Actor 原点（+ DisplayOffsetZ 高度微调）
--- 不再取包围盒：`GetActorBounds` 的返回值个数不可靠，且 `bOnlyCollidingComponents=false` 会把玩家站立判定 Box
--- 一起算进去，摆放点会偏出台面。高度不合适时用蓝图上的 `DisplayOffsetZ` 调。
--- 执行端：双端可用
---@return Vector|nil 摆放点，取不到返回 nil
function BP_DisplayTable_Base:GetDisplayLocation()
    local OffsetZ = tonumber(self.DisplayOffsetZ) or 0

    local Loc = UGCActorComponentUtility.GetActorLocation(self)
    if Loc == nil then
        return nil
    end

    return Vector.New(Loc.X, Loc.Y, Loc.Z + OffsetZ)
end

--- 角色是否站在本展台的 Box 内（手工做盒判定：盒体可能旋转过，这里按未旋转近似，和跑步机同一套做法）
--- 执行端：双端可用
---@param Pawn UGCPlayerPawn 待判定的角色
---@return boolean 在盒内为 true
function BP_DisplayTable_Base:IsPawnInsideBox(Pawn)
    local Box = self.Box
    if Box == nil or Pawn == nil then
        return false
    end

    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc == nil then
        return false
    end

    local BoxLoc = nil
    if Box.K2_GetComponentLocation ~= nil then
        BoxLoc = Box:K2_GetComponentLocation()
    end
    if BoxLoc == nil then
        -- 拿不到组件世界坐标时，按「盒体居中在展台原点」近似（多数展台就是这么摆的）
        BoxLoc = UGCActorComponentUtility.GetActorLocation(self)
    end
    if BoxLoc == nil then
        return false
    end

    local Extent = Box:GetScaledBoxExtent()
    if Extent == nil then
        return false
    end

    local DX = math.abs(PawnLoc.X - BoxLoc.X)
    local DY = math.abs(PawnLoc.Y - BoxLoc.Y)
    local DZ = math.abs(PawnLoc.Z - BoxLoc.Z)

    return DX <= Extent.X and DY <= Extent.Y and DZ <= Extent.Z
end

return BP_DisplayTable_Base