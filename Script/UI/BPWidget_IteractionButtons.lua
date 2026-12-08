---@class BPWidget_IteractionButtons_C:UUserWidget
---@field Button_Drop UButton
---@field Button_Incubate UButton
---@field Button_Steal UButton
---@field ProgressBar_Pick UProgressBar
---@field Button_SdfRope UButton
---@field Text_SdfRope UTextBlock
---@field ProgressBar_SdfRope UProgressBar
---@field WidgetSwitcher_PickDrop UWidgetSwitcher
--Edit Below--
local BPWidget_IteractionButtons = { bInitDoOnce = false }
local Rope = UGCGameSystem.UGCRequire("Script.Common.SdfRope")
-- 交互按钮 UI：控制蛋的拾取、放下与孵化
--   WidgetSwitcher_PickDrop：index 0 = 偷取(pick)，index 1 = 放下(drop)，index 2 = 孵化(incubate)
--   持有蛋且在自己领地内 → 显示 孵化；持有蛋但不在自己的领地内 → 显示 放下；
--   未持有且附近有可拾取的蛋 → 显示 偷取；都没有 → 折叠
--   长按 pick 满 HoldDuration 秒才真正拾取，ProgressBar_Pick 显示长按进度
--   全部用 CreateLuaTimer 驱动（不使用 Tick）
-- 长按拾取所需时长（秒）
BPWidget_IteractionButtons.HoldDuration = 1.5
-- 交互状态刷新间隔（秒）
BPWidget_IteractionButtons.RefreshInterval = 0.1
-- 长按进度刷新间隔（秒）
BPWidget_IteractionButtons.ProgressInterval = 0.05
function BPWidget_IteractionButtons:Construct()
	self:LuaInit()
	if self.Button_SdfRope and not self.bSdfRopeBound then
		self.Button_SdfRope.OnPressed:Add(self.StartRopeHold,self)
		self.Button_SdfRope.OnReleased:Add(self.ReleaseRopeHold,self)
		self.bSdfRopeBound = true
	end
	self:RefreshState()
	if not self.RefreshTimer then
		self.RefreshTimer = UGCTimerUtility.CreateLuaTimer(self.RefreshInterval,function()
			self:RefreshState()
		end,true,nil,nil,false,false)
	end
end
-- function BPWidget_IteractionButtons:Tick(MyGeometry, InDeltaTime)
-- end
function BPWidget_IteractionButtons:Destruct()
	self:CancelRopeHold()
	if self.bSdfRopeBound and self.Button_SdfRope then
		self.Button_SdfRope.OnPressed:Remove(self.StartRopeHold,self)
		self.Button_SdfRope.OnReleased:Remove(self.ReleaseRopeHold,self)
	end
	self.bSdfRopeBound, self.SdfRopeTarget = false,nil
	self:StopTimers()
end
-- [Editor Generated Lua] function define Begin:
function BPWidget_IteractionButtons:LuaInit()
	if self.bInitDoOnce then
		return;
	end
	self.bInitDoOnce = true;
	-- [Editor Generated Lua] BindingProperty Begin:
	-- [Editor Generated Lua] BindingProperty End;
	
	-- [Editor Generated Lua] BindingEvent Begin:
	self.Button_Steal.OnPressed:Add(self.Button_Steal_OnPressed, self);
	self.Button_Steal.OnReleased:Add(self.Button_Steal_OnReleased, self);
	self.Button_Drop.OnClicked:Add(self.Button_Drop_OnClicked, self);
	self.Button_Incubate.OnClicked:Add(self.Button_Incubate_OnClicked, self);
	-- [Editor Generated Lua] BindingEvent End;
	self.bHoldingPick = false
	self.HoldElapsed = 0
	self.ProgressBar_Pick:SetPercent(0)
	self:RefreshState()
	-- Construct 启动刷新，控件重新显示时也会恢复刷新。
end
function BPWidget_IteractionButtons:Button_Steal_OnPressed()
	-- 开始长按：起一个循环计时器推进进度
	self.bHoldingPick = true
	self.HoldElapsed = 0
	self.ProgressBar_Pick:SetPercent(0)
	if self.ProgressTimer ~= nil then
		UGCTimerUtility.RemoveLuaTimer(self.ProgressTimer)
	end
	self.ProgressTimer = UGCTimerUtility.CreateLuaTimer(self.ProgressInterval, function()
		self:OnPickHoldProgress()
	end, true)
end

function BPWidget_IteractionButtons:Button_Steal_OnReleased()
	-- 未按满时长就松开：取消本次拾取并清空进度
	self:CancelPickHold()
end

function BPWidget_IteractionButtons:Button_Drop_OnClicked()
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_DropEgg")
end

function BPWidget_IteractionButtons:Button_Incubate_OnClicked()
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_IncubateEgg")
end

-- [Editor Generated Lua] function define End;
-- 长按进度推进：进度满即拾取
function BPWidget_IteractionButtons:OnPickHoldProgress()
	if not self.bHoldingPick then
		return
	end

	self.HoldElapsed = (self.HoldElapsed or 0) + self.ProgressInterval
	local Percent = self.HoldElapsed / self.HoldDuration
	if Percent > 1 then
		Percent = 1
	end

	self.ProgressBar_Pick:SetPercent(Percent)
	if self.HoldElapsed >= self.HoldDuration then
		self:CancelPickHold()
		local GameState = UGCGameSystem.GetGameState()
		GameState.YX_RPCComponent:SendToServerWithKey("C2S_PickEgg")
	end
end

-- 仅供本控件使用。从控件上下文获取玩家，客户端控件可回退到本地玩家。
function BPWidget_IteractionButtons:GetInteractionController()
	local controller = self:GetOwningPlayer()
	if UE.IsValid(controller) then return controller end
	if not UGCGameSystem.IsServer() then
		controller = UGCGameSystem.GetLocalPlayerController()
		if UE.IsValid(controller) then return controller end
	end
end

-- 仅供本控件使用，判断本机玩家是否正在返程上升。
function BPWidget_IteractionButtons:IsSdfRopeRising(controller)
	controller = controller or self:GetInteractionController()
	return UE.IsValid(controller) and controller.SdfRopeRise ~= nil
end

-- 按当前交互状态刷新显示与切换项
function BPWidget_IteractionButtons:RefreshState()
	if self.bSdfRopeBound then
		local controller = self:GetInteractionController()
		local pawn = controller and UGCGameSystem.GetPlayerPawnByPlayerController(controller)
		local owner = controller and UGCGameSystem.GetPlayerKeyByPlayerController(controller)
		local bRising = self:IsSdfRopeRising(controller)
		if not bRising and self.SdfRopeHold and not Rope.DistanceIfReachable(self.SdfRopeHold.actor,pawn,owner) then
			self:CancelRopeHold()
		end
		self.SdfRopeTarget = self.SdfRopeHold and self.SdfRopeHold.actor or Rope.GetReachableOwned(pawn,owner)
		if bRising ~= self.bSdfRopeRising then
			self.bSdfRopeRising = bRising
			if self.Text_SdfRope then
				self.Text_SdfRope:SetText(bRising and "松手" or "长按返程")
			end
			if self.ProgressBar_SdfRope then self.ProgressBar_SdfRope:SetPercent(0) end
		end
		self.Button_SdfRope:SetVisibility((bRising or self.SdfRopeTarget) and ESlateVisibility.Visible
			or ESlateVisibility.Collapsed)
	end
	local State = self:GetInteractionState()
	if State == "Incubate" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(2)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "Drop" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(1)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "Pick" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(0)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	else
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.Collapsed)
		self:CancelPickHold()
	end
end

-- 仅供本控件使用，长按期间锁定目标，离开绳段或松开时取消。
function BPWidget_IteractionButtons:SendRopeHold(action,hold)
	local controller = self:GetInteractionController()
	if not controller then return end
	if UGCGameSystem.IsServer() then
		controller:RPC_SdfRopeHold(action,hold.owner,hold.serial)
	else
		UnrealNetwork.CallUnrealRPC(controller,controller,"RPC_SdfRopeHold",action,hold.owner,hold.serial)
	end
end

function BPWidget_IteractionButtons:StartRopeHold()
	local controller = self:GetInteractionController()
	if self:IsSdfRopeRising(controller) then
		controller:ReleaseSdfRopeRise()
		return
	end
	local actor = self.SdfRopeTarget
	local info = UE.IsValid(actor) and actor.SdfRopeInfo
	if not info or self.SdfRopeHold then return end
	if not controller or info.owner ~= UGCGameSystem.GetPlayerKeyByPlayerController(controller) then return end
	local hold = {actor=actor,owner=info.owner,serial=info.serial,
		started=KismetSystemLibrary.GetGameTimeInSeconds(controller)}
	self.SdfRopeHold = hold
	self:SendRopeHold("begin",hold)
	self.SdfRopeProgressTimer = UGCTimerUtility.CreateLuaTimer(self.ProgressInterval,function()
		if self.SdfRopeHold ~= hold then return end
		if not UE.IsValid(controller) then
			self:CancelRopeHold()
			return
		end
		local elapsed = KismetSystemLibrary.GetGameTimeInSeconds(controller)-hold.started
		self.ProgressBar_SdfRope:SetPercent(math.min(1,elapsed/Rope.HoldSeconds))
		if elapsed >= Rope.HoldSeconds then self:FinishRopeHold(hold) end
	end,true,nil,nil,false,false)
end

function BPWidget_IteractionButtons:ReleaseRopeHold()
	if self:IsSdfRopeRising() then return end
	local hold = self.SdfRopeHold
	local controller = self:GetInteractionController()
	if hold and controller
		and KismetSystemLibrary.GetGameTimeInSeconds(controller)-hold.started >= Rope.HoldSeconds then
		self:FinishRopeHold(hold)
	else
		self:CancelRopeHold()
	end
end

function BPWidget_IteractionButtons:FinishRopeHold(hold)
	self.SdfRopeHold = nil
	self:CancelRopeHold()
	self:SendRopeHold("finish",hold)
end

function BPWidget_IteractionButtons:CancelRopeHold()
	local hold = self.SdfRopeHold
	self.SdfRopeHold = nil
	if self.SdfRopeProgressTimer then
		UGCTimerUtility.RemoveLuaTimer(self.SdfRopeProgressTimer)
		self.SdfRopeProgressTimer = nil
	end
	if self.ProgressBar_SdfRope then self.ProgressBar_SdfRope:SetPercent(0) end
	if hold then self:SendRopeHold("cancel",hold) end
end

-- 从控件所属玩家的蛋组件读取当前交互状态。
function BPWidget_IteractionButtons:GetInteractionState()
	local controller = self:GetInteractionController()
	local eggComponent = controller and controller.YXEggComponent
	if not UE.IsValid(eggComponent) then return "None" end
	return eggComponent:GetInteractionState()
end

-- 取消长按并清空进度
function BPWidget_IteractionButtons:CancelPickHold()
	self.bHoldingPick = false
	self.HoldElapsed = 0
	if self.ProgressTimer ~= nil then
		UGCTimerUtility.RemoveLuaTimer(self.ProgressTimer)
		self.ProgressTimer = nil
	end

	if self.ProgressBar_Pick then
		self.ProgressBar_Pick:SetPercent(0)
	end
end

-- 移除全部定时器
function BPWidget_IteractionButtons:StopTimers()
	if self.RefreshTimer ~= nil then
		UGCTimerUtility.RemoveLuaTimer(self.RefreshTimer)
		self.RefreshTimer = nil
	end

	self:CancelPickHold()
end

return BPWidget_IteractionButtons