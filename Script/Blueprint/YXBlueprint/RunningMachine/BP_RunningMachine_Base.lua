---@class BP_RunningMachine_Base_C:AActor
---@field StaticMesh UStaticMeshComponent
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field RunningMachineID int32
--Edit Below--
-- 跑步机 Actor（场景中预摆放）：Box 只表示「可交互范围」，踩上去不会自动开始跑步。
-- 开始跑步由玩家点 2D UI 按钮触发（C2S → 服务端校验后开始）；服务端校验归属用「机器是否在本玩家领地内」。
-- 服务端：Box 重叠进出 → 组件按组件计数维护范围；离开范围时组件停止跑步。
-- 客户端：只维护本机玩家的重叠计数，供 UI 判断是否显示「开始跑步」按钮。
local BP_RunningMachine_Base = {}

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

-- 通过踩上来的 Pawn 找到其 PlayerController 上挂的 YXRunningMachineComponent
-- 非玩家 Actor（掉落的枪械、道具等）、人机，以及客户端上其他玩家的 Pawn 取不到对应组件，返回 nil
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

-- 本机玩家当前是否在这台跑步机的范围内（客户端供 UI 查询）
function BP_RunningMachine_Base:IsLocalPlayerInRange()
    return (self.LocalOverlapCount or 0) > 0
end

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
