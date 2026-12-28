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
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

-- 摆放点相对「台面顶部」的额外高度（cm）：宝物陷进台面填正数、悬空填负数
BP_DisplayTable_Base.DisplayOffsetZ = 0
BP_DisplayTable_Base.VisitRows = 3  -- 每侧游客候选站位的总排数（排，正整数，含首排），展台生成和游客选位共用。
 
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

local RowSpacing, RowStagger = 55, 32  -- 游客排距和第二排横向错位（厘米）

--- 按两侧箭头和排距生成并缓存游客站位。
---@return table[]|nil 客户端候选站位列表，含排号和位置或箭头引用
function BP_DisplayTable_Base:GetVisitPoints()
    if UGCGameSystem.IsServer() then return end
    if self.VisitPoints then return self.VisitPoints end

    local Points = {}
    --- 沿一侧箭头方向补齐各排站位。
    ---@param Count number 要生成的站位数
    ---@param Arrows table 指示站位方向的箭头组件列表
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
            for Row = 2, self.VisitRows do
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
