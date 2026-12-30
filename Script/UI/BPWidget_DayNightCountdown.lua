---@class BPWidget_DayNightCountdown_C:UUserWidget
---@field TextBlock_Countdown UTextBlock
--Edit Below--
local BPWidget_DayNightCountdown = { bInitDoOnce = false }

function BPWidget_DayNightCountdown:Construct()
    if UGCGameSystem.IsServer() then return end
    -- 文字框锚点位于屏幕上方中央，第二行较长时两行仍各自居中。
    UGCWidgetUtility.SetTextWidgetStyle(self.TextBlock_Countdown,{Justification=1})
    self.LastText = nil
    self:Refresh()
    self.PhaseMessage = "YX.DayNight.PhaseChanged"
    UGCGenericMessageSystem.RegisterUserDefinedMessage(self.PhaseMessage)
    UGCGenericMessageSystem.ListenUserDefinedGlobalMessage(self, self.PhaseMessage, self,
        function(...) self:OnPhaseChanged(...) end)
    self.RefreshTimer = UGCTimerUtility.CreateLuaTimer(0.1, function()
        if UE.IsValid(self) then self:Refresh() end
    end, true)
end

function BPWidget_DayNightCountdown:Destruct()
    if self.RefreshTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.RefreshTimer)
        self.RefreshTimer = nil
    end
    if self.PhaseMessage ~= nil then
        UGCGenericMessageSystem.UnListenUserDefinedMessage(self, self.PhaseMessage)
        self.PhaseMessage = nil
    end
end

function BPWidget_DayNightCountdown:OnPhaseChanged()
    self:Refresh(true)
end

function BPWidget_DayNightCountdown:Refresh(bPhaseChanged)
    local PC = self:GetOwningPlayer()
    if not UE.IsValid(PC) or not UE.IsValid(PC.YXWidgetMangerComponent) then return end
    local GameState = UGCGameSystem.GetGameState()
    local Component = UE.IsValid(GameState) and GameState.YX_DayNightComponent or nil
    if not UE.IsValid(Component) then return end

    local Manager = PC.YXWidgetMangerComponent
    local bDay = Component:GetPhase() == "Day"
    local bVisible = Manager:IsInViewportByName("DayNightCountdown")
    -- 切夜消息可能早于最后一次 HUD 刷新，先显示零，下一次刷新再收起。
    local bShowZero = bPhaseChanged and not bDay and bVisible
    if not bShowZero and bDay ~= bVisible then
        if bDay then
            Manager:ShowUIByName("DayNightCountdown", false)
        else
            Manager:CloseUIByName("DayNightCountdown")
        end
    end
    if not bDay and not bShowZero then return end

    local Seconds = bShowZero and 0 or math.ceil(Component:GetRemainSeconds())
    local Text = "距天黑 " .. string.format("%02d:%02d", math.floor(Seconds / 60), Seconds % 60)
    if Text ~= self.LastText then
        self.LastText = Text
        self.TextBlock_Countdown:SetText(Text)
    end
end

return BPWidget_DayNightCountdown
