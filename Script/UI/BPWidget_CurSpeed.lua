---@class BPWidget_CurSpeed_C:UUserWidget
---@field NewAnimation_1 UWidgetAnimation
---@field TextBlock_CurMaxAcceleration UTextBlock
---@field TextBlock_CurSpeed UTextBlock
---@field TextBlock_CurSpeedScale UTextBlock
---@field TextBlock_CurCoins UTextBlock
--Edit Below--
local BPWidget_CurSpeed = { bInitDoOnce = false }
-- 速度倍率的兜底刷新间隔（秒）
-- 属性变化事件不一定都收得到：复活换了 Pawn 后旧委托就失效了，GM 改值也不保证每条都通知到客户端，
-- 低频轮询保证文字始终跟着真实数值
local SpeedDisplay = {
    HudRefreshInterval = 0.2,          -- 速度面板未收到属性通知时的兜底刷新间隔（秒）。
    ScaleDecimals = 4,                 -- 速度面板显示倍率的小数位数（位，建议 0～6），不改变实际速度。
    StepDecimals = 4,                  -- 单步速度飘字最多保留的小数位数（位，正整数）。过小的正数改用科学计数法。
    TinyStepDecimals = 2,              -- 极小增量采用科学计数法时，首个有效数字后保留的小数位数（位，非负整数）。
}
local RefreshInterval = SpeedDisplay.HudRefreshInterval
local ScaleFormat = "%." .. tostring(SpeedDisplay.ScaleDecimals) .. "f"
local SpeedScaleAttrName = "UGCGeneralMoveSpeedScale"
-- 仅本控件使用。总值按原规则四舍五入；单步飘字保留实际小数，避免把 2.5 显示为 3。
--- 格式化面板速度或单步增量。
---@param Value string|number 面板速度 S
---@param bStep boolean 是否显示单步增量
---@return string 显示文本，无效时显示 --
function BPWidget_CurSpeed.FormatPanelSpeed(Value, bStep)
    local Text = BigNumber.ParseDecimal(Value)
    if not Text then return "--" end
    local Whole, Fraction = Text:match("^(%d+)%.(%d+)$")
    if not Whole then return BigNumber.Compact(Text) end
    if bStep then
        local Short = BigNumber.Compact(Whole)
        if Short ~= Whole then return Short end
        if #Fraction <= SpeedDisplay.StepDecimals then return Text end
        -- 长尾小数仅缩短飘字，极小的正收益仍显示非零值。
        local Part = Fraction:sub(1, SpeedDisplay.StepDecimals):gsub("0+$", "")
        if Part ~= "" then return Whole .. "." .. Part end
        if Whole ~= "0" then return Whole end
        local First = Fraction:find("[1-9]")
        local Rest = Fraction:sub(First + 1, First + SpeedDisplay.TinyStepDecimals):gsub("0+$", "")
        return Fraction:sub(First, First) .. (Rest ~= "" and "." .. Rest or "") .. "e-" .. First
    end
    if Fraction:sub(1, 1) >= "5" then
        Whole = BigNumber.Add(Whole, "1") or Whole
    end
    return BigNumber.Compact(Whole)
end

--- 初始化速度面板。
--- 执行端：仅客户端
function BPWidget_CurSpeed:Construct()
    self.LastSpeedText = nil
    self.LastCoins = nil
    self.LastStrengthText = nil
    self.LastScaleText = nil
    self.LastAccelText = nil
    self:BindSpeedDelegate()
    self:RefreshSpeed()
    -- 兜底刷新
    self.RefreshTimer = UGCTimerUtility.CreateLuaTimer(RefreshInterval, function()
        self:RebindIfPawnChanged()
        self:RefreshSpeed()
    end, true)
end
--- 解除速度面板绑定。
--- 执行端：仅客户端
function BPWidget_CurSpeed:Destruct()
    self:BindPlayerState(nil)
    if self.RefreshTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.RefreshTimer)
        self.RefreshTimer = nil
    end
    self:UnbindSpeedDelegate()
end
-- 本地玩家当前的 Pawn
--- 查找本地角色。
--- 执行端：仅客户端
---@return UGCPlayerPawn_C|nil 本地角色
function BPWidget_CurSpeed:GetLocalPawn()
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return nil
    end
    return UGCGameSystem.GetPlayerPawnByPlayerController(PlayerController)
end
--- 获取角色当前移速倍率。
--- 执行端：仅客户端
---@return number 移速倍率，无法读取时为 0
function BPWidget_CurSpeed:GetDisplaySpeed()
    local Pawn = self:GetLocalPawn()
    if Pawn then
        return UGCAttributeSystem.GetGameAttributeValue(Pawn, SpeedScaleAttrName) or 0
    end
    return 0
end
-- 当前面板速度：服务端已写进 PlayerState.PlayerPanelSpeed（复制属性），这里直接读
--- 读取界面使用的面板速度。
--- 执行端：仅客户端
---@return string|number 面板速度 S
function BPWidget_CurSpeed:GetPanelSpeed()
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if not UE.IsValid(PlayerState) then return "0" end
    return PlayerState.PlayerPanelSpeed or "0"
end
-- 当前最大加速度：读本机 Pawn 移动组件的 MaxAcceleration（不是复制属性，客户端拿到的就是本机值）
-- 取不到时返回 nil，调用方保留上一次文字，避免闪出 0
--- 读取移动组件的最大加速度。
--- 执行端：仅客户端
---@return number|nil 最大加速度（厘米/秒²）
function BPWidget_CurSpeed:GetMaxAcceleration()
    local Pawn = self:GetLocalPawn()
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return nil
    end
    local Movement = Pawn.STCharacterMovement
    if Movement == nil then
        return nil
    end
    return tonumber(Movement.MaxAcceleration)
end
-- 仅本控件使用。切换 PlayerState 时先显示当前值，再订阅后续同步。
--- 绑定玩家状态变更通知。
---@param PlayerState UGCPlayerState_C 所属玩家状态
function BPWidget_CurSpeed:BindPlayerState(PlayerState)
    local Previous = self.BoundPlayerState
    if Previous == PlayerState then return end
    if UE.IsValid(Previous) then
        Previous.RunningMachineStepDelegate:Remove(self.OnRunningStep, self)
        Previous.RunningMachineStateDelegate:Remove(self.OnRunningStateChanged, self)
        if Previous.CoinsChangedDelegate then
            Previous.CoinsChangedDelegate:Remove(self.RefreshCoins, self)
        end
        if Previous.StrengthChangedDelegate then
            Previous.StrengthChangedDelegate:Remove(self.RefreshStrength, self)
        end
    end
    self.BoundPlayerState = PlayerState
    if not UE.IsValid(PlayerState) then
        self:RefreshCoins("")
        return
    end

    self:RefreshStrength(PlayerState.PlayerStrength)
    PlayerState.RunningMachineStepDelegate:Add(self.OnRunningStep, self)
    PlayerState.RunningMachineStateDelegate:Add(self.OnRunningStateChanged, self)
    if PlayerState.CoinsChangedDelegate then
        PlayerState.CoinsChangedDelegate:Add(self.RefreshCoins, self)
    end
    if PlayerState.StrengthChangedDelegate then
        PlayerState.StrengthChangedDelegate:Add(self.RefreshStrength, self)
    end
end

function BPWidget_CurSpeed:RefreshCoins(Value)
    if not UE.IsValid(self.TextBlock_CurCoins) or self.LastCoins == Value then return end
    self.LastCoins = Value
    self.TextBlock_CurCoins:SetText("金币：" .. UGCGameData.FormatCoins(Value))
end

-- 仅本控件使用。轮询兼容 PlayerState 晚到及 Listen Server。
--- 刷新力量显示。
---@param Value string|number 当前力量值
function BPWidget_CurSpeed:RefreshStrength(Value)
    if not UE.IsValid(self.TextBlock_CurStrength) then return end
    local Text = BigNumber.Compact(Value)
    if self.LastStrengthText ~= Text then
        self.LastStrengthText = Text
        self.TextBlock_CurStrength:SetText(Text)
    end
end

-- 刷新显示：数值没变时不重复 SetText
--- 更新速度显示。
--- 执行端：仅客户端
function BPWidget_CurSpeed:RefreshSpeed()
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if not UE.IsValid(PlayerState) then
        self:BindPlayerState(nil)
        return
    end
    self:BindPlayerState(PlayerState)
    self:RefreshCoins(PlayerState.PlayerCoins)
    self:RefreshStrength(PlayerState.PlayerStrength)
    -- TextBlock_CurSpeed 显示面板速度：服务端已写进 PlayerPanelSpeed（复制属性），这里取整显示
    -- 不用 "%.0f"：它是银行家舍入（100.5→100、102.5→102），显示反直觉；这里显式四舍五入
    local PanelText = BPWidget_CurSpeed.FormatPanelSpeed(PlayerState.PlayerPanelSpeed)
    if PanelText ~= self.LastSpeedText then
        self.LastSpeedText = PanelText
        self.TextBlock_CurSpeed:SetText(PanelText)
    end
    -- TextBlock_CurSpeedScale 显示速度倍率（由面板速度按分段对数公式推算）
    local ScaleText = string.format(ScaleFormat, self:GetDisplaySpeed())
    if ScaleText ~= self.LastScaleText then
        self.LastScaleText = ScaleText
        self.TextBlock_CurSpeedScale:SetText(ScaleText)
    end
    -- 最大加速度：GM 直接设值、速度倍率变化都会改它，值变了才刷新文字（与 CurSpeed 同口径：显式四舍五入）
    local Accel = self:GetMaxAcceleration()
    if Accel ~= nil then
        local AccelText = tostring(math.floor(Accel + 0.5))
        if AccelText ~= self.LastAccelText then
            self.LastAccelText = AccelText
            self.TextBlock_CurMaxAcceleration:SetText(AccelText)
        end
    end
end
-- 复活后本地 Pawn 会换成新的：属性变化委托要改挂到新 Pawn 上
--- 角色更换后重新绑定数据。
--- 执行端：仅客户端
function BPWidget_CurSpeed:RebindIfPawnChanged()
    local Pawn = self:GetLocalPawn()
    if Pawn == nil or Pawn == self.ScalePawn then
        return
    end
    ugcprint("[BPWidget_CurSpeed] 本地Pawn变化, 属性监听改挂到新Pawn")
    self:UnbindSpeedDelegate()
    self:BindSpeedDelegate()
end
--- 订阅速度变化。
--- 执行端：仅客户端
function BPWidget_CurSpeed:BindSpeedDelegate()
    local PlayerPawn = self:GetLocalPawn()
    if PlayerPawn then
        self.ScalePawn = PlayerPawn
        self.ScaleDelegate = UGCAttributeSystem.AddGameAttributeChangedDelegate(PlayerPawn, SpeedScaleAttrName, function()
            self:RefreshSpeed()
        end)
    end
end
--- 取消订阅速度变化。
--- 执行端：仅客户端
function BPWidget_CurSpeed:UnbindSpeedDelegate()
    if self.ScalePawn ~= nil and self.ScaleDelegate ~= nil and UGCObjectUtility.IsObjectValid(self.ScalePawn) then
        UGCAttributeSystem.RemoveGameAttributeChangedDelegate(self.ScalePawn, SpeedScaleAttrName, self.ScaleDelegate)
    end
    self.ScalePawn = nil
    self.ScaleDelegate = nil
end
-- 服务端每走一步通知一次：步频由服务端决定，客户端只负责表现（飘字 + 抖动），不再自己起计时器
-- 读档只刷新总值。这里仅处理服务端确认的单次训练增量。
--- 显示单次训练增量。
---@param Amount string|number 本次训练增加的面板速度或力量
---@param bStrength boolean|nil 是否为力量训练
function BPWidget_CurSpeed:OnRunningStep(Amount, bStrength)
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil or PlayerController.YXFloatTextComponent == nil then
        return
    end
    local DeltaText
    if bStrength then
        local Exact = BigNumber.Normalize(Amount)
        if not Exact or Exact == "0" then return end
        DeltaText = BigNumber.Compact(Exact) .. " 力量"
    else
        DeltaText = BPWidget_CurSpeed.FormatPanelSpeed(Amount, true) .. " 速度"
    end
    PlayerController.YXFloatTextComponent:ShowFloatText(" +" .. DeltaText)
    if not bStrength then
        self:PlayAnimation(self.NewAnimation_1, 0, 1, EUMGSequencePlayMode.Forward, 1)
    end
    self:RefreshSpeed()
end
-- 开始/停止跑步：目前只刷新显示（按钮状态由交互按钮 UI 自己处理）
--- 根据训练状态更新速度面板。
--- 执行端：仅客户端
---@param bRunning boolean 是否正在跑步
function BPWidget_CurSpeed:OnRunningStateChanged(bRunning)
    self:RefreshSpeed()
end
return BPWidget_CurSpeed