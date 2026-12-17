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
---@field TextBlock_3 UTextBlock
---@field WidgetSwitcher_PickDrop UWidgetSwitcher
--Edit Below--
local BPWidget_IteractionButtons = { bInitDoOnce = false }
-- 交互按钮 UI：控制原始宝物的拾取、放下、鉴定与完成鉴定
--   WidgetSwitcher_PickDrop：index 0 = 偷取(pick)，index 1 = 放下(drop)，index 2 = 鉴定(incubate)，
--                            index 3 = 完成鉴定(finish hatch)，index 4 = 收入展馆(put in)，
--                            index 5 = 展示(display)，index 6 = 拿起(take)
--   抱着宝物站在展台里 → 显示 展示（把宝物摆到展台上）；站在有展品的展台里 → 显示 拿起；
--   鉴定展演中（相机已拉到原始宝物前、宝物还没出） → 不显示按钮；
--   宝物已出现、等玩家收进展馆 → 优先显示收入展馆，抱起成功后归位；
--   附近有自己待领取的原始宝物 → 显示 完成鉴定（点击后开始宝物展演）；
--   持有原始宝物且在自己领地内 → 显示 鉴定；持有原始宝物但在野外区域 → 显示 放下；
--   持有原始宝物且身处大厅区域 → 不显示任何按钮（大厅内不放原始宝物）；
--   未持有且附近有可拾取的原始宝物 → 显示 偷取；都没有 → 折叠
-- 交互状态刷新间隔（秒）
BPWidget_IteractionButtons.RefreshInterval = 0.1
-- 长按进度刷新间隔（秒）
BPWidget_IteractionButtons.ProgressInterval = 0.05
function BPWidget_IteractionButtons:Construct()
	self:LuaInit()
	if self.Button_SdfRope then self.Button_SdfRope:SetVisibility(ESlateVisibility.Collapsed) end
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
	self:BindStrengthTrainingDelegate(nil)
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
	self.Button_Incubate.OnPressed:Add(self.Button_Incubate_OnPressed, self);
	self.Button_Incubate.OnReleased:Add(self.Button_Incubate_OnReleased, self);
	self.Button_FinishAuthenticate.OnClicked:Add(self.Button_FinishAuthenticate_OnClicked, self);
	self.Button_PutIn.OnClicked:Add(self.Button_PutIn_OnClicked, self);
	self.Button_Display.OnClicked:Add(self.Button_Display_OnClicked, self);
	self.Button_Take.OnClicked:Add(self.Button_Take_OnClicked, self);
	self.Button_StopRunning.OnClicked:Add(self.Button_StopRunning_OnClicked, self);
	-- [Editor Generated Lua] BindingEvent End;
	self:CancelOriginalEggHold()
	self:RefreshState()
	-- Construct 启动刷新，控件重新显示时也会恢复刷新。
end
function BPWidget_IteractionButtons:Button_Steal_OnPressed()
	self:StartOriginalEggHold("Pick", "EggPickUp")
end
function BPWidget_IteractionButtons:Button_Steal_OnReleased()
	if self.HoldState == "Pick" then self:CancelOriginalEggHold() end
end
function BPWidget_IteractionButtons:Button_Drop_OnClicked()
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_DropOriginalEgg")
end
function BPWidget_IteractionButtons:Button_Incubate_OnPressed()
	self:StartOriginalEggHold("Incubate", "EggPutDown")
end
function BPWidget_IteractionButtons:Button_Incubate_OnReleased()
	if self.HoldState == "Incubate" then self:CancelOriginalEggHold() end
end
-- 「完成鉴定」按钮：先把相机拉到原始宝物的 +Y 前方做展演，再请求服务端把原始宝物兑现成宝物
function BPWidget_IteractionButtons:Button_FinishAuthenticate_OnClicked()
	local controller = self:GetInteractionController()
	local originalEggComponent = controller and controller.YXEggComponent
	if UE.IsValid(originalEggComponent) then
		originalEggComponent:StartHatchShowcase()
	end
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_FinishHatchOriginalEgg")
end
-- 「收入展馆」按钮：把展演相机归位，并把宝物抱起来
function BPWidget_IteractionButtons:Button_PutIn_OnClicked()
	local controller = self:GetInteractionController()
	local originalEggComponent = controller and controller.YXEggComponent
	if UE.IsValid(originalEggComponent) then
		originalEggComponent:StopHatchShowcase()
	end
end
-- 「展示」按钮：把手里的宝物摆到脚下的展台上
function BPWidget_IteractionButtons:Button_Display_OnClicked()
	ugcprint("[BPWidget_IteractionButtons] 点击展示按钮")
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_DisplayTreasure")
end
-- 「拿起」按钮：把脚下展台上的宝物抱起来
function BPWidget_IteractionButtons:Button_Take_OnClicked()
	ugcprint("[BPWidget_IteractionButtons] 点击拿起按钮")
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_TakeFromTable")
end
-- 复用训练交互位，按当前模式发送对应请求。
function BPWidget_IteractionButtons:Button_StopRunning_OnClicked()
	local Mode, Controller, Pawn = self:GetTrainingButtonMode()
	if Mode == "bar_stopping" then return end
	if Mode == "bar_active" then
		local Component = Pawn.YXDumbbellTrainingComponent
		if not UE.IsValid(Component) then return end
		local Serial = Component:BeginPutDown()
		if not Serial then return end
		self.Button_StopRunning:SetVisibility(ESlateVisibility.Collapsed)
		if UGCGameSystem.IsServer() then
			Pawn:RPC_PutDownTrainingBar(Serial)
		else
			UnrealNetwork.CallUnrealRPC(Controller, Pawn, "RPC_PutDownTrainingBar", Serial)
		end
		return
	end
	if Mode == "bar_ready" then
		if UGCGameSystem.IsServer() then
			Pawn:RPC_PickupTrainingBar()
		else
			UnrealNetwork.CallUnrealRPC(Controller, Pawn, "RPC_PickupTrainingBar")
		end
		return
	end
	if Mode == "strength_ready" or Mode == "strength_active" then
		local bStart = Mode == "strength_ready"
		if UGCGameSystem.IsServer() then
			Controller:RPC_SetStrengthTraining(bStart)
		else
			UnrealNetwork.CallUnrealRPC(Controller, Controller, "RPC_SetStrengthTraining", bStart)
		end
		return
	end
	if Mode ~= "running" then return end
	local GameState = UGCGameSystem.GetGameState()
	if GameState == nil or GameState.YX_RPCComponent == nil then
		return
	end
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_StopRunning")
end
-- [Editor Generated Lua] function define End;
function BPWidget_IteractionButtons.NotifyOriginalEggHold(Key)
	if UGCGameSystem.IsServer() then return end
	local GameState = UGCGameSystem.GetGameState()
	if not UE.IsValid(GameState) then return end
	local Net = GameState.YX_RPCComponent
	if UE.IsValid(Net) then
		Net:SendToServerUnreliable("C2S_OriginalEggHoldAnim", Key, UGCGameSystem.GetLocalPlayerKey())
	end
end

function BPWidget_IteractionButtons:GetHoldOriginalEgg(State)
	if UGCGameSystem.IsServer() then return end
	local PC = self:GetInteractionController()
	local OriginalEggs = PC and PC.YXEggComponent
	if not UE.IsValid(OriginalEggs) then return end
	if State == "Pick" then return OriginalEggs:FindNearestFreeOriginalEgg() end
	if State == "Incubate" then return OriginalEggs:FindMyHeldOriginalEgg() end
end

function BPWidget_IteractionButtons:StartOriginalEggHold(State, Key)
	if UGCGameSystem.IsServer() then return end
	if self.HoldState or self:GetInteractionState() ~= State then return end
	local Pawn = UGCGameSystem.GetLocalPlayerPawn()
	if not UE.IsValid(Pawn) or Pawn.OriginalEggHoldRequest then return end
	local OriginalEgg = self:GetHoldOriginalEgg(State)
	if not UE.IsValid(OriginalEgg) then return end
	local Duration = Pawn:StartOriginalEggHoldAnim(Key, OriginalEgg)
	if not Duration then return end
	self.HoldState = State
	self.HoldPawn = Pawn
	self.HoldOriginalEgg = OriginalEgg
	BPWidget_IteractionButtons.NotifyOriginalEggHold(Key)
	local StartTime = UGCGameSystem.GetTimeSeconds(self)
	self.ProgressBar_Pick:SetPercent(0)
	self.ProgressBar_Pick:SetVisibility(ESlateVisibility.HitTestInvisible)
	-- 进度刷新间隔不参与完成时间的计算。
	self.ProgressTimer = UGCTimerUtility.CreateLuaTimer(self.ProgressInterval, function()
		local Elapsed = UGCGameSystem.GetTimeSeconds(self) - StartTime
		self.ProgressBar_Pick:SetPercent(math.min(Elapsed / Duration, 1))
	end, true)
	self.HoldTimer = UGCTimerUtility.CreateLuaTimer(Duration, function()
		self.HoldTimer = nil
		local GameState = UGCGameSystem.GetGameState()
		if not self:IsOriginalEggHoldValid(self:GetInteractionState()) or not UE.IsValid(GameState)
			or not UE.IsValid(GameState.YX_RPCComponent) then
			self:CancelOriginalEggHold()
			return
		end
		local Net = GameState.YX_RPCComponent
		local KeepPose = State == "Incubate" or (Pawn.HandOriginalEgg and Pawn.HandOriginalEgg.OriginalEgg == OriginalEgg)
		self:EndOriginalEggHold(KeepPose)
		Net:RequestOriginalEggHoldAction(Pawn, State)
	end, false)
end

function BPWidget_IteractionButtons:IsOriginalEggHoldValid(State)
	if UGCGameSystem.IsServer() then return false end
	return self.HoldState == State and UE.IsValid(self.HoldPawn)
		and UE.IsValid(self.HoldOriginalEgg) and self:GetHoldOriginalEgg(State) == self.HoldOriginalEgg
		and self.HoldPawn == UGCGameSystem.GetLocalPlayerPawn() and self.HoldPawn.OriginalEggHoldAnim ~= nil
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
-- 仅供本控件使用。训练点和哑铃复用现有的交互按钮位。
function BPWidget_IteractionButtons:GetTrainingButtonMode()
	local Controller = self:GetInteractionController()
	if not UE.IsValid(Controller) then return end
	local State = UGCGameSystem.GetPlayerStateByPlayerController(Controller)
	if not UE.IsValid(State) then return end

	local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(Controller)
	local Dumbbell = UE.IsValid(Pawn) and Pawn.YXDumbbellTrainingComponent or nil
	local Mode = UE.IsValid(Dumbbell) and Dumbbell:GetInteractionMode() or nil
	if Mode then return Mode, Controller, Pawn, State.StrengthTrainingChangedDelegate end
	if State.bRunningMachine then
		Mode = "running"
	elseif State.StrengthTrainingState == "active" then
		Mode = "strength_active"
	elseif State.StrengthTrainingState == "ready" and type(State.PlayerStrength) == "string" and State.PlayerStrength ~= "" then
		Mode = "strength_ready"
	end
	return Mode, Controller, Pawn, State.StrengthTrainingChangedDelegate
end
-- 仅本控件使用。轮询时也检查委托是否晚到或已随 PlayerState 更换。
function BPWidget_IteractionButtons:BindStrengthTrainingDelegate(Delegate)
	local Previous = self.StrengthTrainingDelegate
	if Previous == Delegate then return end
	if Previous then Previous:Remove(self.RefreshState, self) end
	self.StrengthTrainingDelegate = Delegate
	if Delegate then Delegate:Add(self.RefreshState, self) end
end
-- 按当前交互状态刷新显示与切换项
function BPWidget_IteractionButtons:RefreshState()
	if UGCGameSystem.IsServer() then return end
	local State = self:GetInteractionState()
	local bShowcase = State == "PutIn" or State == "ShowcasePending"
	local TrainingMode, _, _, TrainingDelegate = self:GetTrainingButtonMode()
	if self.Button_StopRunning then
		local Visibility = not bShowcase and TrainingMode and ESlateVisibility.Visible or ESlateVisibility.Collapsed
		if TrainingMode == "bar_stopping" then Visibility = ESlateVisibility.Collapsed end
		self.Button_StopRunning:SetVisibility(Visibility)
		if UE.IsValid(self.TextBlock_3) and self.LastTrainingMode ~= TrainingMode then
			local Label = ({ bar_ready = "捡起", bar_active = "放下", strength_ready = "训练" })[TrainingMode] or "离开"
			self.TextBlock_3:SetText(Label)
			self.LastTrainingMode = TrainingMode
		end
	end
	self:BindStrengthTrainingDelegate(TrainingDelegate)
	if not bShowcase and (TrainingMode == "running" or TrainingMode == "strength_active"
		or TrainingMode == "bar_active" or TrainingMode == "bar_stopping") then
		if self.HoldState then self:CancelOriginalEggHold() end
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.Collapsed)
		return
	end
	if self.HoldState and not self:IsOriginalEggHoldValid(State) then
		self:CancelOriginalEggHold()
	end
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
	end
end
-- 从控件所属玩家的原始宝物组件读取当前交互状态。
function BPWidget_IteractionButtons:GetInteractionState()
	local controller = self:GetInteractionController()
	local originalEggComponent = controller and controller.YXEggComponent
	if not UE.IsValid(originalEggComponent) then return "None" end
	return originalEggComponent:GetInteractionState()
end
function BPWidget_IteractionButtons:CancelOriginalEggHold()
	self:EndOriginalEggHold(false)
end

-- 偷取和鉴定待确认时只结束读条，保留最后一帧和手中的模型。
function BPWidget_IteractionButtons:EndOriginalEggHold(KeepPose)
	if self.HoldState then BPWidget_IteractionButtons.NotifyOriginalEggHold("Stop") end
	self.HoldState = nil
	self.HoldOriginalEgg = nil
	if self.HoldTimer then
		UGCTimerUtility.RemoveLuaTimer(self.HoldTimer)
		self.HoldTimer = nil
	end
	if self.ProgressTimer ~= nil then
		UGCTimerUtility.RemoveLuaTimer(self.ProgressTimer)
		self.ProgressTimer = nil
	end
	if self.ProgressBar_Pick then
		self.ProgressBar_Pick:SetVisibility(ESlateVisibility.Collapsed)
		self.ProgressBar_Pick:SetPercent(0)
	end
	if not KeepPose and UE.IsValid(self.HoldPawn) then self.HoldPawn:StopOriginalEggHoldAnim() end
	self.HoldPawn = nil
end
-- 移除全部定时器
function BPWidget_IteractionButtons:StopTimers()
	if self.RefreshTimer ~= nil then
		UGCTimerUtility.RemoveLuaTimer(self.RefreshTimer)
		self.RefreshTimer = nil
	end
	self:CancelOriginalEggHold()
end
return BPWidget_IteractionButtons
