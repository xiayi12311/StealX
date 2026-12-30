---@class BP_DisplayTable_Base_C:AActor
---@field Box UBoxComponent
---@field STCustomMesh USTCustomMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field TableID int32
--Edit Below--
---@type BP_DisplayTable_Base_C
local BP_DisplayTable_Base = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

-- 摆放点相对「台面顶部」的额外高度（cm）：宝物陷进台面填正数、悬空填负数
BP_DisplayTable_Base.DisplayOffsetZ = 0
 
--- 向当前对局登记展台。
--- 执行端：双端可用
function BP_DisplayTable_Base:ReceiveBeginPlay()
    BP_DisplayTable_Base.SuperClass.ReceiveBeginPlay(self)
    self:TryRegisterStand()
end

--- 等待对局管理对象就绪后注册展台。
--- 执行端：双端可用
function BP_DisplayTable_Base:TryRegisterStand()
    local State = UGCGameSystem.GetGameState()
    if UE.IsValid(State) and State.RegisterDisplayTable then
        State:RegisterDisplayTable(self)
        return
    end
    self.StandRetry = UGCTimerUtility.CreateLuaTimer(GameData.TreasureRegistryRetry, function()
        if not UE.IsValid(self) or not self.StandRetry then return end
        self.StandRetry = nil
        self:TryRegisterStand()
    end, false)
end

--- 注销展台并清除重试和边界缓存。
--- 执行端：双端可用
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
--- 初始化展台碰撞事件绑定。
--- 执行端：双端可用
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

--- 接收展台开始重叠事件，当前未处理。
--- 执行端：双端可用
---@param OverlappedComponent UPrimitiveComponent 触发重叠事件的碰撞组件
---@param OtherActor AActor 与碰撞区域重叠的对象
---@param OtherComp UPrimitiveComponent 对方的碰撞组件
---@param OtherBodyIndex number 对方碰撞体索引
---@param bFromSweep boolean 是否由扫掠移动触发
---@param SweepResult FHitResult 扫掠命中信息
---@return nil 保留的事件回调
function BP_DisplayTable_Base:Box_OnComponentBeginOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex, bFromSweep, SweepResult)
	return nil;
end

--- 接收展台结束重叠事件，当前未处理。
--- 执行端：双端可用
---@param OverlappedComponent UPrimitiveComponent 触发重叠事件的碰撞组件
---@param OtherActor AActor 与碰撞区域重叠的对象
---@param OtherComp UPrimitiveComponent 对方的碰撞组件
---@param OtherBodyIndex number 对方碰撞体索引
---@return nil 保留的事件回调
function BP_DisplayTable_Base:Box_OnComponentEndOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex)
	return nil;
end

-- [Editor Generated Lua] function define End;

--- 获取用于计算摆放高度的台面网格。
--- 执行端：双端可用
---@return USTCustomMeshComponent|nil 展台台面组件
function BP_DisplayTable_Base:GetDisplayMesh()
    return self.STCustomMesh
end

return BP_DisplayTable_Base
