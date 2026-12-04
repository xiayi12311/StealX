---@class BP_RunningMachine_Base_C:AActor
---@field StaticMesh UStaticMeshComponent
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field RunningMachineID int32
--Edit Below--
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
		ugcprint("[BP_RunningMachine_Base] Box_OnComponentBeginOverlap")
        Comp:OnPawnEnter(self, OtherActor)
    else
        -- 客户端只做表现（飘字、抖动）
        local PlayerState = UGCGameSystem.GetPlayerStateByPlayerPawn(OtherActor)
        local Cfg = Comp:GetConfigByID(self.RunningMachineID)
        if PlayerState == nil or not Comp:IsValidConfig(Cfg) then
            return
        end
        -- 同一 Pawn 的多个组件会各触发一次 BeginOverlap：计数用于判断何时完全离开；进入事件每次都广播，
        -- 由 UI 自己保证重复进入时不重复起计时器
        self.LocalOverlapCount = self.LocalOverlapCount + 1
        PlayerState.EnterRunningMachineDelegate:Broadcast(Cfg.AddInterval, Cfg.AddSpeed)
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

        local PlayerState = UGCGameSystem.GetPlayerStateByPlayerPawn(OtherActor)
        if PlayerState == nil then
            return
        end
        PlayerState.LeaveRunningMachineDelegate:Broadcast()
    end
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
