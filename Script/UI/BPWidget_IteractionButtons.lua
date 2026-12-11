---@class BPWidget_IteractionButtons_C:UUserWidget
---@field Button_Display UButton
---@field Button_Drop UButton
---@field Button_FinishAuthenticate UButton
---@field Button_Incubate UButton
---@field Button_PutIn UButton
---@field Button_SdfRope UButton
---@field Button_Steal UButton
---@field Button_StopRunning UButton
---@field Button_Take UButton
---@field ProgressBar_Pick UProgressBar
---@field Text_SdfRope UTextBlock
---@field WidgetSwitcher_PickDrop UWidgetSwitcher
--Edit Below--
local BPWidget_IteractionButtons = { bInitDoOnce = false }
local Rope = UGCGameSystem.UGCRequire("Script.Common.SdfRope")
-- 交互按钮 UI：控制蛋的拾取、放下、孵化与完成鉴定
--   WidgetSwitcher_PickDrop：index 0 = 偷取(pick)，index 1 = 放下(drop)，index 2 = 孵化(incubate)，
--                            index 3 = 完成鉴定(finish hatch)，index 4 = 收入展馆(put in)，
--                            index 5 = 展示(display)，index 6 = 拿起(take)
--   抱着产物站在展台里 → 显示 展示（把产物摆到展台上）；站在有展品的展台里 → 显示 拿起；
--   鉴定展演中（相机已拉到蛋前、产物还没出） → 不显示按钮；
--   产物已出现、等玩家收进展馆 → 显示 收入展馆（点它相机归位并把产物抱起来）；
--   附近有自己孵化完成、等待领取的蛋 → 显示 完成鉴定（优先级最高，点它蛋消失并孵出宠物）；
--   持有蛋且在自己领地内 → 显示 孵化；持有蛋但在野外区域 → 显示 放下；
--   持有蛋且身处大厅区域 → 不显示任何按钮（大厅内不放蛋）；
--   未持有且附近有可拾取的蛋 → 显示 偷取；都没有 → 折叠
--   长按 pick 满 HoldDuration 秒才真正拾取，ProgressBar_Pick 显示长按进度
--   返程绳按钮为点按：点击即请求返程，上升中点击即松手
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
		self.Button_SdfRope.OnPressed:Add(self.OnRopePressed,self)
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
	if self.bSdfRopeBound and self.Button_SdfRope then
		self.Button_SdfRope.OnPressed:Remove(self.OnRopePressed,self)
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
	self.Button_FinishAuthenticate.OnClicked:Add(self.Button_FinishAuthenticate_OnClicked, self);
	self.Button_PutIn.OnClicked:Add(self.Button_PutIn_OnClicked, self);
	self.Button_Display.OnClicked:Add(self.Button_Display_OnClicked, self);
	self.Button_Take.OnClicked:Add(self.Button_Take_OnClicked, self);
	self.Button_StopRunning.OnClicked:Add(self.Button_StopRunning_OnClicked, self);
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
-- 「完成鉴定」按钮：先把相机拉到蛋的 +Y 前方做展演，再请求服务端把蛋兑现成宝物
function BPWidget_IteractionButtons:Button_FinishAuthenticate_OnClicked()
	local controller = self:GetInteractionController()
	local eggComponent = controller and controller.YXEggComponent
	if UE.IsValid(eggComponent) then
		eggComponent:StartHatchShowcase()
	end
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_FinishHatchEgg")
end
-- 「收入展馆」按钮：把展演相机归位，并把产物抱起来
function BPWidget_IteractionButtons:Button_PutIn_OnClicked()
	local controller = self:GetInteractionController()
	local eggComponent = controller and controller.YXEggComponent
	if UE.IsValid(eggComponent) then
		eggComponent:StopHatchShowcase()
	end
end
-- 「展示」按钮：把手里的产物摆到脚下的展台上
function BPWidget_IteractionButtons:Button_Display_OnClicked()
	ugcprint("[BPWidget_IteractionButtons] 点击展示按钮")
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_DisplayTreasure")
end
-- 「拿起」按钮：把脚下展台上的产物抱起来
function BPWidget_IteractionButtons:Button_Take_OnClicked()
	ugcprint("[BPWidget_IteractionButtons] 点击拿起按钮")
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_TakeFromTable")
end
-- 「离开」按钮：请求服务端停止跑步（停止时服务端会解锁移动并把玩家移出 Box）
function BPWidget_IteractionButtons:Button_StopRunning_OnClicked()
	local GameState = UGCGameSystem.GetGameState()
	if GameState == nil or GameState.YX_RPCComponent == nil then
		return
	end
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_StopRunning")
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
-- 仅供本控件使用，判断本机玩家是否正在跑步机上（读 PlayerState 的复制属性）
function BPWidget_IteractionButtons:IsOnRunningMachine()
	local controller = self:GetInteractionController()
	if not UE.IsValid(controller) then
		return false
	end
	local playerState = UGCGameSystem.GetPlayerStateByPlayerController(controller)
	if playerState == nil or not UE.IsValid(playerState) then
		return false
	end
	return playerState.bRunningMachine == true
end
-- 按当前交互状态刷新显示与切换项
function BPWidget_IteractionButtons:RefreshState()
	if self.bSdfRopeBound then
		local controller = self:GetInteractionController()
		local pawn = controller and UGCGameSystem.GetPlayerPawnByPlayerController(controller)
		local bRising = self:IsSdfRopeRising(controller)
		self.SdfRopeTarget = Rope.GetReachable(pawn)
		if bRising ~= self.bSdfRopeRising then
			self.bSdfRopeRising = bRising
			if self.Text_SdfRope then
				self.Text_SdfRope:SetText(bRising and "松手" or "返程")
			end
		end
		self.Button_SdfRope:SetVisibility((bRising or self.SdfRopeTarget) and ESlateVisibility.Visible
			or ESlateVisibility.Collapsed)
	end
	-- 「离开」按钮：只在跑步机上时显示
	if self.Button_StopRunning then
		self.Button_StopRunning:SetVisibility(self:IsOnRunningMachine() and ESlateVisibility.Visible
			or ESlateVisibility.Collapsed)
	end
	local State = self:GetInteractionState()
	if State == "Display" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(5)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "TakeFromTable" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(6)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "PutIn" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(4)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "FinishHatch" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(3)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "Incubate" then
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
-- 仅供本控件使用，向服务端发起点按返程请求。
function BPWidget_IteractionButtons:SendRopeUse(serial)
	local controller = self:GetInteractionController()
	if not controller then return end
	if UGCGameSystem.IsServer() then
		controller:RPC_SdfRopeHold("begin",serial)
	else
		UnrealNetwork.CallUnrealRPC(controller,controller,"RPC_SdfRopeHold","begin",serial)
	end
end
-- 点按返程绳：上升中点击即松手，否则直接请求返程。
function BPWidget_IteractionButtons:OnRopePressed()
	local controller = self:GetInteractionController()
	if not controller then return end
	if self:IsSdfRopeRising(controller) then
		controller:ReleaseSdfRopeRise()
		return
	end
	local actor = self.SdfRopeTarget
	local info = UE.IsValid(actor) and actor.SdfRopeInfo
	if not info then return end
	self:SendRopeUse(info.serial)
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