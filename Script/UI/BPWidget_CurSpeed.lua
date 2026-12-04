---@class BPWidget_CurSpeed_C:UUserWidget
---@field NewAnimation_1 UWidgetAnimation
---@field TextBlock_CurSpeed UTextBlock
---@field TextBlock_CurSpeedScale UTextBlock
--Edit Below--
local BPWidget_CurSpeed = { bInitDoOnce = false }

-- 速度倍率的兜底刷新间隔（秒）
-- 属性变化事件不一定都收得到：复活换了 Pawn 后旧委托就失效了，GM 改值也不保证每条都通知到客户端，
-- 低频轮询保证文字始终跟着真实数值
local RefreshInterval = 0.2
local SpeedScaleAttrName = "UGCGeneralMoveSpeedScale"

function BPWidget_CurSpeed:Construct()
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState == nil then
        return
    end
    self.BindRetryCount = 0
    self.LastSpeedText = nil
    self.LastScaleText = nil
    self:BindSpeedDelegate()
    self:RefreshSpeed()
    -- 兜底刷新
    self.RefreshTimer = UGCTimerUtility.CreateLuaTimer(RefreshInterval, function()
        self:RebindIfPawnChanged()
        self:RefreshSpeed()
    end, true)
    -- 这两个委托是类级的，生命周期比控件长：Destruct 时必须解绑，否则控件重建后会重复触发
    self.BoundPlayerState = PlayerState
    PlayerState.EnterRunningMachineDelegate:Add(self.StartPlayFloatTextAndShakeAnimation, self)
    PlayerState.LeaveRunningMachineDelegate:Add(self.StopPlayFloatText, self)
end

function BPWidget_CurSpeed:Destruct()
    if self.BoundPlayerState ~= nil and UGCObjectUtility.IsObjectValid(self.BoundPlayerState) then
        self.BoundPlayerState.EnterRunningMachineDelegate:Remove(self.StartPlayFloatTextAndShakeAnimation, self)
        self.BoundPlayerState.LeaveRunningMachineDelegate:Remove(self.StopPlayFloatText, self)
    end
    self.BoundPlayerState = nil
    if self.RefreshTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.RefreshTimer)
        self.RefreshTimer = nil
    end
    self:UnbindSpeedDelegate()
    self:StopPlayFloatText()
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

-- 刷新显示：数值没变时不重复 SetText
function BPWidget_CurSpeed:RefreshSpeed()
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState == nil then
        return
    end

    local SpeedText = tostring(PlayerState.PlayerCurSpeed)
    if SpeedText ~= self.LastSpeedText then
        self.LastSpeedText = SpeedText
        self.TextBlock_CurSpeed:SetText(SpeedText)
    end

    local ScaleText = string.format("%.4f", self:GetDisplaySpeed())
    if ScaleText ~= self.LastScaleText then
        self.LastScaleText = ScaleText
        self.TextBlock_CurSpeedScale:SetText(ScaleText)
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

function BPWidget_CurSpeed:StartPlayFloatTextAndShakeAnimation(AddInterval, AddSpeed)
    -- 进入事件可能重复到达（同一 Pawn 的多个组件各触发一次 Overlap）：先停掉旧的，避免计时器叠加
    self:StopPlayFloatText()
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    self.FloatTextTimer = UGCTimerUtility.CreateLuaTimer(AddInterval, function()
        PlayerController.YXFloatTextComponent:ShowFloatText(string.format(" +%s 速度", AddSpeed))
        self:PlayAnimation(self.NewAnimation_1, 0, 1, EUMGSequencePlayMode.Forward, 1)
        self.TextBlock_CurSpeed:SetText(tostring(PlayerState.PlayerCurSpeed))
    end, true)
end

function BPWidget_CurSpeed:StopPlayFloatText()
    if self.FloatTextTimer then
        UGCTimerUtility.RemoveLuaTimer(self.FloatTextTimer)
        self.FloatTextTimer = nil
    end
end

return BPWidget_CurSpeed
