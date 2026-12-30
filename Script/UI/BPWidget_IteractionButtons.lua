---@class BPWidget_IteractionButtons_C:UUserWidget
---@field Button_Display UButton
---@field Button_Drop UButton
---@field Button_FinishAuthenticate UButton
---@field Button_Incubate UButton
---@field Button_Mutate UButton
---@field Button_PutIn UButton
---@field Button_CollectCoffin UButton
---@field Button_RecoverTrap UButton
---@field Button_SdfRope UButton
---@field Button_Steal UButton
---@field Button_StopRunning UButton
---@field Button_StowDumbbell UButton
---@field Button_Take UButton
---@field Button_TakeBack UButton
---@field CanvasPanel_TakeBack UCanvasPanel
---@field ProgressBar_Pick UProgressBar
---@field Text_SdfRope UTextBlock
---@field TextBlock_3 UTextBlock
---@field WidgetSwitcher_PickDrop UWidgetSwitcher
--Edit Below--
local BPWidget_IteractionButtons = { bInitDoOnce = false }
-- 交互按钮 UI：控制原始宝物的拾取、放下、鉴定与完成鉴定
--   WidgetSwitcher_PickDrop：index 0 = 偷取(pick)，index 1 = 放下(drop)，index 2 = 鉴定(incubate)，
--                            index 3 = 完成鉴定(finish hatch)，index 4 = 收入背包(put in)，
--                            index 5 = 展示(display)，index 6 = 拿起(take)，index 7 = 变异
--   抱着宝物站在展台里 → 显示 展示（把宝物摆到展台上）；站在有展品的展台里 → 显示 拿起；
--   鉴定展演中（相机已拉到原始宝物前、宝物还没出） → 不显示按钮；
--   宝物已出现、等玩家收进背包 → 优先显示收入背包，收好后归位；
--   附近有自己待领取的原始宝物 → 显示 完成鉴定（点击后开始宝物展演）；
--   从背包抱出的原始宝物在自己领地内 → 显示 鉴定；野外拾取且不在大厅 → 显示 放下；
--   背包手持物在领地外不可放下，野外手持物进入大厅自动入包；
--   未持有且附近有可拾取的原始宝物 → 显示 偷取；都没有 → 折叠
-- 交互状态刷新间隔（秒）
BPWidget_IteractionButtons.RefreshInterval = 0.1
-- 长按进度刷新间隔（秒）
BPWidget_IteractionButtons.ProgressInterval = 0.05
--- 初始化交互按钮。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Construct()
	if UGCGameSystem.IsServer() then return end
	self:LuaInit()
	local PC = self:GetInteractionController()
	if UE.IsValid(PC) then
		self.HeldBagTreasureChanged = PC:GetHeldBagTreasureChanged()
		self.HeldBagTreasureChanged:Add(self.RefreshTakeBack, self)
	end
	local PutInText = UGCWidgetUtility.GetSubWidget(self, "TextBlock_5")
	if UE.IsValid(PutInText) then PutInText:SetText("收入背包") end
	self.Button_StowDumbbell.OnClicked:Add(self.OnStowDumbbell, self)
	self.Button_CollectCoffin.OnClicked:Add(self.OnCollectCoffin, self)
	self.Button_RecoverTrap.OnClicked:Add(self.OnRecoverTrap, self)
	self.Button_Mutate.OnClicked:Add(self.OnMutate, self)
	if self.Button_SdfRope then self.Button_SdfRope:SetVisibility(ESlateVisibility.Collapsed) end
	self:RefreshState()
	if UE.IsValid(PC) then
		self.CoffinBatchChanged = PC:GetCoffinBatchChanged()
		self.CoffinBatchChanged:Add(self.RefreshState, self)
		self.TrapHoldChanged = PC:GetTrapHoldChanged()
		self.TrapHoldChanged:Add(self.RefreshState, self)
	end
	if not self.RefreshTimer then
		self.RefreshTimer = UGCTimerUtility.CreateLuaTimer(self.RefreshInterval,function()
			self:RefreshState()
		end,true,nil,nil,false,false)
	end
end
-- function BPWidget_IteractionButtons:Tick(MyGeometry, InDeltaTime)
-- end
--- 解除交互绑定并清理定时器。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Destruct()
	if UGCGameSystem.IsServer() then return end
	if self.TrapHoldChanged then
		self.TrapHoldChanged:Remove(self.RefreshState, self)
		self.TrapHoldChanged = nil
	end
	if self.HeldBagTreasureChanged then
		self.HeldBagTreasureChanged:Remove(self.RefreshTakeBack, self)
		self.HeldBagTreasureChanged = nil
	end
	self.Button_StowDumbbell.OnClicked:Remove(self.OnStowDumbbell, self)
	self.Button_CollectCoffin.OnClicked:Remove(self.OnCollectCoffin, self)
	if self.CoffinBatchChanged then
		self.CoffinBatchChanged:Remove(self.RefreshState, self)
		self.CoffinBatchChanged = nil
	end
	self.Button_RecoverTrap.OnClicked:Remove(self.OnRecoverTrap, self)
	self.Button_Mutate.OnClicked:Remove(self.OnMutate, self)
	self:BindStrengthTrainingDelegate(nil)
	self:StopTimers()
end
-- [Editor Generated Lua] function define Begin:
--- 绑定交互按钮事件。
--- 执行端：仅客户端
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
	self.Button_TakeBack.OnClicked:Add(self.Button_TakeBack_OnClicked, self);
	-- [Editor Generated Lua] BindingEvent End;
	self:CancelOriginalTreasureHold()
	self:RefreshState()
	-- Construct 启动刷新，控件重新显示时也会恢复刷新。
end
--- 按下偷取按钮开始长按。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Button_Steal_OnPressed()
	if UGCGameSystem.IsServer() then return end
	local State, Target = self:GetInteractionState()
	if State == "CollectDrop" then
		local PC = self:GetInteractionController()
		if UE.IsValid(PC) and UE.IsValid(Target) then
			UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_InteractCoffin", Target, false)
		end
		return
	end
	self:StartOriginalTreasureHold("Pick", "OriginalTreasurePickUp")
end
--- 松开偷取按钮结束长按。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Button_Steal_OnReleased()
	if self.HoldState == "Pick" then self:CancelOriginalTreasureHold() end
end
--- 点击放下手持宝物。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Button_Drop_OnClicked()
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_DropOriginalTreasure")
end
--- 按下鉴定按钮开始长按。
function BPWidget_IteractionButtons:Button_Incubate_OnPressed()
	self:StartOriginalTreasureHold("Incubate", "OriginalTreasurePutDown")
end
--- 松开鉴定按钮结束长按。
function BPWidget_IteractionButtons:Button_Incubate_OnReleased()
	if self.HoldState == "Incubate" then self:CancelOriginalTreasureHold() end
end
-- 「完成鉴定」按钮：先把相机拉到原始宝物的 +Y 前方做展演，再请求服务端把原始宝物兑现成宝物
--- 请求完成鉴定。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Button_FinishAuthenticate_OnClicked()
	if UGCGameSystem.IsServer() then return end
	local controller = self:GetInteractionController()
	local State, Target = self:GetInteractionState()
	if State == "OpenCoffin" and UE.IsValid(controller) and UE.IsValid(Target) then
		UnrealNetwork.CallUnrealRPC(controller, controller, "C2S_InteractCoffin", Target, true)
		return
	end
	if State ~= "FinishHatch" then return end
	local originalTreasureComponent = controller and controller.YXOriginalTreasureComponent
	if UE.IsValid(originalTreasureComponent) then
		originalTreasureComponent:StartHatchShowcase()
	end
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_FinishHatchOriginalTreasure")
end
-- 「收入背包」按钮：结束展演，宝物留在背包，玩家手动选择抱起
--- 请求将宝物放入背包。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Button_PutIn_OnClicked()
	if UGCGameSystem.IsServer() then return end
	local controller = self:GetInteractionController()
	local originalTreasureComponent = controller and controller.YXOriginalTreasureComponent
	if UE.IsValid(originalTreasureComponent) then
		originalTreasureComponent:StopHatchShowcase()
	end
end
-- 「展示」按钮：把手里的宝物摆到脚下的展台上
--- 请求将成品摆上展台。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Button_Display_OnClicked()
	ugcprint("[BPWidget_IteractionButtons] 点击展示按钮")
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_DisplayTreasure")
end
-- 「拿起」按钮：把脚下展台上的宝物抱起来
--- 请求取下展台上的宝物。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Button_Take_OnClicked()
	ugcprint("[BPWidget_IteractionButtons] 点击拿起按钮")
	local GameState = UGCGameSystem.GetGameState()
	GameState.YX_RPCComponent:SendToServerWithKey("C2S_TakeFromTable")
end
-- 跑步机与原力量训练点共用离开按钮。举铃有独立的收起入口。
--- 请求停止跑步训练。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Button_StopRunning_OnClicked()
	local Mode, Controller = self:GetTrainingButtonMode()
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
--- 请求将手持物品收回背包。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:Button_TakeBack_OnClicked()
	if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
	local Serial = self:GetHeldMutationSerial()
	if Serial then
		local Controller = self:GetInteractionController()
		if UE.IsValid(Controller) then UnrealNetwork.CallUnrealRPC(Controller, Controller, "C2S_StowMutationStone", Serial) end
		return
	end
	local PC, Slot, Item, bOriginal = self:GetTakeBackItem()
	if not Item then return end
	if self.HoldState then self:CancelOriginalTreasureHold() end
	if bOriginal then
		UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CarryOriginalTreasure", Slot, Item.TypeID, Item.Scale, true)
	else
		UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CarryTreasure", Slot, Item.TypeID, Item.Scale, Item.Variant, true, Item.MutationMask or 0)
	end
end

-- [Editor Generated Lua] function define End;

-- 野外直接拾取的原始宝物没有背包格子，不显示收回。
--- 读取可收回的手持宝物。
--- 执行端：仅客户端
---@return UGCPlayerController_C|nil 所属控制器
---@return number|nil 背包槽位
---@return table|nil 宝物条目
---@return boolean|nil 是否为原始宝物
function BPWidget_IteractionButtons:GetTakeBackItem()
	if UGCGameSystem.IsServer() then return end
	local PC = self:GetInteractionController()
	if not UE.IsValid(PC) or PC:IsTrapped() then return end
	local Slot = PC.HeldOriginalTreasureSlot or 0
	if Slot > 0 then
		return PC, Slot, PC.OriginalTreasureBag and PC.OriginalTreasureBag[Slot], true
	end
	local Item = PC.HeldBagTreasure
	if Item and (Item.Slot or 0) > 0 then return PC, Item.Slot, Item, false end
end

-- 独立于交互切换器，可与「鉴定」或「展示」同时出现。
--- 更新收回按钮。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:RefreshTakeBack()
	if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
	local _, _, Item = self:GetTakeBackItem()
	local V = ESlateVisibility
	self.CanvasPanel_TakeBack:SetVisibility((Item or self:GetHeldMutationSerial()) and V.SelfHitTestInvisible or V.Collapsed)
end

--- 获取当前手持变异石序号。
--- 执行端：仅客户端
---@return number|nil 有效的手持序号
function BPWidget_IteractionButtons:GetHeldMutationSerial()
	if UGCGameSystem.IsServer() then return end
	local Pawn = UGCGameSystem.GetLocalPlayerPawn()
	if UE.IsValid(Pawn) and (Pawn.HeldMutationSerial or 0) > 0 then return Pawn.HeldMutationSerial end
end

--- 提交变异请求。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:OnMutate()
	if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
	local PC = self:GetInteractionController()
	local State, Target, Serial = self:GetInteractionState()
	if not UE.IsValid(PC) or State ~= "Mutate" or not UE.IsValid(Target)
		or Target ~= self.MutationTarget or Serial ~= self.MutationSerial then return end
	self.MutationTarget, self.MutationSerial = nil, nil
	UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_ConfirmMutation", Serial, Target)
end

--- 收回手持哑铃。
function BPWidget_IteractionButtons:OnStowDumbbell()
	local _, Controller, Pawn, _, BarMode = self:GetTrainingButtonMode()
	if BarMode ~= "bar_active" then return end
	if Pawn.YXDumbbellTrainingComponent:RequestStow(Controller) then
		self.Button_StowDumbbell:SetVisibility(ESlateVisibility.Collapsed)
	end
end

--- 通知原始宝物长按状态变化。
--- 执行端：仅客户端
---@param Key string 原始宝物交互动画键
function BPWidget_IteractionButtons.NotifyOriginalTreasureHold(Key)
	if UGCGameSystem.IsServer() then return end
	local GameState = UGCGameSystem.GetGameState()
	if not UE.IsValid(GameState) then return end
	local Net = GameState.YX_RPCComponent
	if UE.IsValid(Net) then
		Net:SendToServerUnreliable("C2S_OriginalTreasureHoldAnim", Key, UGCGameSystem.GetLocalPlayerKey())
	end
end

--- 按交互状态查找长按目标。
--- 执行端：仅客户端
---@param State string 原始宝物交互状态
---@return BP_OriginalTreasure_Base_C|nil 对应的原始宝物
function BPWidget_IteractionButtons:GetHoldOriginalTreasure(State)
	if UGCGameSystem.IsServer() then return end
	local PC = self:GetInteractionController()
	local OriginalTreasures = PC and PC.YXOriginalTreasureComponent
	if not UE.IsValid(OriginalTreasures) then return end
	if State == "Pick" then return OriginalTreasures:FindNearestFreeOriginalTreasure() end
	if State == "Incubate" then return OriginalTreasures:FindMyHeldOriginalTreasure() end
end

--- 启动原始宝物长按操作。
--- 执行端：仅客户端
---@param State string 原始宝物交互状态
---@param Key string 原始宝物交互动画键
function BPWidget_IteractionButtons:StartOriginalTreasureHold(State, Key)
	if UGCGameSystem.IsServer() then return end
	if self.HoldState or self:GetInteractionState() ~= State then return end
	local Pawn = UGCGameSystem.GetLocalPlayerPawn()
	if not UE.IsValid(Pawn) or Pawn.OriginalTreasureHoldRequest then return end
	local OriginalTreasure = self:GetHoldOriginalTreasure(State)
	if not UE.IsValid(OriginalTreasure) then return end
	local Duration = Pawn:StartOriginalTreasureHoldAnim(Key, OriginalTreasure)
	if not Duration then return end
	self.HoldState = State
	self.HoldPawn = Pawn
	self.HoldOriginalTreasure = OriginalTreasure
	BPWidget_IteractionButtons.NotifyOriginalTreasureHold(Key)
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
		if not self:IsOriginalTreasureHoldValid(self:GetInteractionState()) or not UE.IsValid(GameState)
			or not UE.IsValid(GameState.YX_RPCComponent) then
			self:CancelOriginalTreasureHold()
			return
		end
		local Net = GameState.YX_RPCComponent
		local KeepPose = State == "Incubate" or (Pawn.HandOriginalTreasure and Pawn.HandOriginalTreasure.OriginalTreasure == OriginalTreasure)
		self:EndOriginalTreasureHold(KeepPose)
		Net:RequestOriginalTreasureHoldAction(Pawn, State)
	end, false)
end

--- 判断长按状态和目标是否仍然有效。
--- 执行端：仅客户端
---@param State string 原始宝物交互状态
---@return boolean 长按状态和目标是否仍然有效
function BPWidget_IteractionButtons:IsOriginalTreasureHoldValid(State)
	if UGCGameSystem.IsServer() then return false end
	return self.HoldState == State and UE.IsValid(self.HoldPawn)
		and UE.IsValid(self.HoldOriginalTreasure) and self:GetHoldOriginalTreasure(State) == self.HoldOriginalTreasure
		and self.HoldPawn == UGCGameSystem.GetLocalPlayerPawn() and self.HoldPawn.OriginalTreasureHoldAnim ~= nil
end

-- 仅供本控件使用。从控件上下文获取玩家，客户端控件可回退到本地玩家。
--- 获取交互控制器。
---@return UGCPlayerController_C|nil 当前控制器
function BPWidget_IteractionButtons:GetInteractionController()
	local controller = self:GetOwningPlayer()
	if UE.IsValid(controller) then return controller end
	if not UGCGameSystem.IsServer() then
		controller = UGCGameSystem.GetLocalPlayerController()
		if UE.IsValid(controller) then return controller end
	end
end
-- 仅供本控件使用。跑步和举铃独立返回，收尾时仍可离开跑步机。
--- 确定训练按钮的显示模式。
---@return string|nil 训练模式
---@return UGCPlayerController_C|nil 所属控制器
---@return UGCPlayerPawn_C|nil 当前角色
---@return table|nil 力量训练状态委托
---@return string|nil 哑铃快捷栏模式
function BPWidget_IteractionButtons:GetTrainingButtonMode()
	local Controller = self:GetInteractionController()
	if not UE.IsValid(Controller) then return end
	local State = UGCGameSystem.GetPlayerStateByPlayerController(Controller)
	if not UE.IsValid(State) then return end

	local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(Controller)
	local Dumbbell = UE.IsValid(Pawn) and Pawn.YXDumbbellTrainingComponent or nil
	local BarMode = UE.IsValid(Dumbbell) and Dumbbell:GetInteractionMode() or nil
	local Mode
	if State.bRunningMachine then
		Mode = "running"
	elseif BarMode then
		return nil, Controller, Pawn, State.StrengthTrainingChangedDelegate, BarMode
	elseif State.StrengthTrainingState == "active" then
		Mode = "strength_active"
	elseif State.StrengthTrainingState == "ready" and type(State.PlayerStrength) == "string" and State.PlayerStrength ~= "" then
		Mode = "strength_ready"
	end
	return Mode, Controller, Pawn, State.StrengthTrainingChangedDelegate, BarMode
end
-- 仅本控件使用。轮询时也检查委托是否晚到或已随 PlayerState 更换。
--- 绑定力量训练状态通知。
---@param Delegate table|nil 力量训练状态变更委托
function BPWidget_IteractionButtons:BindStrengthTrainingDelegate(Delegate)
	local Previous = self.StrengthTrainingDelegate
	if Previous == Delegate then return end
	if Previous then Previous:Remove(self.RefreshState, self) end
	self.StrengthTrainingDelegate = Delegate
	if Delegate then Delegate:Add(self.RefreshState, self) end
end
-- 按当前交互状态刷新显示与切换项
--- 处理陷阱回收操作。
function BPWidget_IteractionButtons:OnCollectCoffin()
	if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
	local PC = self:GetInteractionController()
	if UE.IsValid(PC) and (self.CollectBatch or 0) > 0 and PC.CoffinCollectBatch == self.CollectBatch then
		UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CollectCoffin", self.CollectBatch)
	end
end

function BPWidget_IteractionButtons:OnRecoverTrap()
    if UGCGameSystem.IsServer() then return end
    local pc = self:GetInteractionController()
    if not UE.IsValid(pc) or not UE.IsValid(pc.YXTrapComponent) then return end
    local trap = pc.YXTrapComponent:NearestTrap()
    if not UE.IsValid(trap) then return end
    self.Button_RecoverTrap:SetVisibility(ESlateVisibility.Collapsed)
    self.TrapRequestAfter = UGCGameSystem.GetTimeSeconds(self) + 0.65
    UnrealNetwork.CallUnrealRPC(pc,pc,"RPC_RecoverTrap",trap)
end

--- 按交互状态刷新按钮。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:RefreshState()
	if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
	self:RefreshTakeBack()
	local State, Target, Serial = self:GetInteractionState()
	self.MutationTarget, self.MutationSerial = Target, Serial
	if self.LastInteractionLabel ~= State then
		local Pick = UGCWidgetUtility.GetSubWidget(self, "TextBlock_0")
		local Finish = UGCWidgetUtility.GetSubWidget(self, "TextBlock_4")
		if UE.IsValid(Pick) then Pick:SetText(State == "CollectDrop" and "拾取" or "偷取") end
		if UE.IsValid(Finish) then Finish:SetText(State == "OpenCoffin" and "开启" or "完成鉴定") end
		self.LastInteractionLabel = State
	end
	local bShowcase = State == "PutIn" or State == "ShowcasePending"
	local TrainingMode, _, _, TrainingDelegate, BarMode = self:GetTrainingButtonMode()
	local pc = self:GetInteractionController()
	local traps = UE.IsValid(pc) and pc.YXTrapComponent
	self.CollectBatch = UE.IsValid(pc) and pc.CoffinCollectBatch or 0
	self.Button_CollectCoffin:SetVisibility(not bShowcase and self.CollectBatch > 0
		and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
	local bCanRecover = not bShowcase and not BarMode and not TrainingMode and UE.IsValid(traps)
		and UGCGameSystem.GetTimeSeconds(self) >= (self.TrapRequestAfter or 0)
		and UE.IsValid(traps:NearestTrap())
	self.Button_RecoverTrap:SetVisibility(bCanRecover and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
	self.Button_StowDumbbell:SetVisibility(not bShowcase and BarMode == "bar_active" and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
	if self.Button_StopRunning then
		local Visibility = not bShowcase and TrainingMode and ESlateVisibility.Visible or ESlateVisibility.Collapsed
		self.Button_StopRunning:SetVisibility(Visibility)
		if UE.IsValid(self.TextBlock_3) and self.LastTrainingMode ~= TrainingMode then
			local Label = TrainingMode == "strength_ready" and "训练" or "离开"
			self.TextBlock_3:SetText(Label)
			self.LastTrainingMode = TrainingMode
		end
	end
	self:BindStrengthTrainingDelegate(TrainingDelegate)
	if not bShowcase and (TrainingMode == "running" or TrainingMode == "strength_active"
		or BarMode) then
		if self.HoldState then self:CancelOriginalTreasureHold() end
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.Collapsed)
		return
	end
	if self.HoldState and not self:IsOriginalTreasureHoldValid(State) then
		self:CancelOriginalTreasureHold()
	end
	if State == "Mutate" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(7)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "Display" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(5)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "TakeFromTable" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(6)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "PutIn" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(4)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "FinishHatch" or State == "OpenCoffin" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(3)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "Incubate" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(2)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "Drop" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(1)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	elseif State == "Pick" or State == "CollectDrop" then
		self.WidgetSwitcher_PickDrop:SetActiveWidgetIndex(0)
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
	else
		self.WidgetSwitcher_PickDrop:SetVisibility(ESlateVisibility.Collapsed)
	end
end
-- 从控件所属玩家的原始宝物组件读取当前交互状态。
--- 查询当前可执行的交互。
---@return string 交互状态，无交互时为 None
---@return AActor|nil 交互目标
---@return number|nil 手持操作序号
function BPWidget_IteractionButtons:GetInteractionState()
	local controller = self:GetInteractionController()
	local originalTreasureComponent = controller and controller.YXOriginalTreasureComponent
	if not UE.IsValid(originalTreasureComponent) then return "None" end
	local State, Target, Serial = originalTreasureComponent:GetInteractionState()
	if controller:IsTrapped() and (State == "Pick" or State == "Drop" or State == "Incubate"
		or State == "TakeFromTable" or State == "Display" or State == "CollectDrop" or State == "OpenCoffin") then
		return "None"
	end
	return State, Target, Serial
end
--- 取消原始宝物长按操作。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:CancelOriginalTreasureHold()
	self:EndOriginalTreasureHold(false)
end

-- 偷取和鉴定待确认时只结束读条，保留最后一帧和手中的模型。
--- 结束长按并处理角色姿势。
--- 执行端：仅客户端
---@param KeepPose boolean|nil 是否保留当前姿势
function BPWidget_IteractionButtons:EndOriginalTreasureHold(KeepPose)
	if self.HoldState then BPWidget_IteractionButtons.NotifyOriginalTreasureHold("Stop") end
	self.HoldState = nil
	self.HoldOriginalTreasure = nil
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
	if not KeepPose and UE.IsValid(self.HoldPawn) then self.HoldPawn:StopOriginalTreasureHoldAnim() end
	self.HoldPawn = nil
end
-- 移除全部定时器
--- 停止交互定时器。
--- 执行端：仅客户端
function BPWidget_IteractionButtons:StopTimers()
	if self.RefreshTimer ~= nil then
		UGCTimerUtility.RemoveLuaTimer(self.RefreshTimer)
		self.RefreshTimer = nil
	end
	self:CancelOriginalTreasureHold()
end
return BPWidget_IteractionButtons
