---@class BP_RunningMachine_Base_C:AActor
---@field StaticMesh UStaticMeshComponent
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field RunningMachineID int32
---@field TerritoryID int32
--Edit Below--
-- 跑步机 Actor（场景中预摆放）：Box 是「可交互范围」，玩家碰到就自动吸附到中心并开始跑步。
-- 归属由服务端按「机器上配置的 TerritoryID 与本玩家领地编号是否一致」判定（0 = 未配置，该机器不可用）；玩家主动走开离开 Box 即停止跑步。
-- 服务端：Box 重叠进/出 → 组件按组件计数维护范围，进入即开始、离开即停止。
-- 客户端：只维护本机玩家的重叠计数，供 UI 查询。
local BP_RunningMachine_Base = {}

--- 本地 +X 在水平面上的世界朝向，统一到 [0, 360)。
function BP_RunningMachine_Base:GetRunningYaw()
    return UGCActorComponentUtility.GetActorRotation(self).Yaw % 360
end

--- 引擎回调：Actor 进入场景时执行一次，初始化本地状态并绑定 Box 重叠事件
--- 执行端：双端可用（服务器与客户端各执行一次）
function BP_RunningMachine_Base:ReceiveBeginPlay()
    BP_RunningMachine_Base.SuperClass.ReceiveBeginPlay(self)
    self:LuaInit()
end
	
-- function BP_RunningMachine_Base:ReceiveTick(DeltaTime)
--     BP_RunningMachine_Base.SuperClass.ReceiveTick(self, DeltaTime)
-- end

-- function BP_RunningMachine_Base:ReceiveEndPlay()
--     BP_RunningMachine_Base.SuperClass.ReceiveEndPlay(self) 
-- end

--- 通过踩上来的 Pawn 找到其 PlayerController 上挂的 YXRunningMachineComponent
--- 非玩家 Actor（掉落的枪械、道具等）、人机，以及客户端上其他玩家的 Pawn 取不到对应组件，返回 nil
--- 执行端：双端可用
---@param Pawn UGCPlayerPawn 踩上来的 Pawn
---@return YXRunningMachineComponent|nil 取不到时返回 nil
function BP_RunningMachine_Base:GetCompByPawn(Pawn)
    if Pawn == nil then
        return nil
    end
    local PlayerController = UGCGameSystem.GetPlayerControllerByPlayerPawn(Pawn)
    if PlayerController == nil then
        return nil
    end
    return PlayerController.YXRunningMachineComponent
end

--- Box 重叠开始：服务端转给玩家组件记录范围（进入即自动开始跑步），客户端只累计本机玩家的重叠组件数
--- 执行端：双端可用（服务端记范围，客户端计重叠数供 UI 查询）
---@param OverlappedComponent UPrimitiveComponent 本跑步机的 Box 组件
---@param OtherActor AActor 踏入范围的 Actor（只处理玩家 Pawn）
---@param OtherComp UPrimitiveComponent 触发重叠的对方组件
---@param OtherBodyIndex number 对方组件内的 Body 序号
---@param bFromSweep boolean 是否由扫掠检测触发
---@param SweepResult table 扫掠命中结果
function BP_RunningMachine_Base:Box_OnComponentBeginOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex, bFromSweep, SweepResult)
    -- 非玩家 Actor / 其他玩家的 Pawn：不处理
    local Comp = self:GetCompByPawn(OtherActor)
    if Comp == nil then
        return
    end

    if UGCGameSystem.IsServer() then
        -- 服务端：只记范围（组件内部按组件计数），不再自动开始跑步
        Comp:OnPawnEnter(self, OtherActor)
    else
        -- 客户端：只统计本机玩家的重叠组件数，供 UI 判断是否在范围内
        -- 同一 Pawn 的多个组件会各触发一次 BeginOverlap：按组件计数，全部离开才算离开
        self.LocalOverlapCount = self.LocalOverlapCount + 1
    end
end

--- Box 重叠结束：服务端转给玩家组件维护范围计数（不作为停止条件），客户端按组件数递减
--- 执行端：双端可用（服务端记范围，客户端计重叠数）
---@param OverlappedComponent UPrimitiveComponent 本跑步机的 Box 组件
---@param OtherActor AActor 离开范围的 Actor（非玩家 Pawn 不处理）
---@param OtherComp UPrimitiveComponent 离开重叠的对方组件
---@param OtherBodyIndex number 对方组件内的 Body 序号
function BP_RunningMachine_Base:Box_OnComponentEndOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex)
    if UGCGameSystem.IsServer() then
		ugcprint("[BP_RunningMachine_Base] Box_OnComponentEndOverlap")
        local Comp = self:GetCompByPawn(OtherActor)
        if Comp ~= nil then
            Comp:OnPawnLeave(self, OtherActor)
        end
    else
        -- 非本地玩家的 Pawn 离开不影响本地的重叠计数
        if UGCGameSystem.GetPlayerControllerByPlayerPawn(OtherActor) == nil then
            return
        end

        -- 所有组件都离开后才算真正离开
        local Count = self.LocalOverlapCount - 1
        if Count > 0 then
            self.LocalOverlapCount = Count
            return
        end
        self.LocalOverlapCount = 0
    end
end

--- 本机玩家当前是否在这台跑步机的范围内（客户端供 UI 查询）
--- 执行端：仅客户端（依赖客户端维护的 LocalOverlapCount）
---@return boolean 在范围内为 true
function BP_RunningMachine_Base:IsLocalPlayerInRange()
    return (self.LocalOverlapCount or 0) > 0
end

--- 初始化：只执行一次，建立本地重叠计数并绑定 Box 的重叠进/出事件
--- 执行端：双端可用
function BP_RunningMachine_Base:LuaInit()
	if self.bInitDoOnce then
		return;
	end
	self.bInitDoOnce = true;
	-- 客户端：本地玩家 Pawn 与本跑步机重叠的组件数
	self.LocalOverlapCount = 0;
	-- [Editor Generated Lua] BindingProperty Begin:
	-- [Editor Generated Lua] BindingProperty End;

	-- [Editor Generated Lua] BindingEvent Begin:
	self.Box.OnComponentBeginOverlap:Add(self.Box_OnComponentBeginOverlap, self);
	self.Box.OnComponentEndOverlap:Add(self.Box_OnComponentEndOverlap, self);
	-- [Editor Generated Lua] BindingEvent End;
end

-- [Editor Generated Lua] function define End;

return BP_RunningMachine_Base
