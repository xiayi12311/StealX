---@class BPWidget_CurSpeed_C:UUserWidget
---@field NewAnimation_1 UWidgetAnimation
---@field TextBlock_CurMaxAcceleration UTextBlock
---@field TextBlock_CurSpeed UTextBlock
---@field TextBlock_CurSpeedScale UTextBlock
--Edit Below--
local BPWidget_CurSpeed = { bInitDoOnce = false }
-- 速度倍率的兜底刷新间隔（秒）
-- 属性变化事件不一定都收得到：复活换了 Pawn 后旧委托就失效了，GM 改值也不保证每条都通知到客户端，
-- 低频轮询保证文字始终跟着真实数值
local RefreshInterval = 0.2
local SpeedScaleAttrName = "UGCGeneralMoveSpeedScale"
-- 外显速度换算公式与常量统一放在 YXRunningMachineComponent（服务端算 PlayerCurSpeed 也用它），这里只引用
local RunningMachineComp = UGCGameSystem.UGCRequire("Script.Blueprint.Component.YXRunningMachineComponent")
-- 飘字增量的小数位：核心倍率是 float32，直接 tostring 会露出精度尾巴
local DisplayDecimals = 2
function BPWidget_CurSpeed:Construct()
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState == nil then
        return
    end
    self.BindRetryCount = 0
    self.LastSpeedText = nil
    self.LastScaleText = nil
    self.LastAccelText = nil
    self:BindSpeedDelegate()
    self:RefreshSpeed()
    -- 兜底刷新
    self.RefreshTimer = UGCTimerUtility.CreateLuaTimer(RefreshInterval, function()
        self:RebindIfPawnChanged()
        self:RefreshSpeed()
    end, true)
    -- 这两个委托是类级的，生命周期比控件长：Destruct 时必须解绑，否则控件重建后会重复触发
    self.BoundPlayerState = PlayerState
    PlayerState.RunningMachineStepDelegate:Add(self.OnRunningStep, self)
    PlayerState.RunningMachineStateDelegate:Add(self.OnRunningStateChanged, self)
end
function BPWidget_CurSpeed:Destruct()
    if self.BoundPlayerState ~= nil and UGCObjectUtility.IsObjectValid(self.BoundPlayerState) then
        self.BoundPlayerState.RunningMachineStepDelegate:Remove(self.OnRunningStep, self)
        self.BoundPlayerState.RunningMachineStateDelegate:Remove(self.OnRunningStateChanged, self)
    end
    self.BoundPlayerState = nil
    if self.RefreshTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.RefreshTimer)
        self.RefreshTimer = nil
    end
    self:UnbindSpeedDelegate()
end
-- 本地玩家当前的 Pawn
function BPWidget_CurSpeed:GetLocalPawn()
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil then
        return nil
    end
    return UGCGameSystem.GetPlayerPawnByPlayerController(PlayerController)
end
function BPWidget_CurSpeed:GetDisplaySpeed()
    local Pawn = self:GetLocalPawn()
    if Pawn then
        return UGCAttributeSystem.GetGameAttributeValue(Pawn, SpeedScaleAttrName) or 0
    end
    return 0
end
-- 当前最大加速度：读本机 Pawn 移动组件的 MaxAcceleration（不是复制属性，客户端拿到的就是本机值）
-- 取不到时返回 nil，调用方保留上一次文字，避免闪出 0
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
-- 刷新显示：数值没变时不重复 SetText
function BPWidget_CurSpeed:RefreshSpeed()
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState == nil then
        return
    end
    -- TextBlock_CurSpeed 显示外显速度：服务端已按公式算好写进 PlayerCurSpeed（复制属性），这里取整显示
    -- 不用 "%.0f"：它是银行家舍入（100.5→100、102.5→102），速度显示反直觉；这里显式四舍五入
    local SpeedValue = tonumber(PlayerState.PlayerCurSpeed) or 0
    local SpeedText = tostring(math.floor(SpeedValue + 0.5))
    if SpeedText ~= self.LastSpeedText then
        self.LastSpeedText = SpeedText
        self.TextBlock_CurSpeed:SetText(SpeedText)
    end
    local ScaleText = string.format("%.4f", self:GetDisplaySpeed())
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
function BPWidget_CurSpeed:RebindIfPawnChanged()
    local Pawn = self:GetLocalPawn()
    if Pawn == nil or Pawn == self.ScalePawn then
        return
    end
    ugcprint("[BPWidget_CurSpeed] 本地Pawn变化, 属性监听改挂到新Pawn")
    self:UnbindSpeedDelegate()
    self:BindSpeedDelegate()
end
function BPWidget_CurSpeed:BindSpeedDelegate()
    local PlayerPawn = self:GetLocalPawn()
    if PlayerPawn then
        self.ScalePawn = PlayerPawn
        self.ScaleDelegate = UGCAttributeSystem.AddGameAttributeChangedDelegate(PlayerPawn, SpeedScaleAttrName, function()
            self:RefreshSpeed()
        end)
    else
        -- Construct时Pawn可能还没生成，延迟重试（最多10次）
        if self.BindRetryCount < 10 then
            self.BindRetryCount = self.BindRetryCount + 1
            UGCTimerUtility.CreateLuaTimer(1, function()
                self:BindSpeedDelegate()
            end, false)
        end
    end
end
function BPWidget_CurSpeed:UnbindSpeedDelegate()
    if self.ScalePawn ~= nil and self.ScaleDelegate ~= nil and UGCObjectUtility.IsObjectValid(self.ScalePawn) then
        UGCAttributeSystem.RemoveGameAttributeChangedDelegate(self.ScalePawn, SpeedScaleAttrName, self.ScaleDelegate)
    end
    self.ScalePawn = nil
    self.ScaleDelegate = nil
end
-- 服务端每走一步通知一次：步频由服务端决定，客户端只负责表现（飘字 + 抖动），不再自己起计时器
-- StepSpeed 是本步加到核心倍率上的增量（float32，如 0.030000001424924）
function BPWidget_CurSpeed:OnRunningStep(StepSpeed)
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController == nil or PlayerController.YXFloatTextComponent == nil then
        return
    end
    -- 飘字显示的增量也要走外显公式：把「倍率增量」换算成「外显速度增量」
    local DisplayDelta = RunningMachineComp.CalcDisplaySpeed(StepSpeed)
    PlayerController.YXFloatTextComponent:ShowFloatText(
        string.format(" +%." .. DisplayDecimals .. "f 速度", DisplayDelta))
    self:PlayAnimation(self.NewAnimation_1, 0, 1, EUMGSequencePlayMode.Forward, 1)
    self:RefreshSpeed()
end
-- 开始/停止跑步：目前只刷新显示（按钮状态由交互按钮 UI 自己处理）
function BPWidget_CurSpeed:OnRunningStateChanged(bRunning)
    self:RefreshSpeed()
end
return BPWidget_CurSpeed