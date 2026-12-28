---@class BPWidget_DayNightCountdown_C:UUserWidget
---@field TextBlock_Countdown UTextBlock
--Edit Below--
local BPWidget_DayNightCountdown = { bInitDoOnce = false }

function BPWidget_DayNightCountdown:Construct()
    if UGCGameSystem.IsServer() then return end
    -- 文字框锚点位于屏幕上方中央，第二行较长时两行仍各自居中。
    UGCWidgetUtility.SetTextWidgetStyle(self.TextBlock_Countdown,{Justification=1})
    self.LastText = nil
    local PC = self:GetOwningPlayer()
    if UE.IsValid(PC) then
        self:Refresh()
        self.PassageChanged = PC:GetPassageHintChanged()
        self.PassageChanged:Add(self.Refresh,self)
    end
    self.PhaseMessage = "YX.DayNight.PhaseChanged"
    UGCGenericMessageSystem.RegisterUserDefinedMessage(self.PhaseMessage)
    UGCGenericMessageSystem.ListenUserDefinedGlobalMessage(self, self.PhaseMessage, self,
        function(...) self:OnPhaseChanged(...) end)
    self.RefreshTimer = UGCTimerUtility.CreateLuaTimer(0.1, function()
        if UE.IsValid(self) then self:Refresh() end
    end, true)
end

function BPWidget_DayNightCountdown:Destruct()
    if self.PassageChanged then
        self.PassageChanged:Remove(self.Refresh,self)
        self.PassageChanged = nil
    end
    self.WarningWidget, self.bSizeVisible = nil,nil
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

-- 仅供倒计时使用。两项都是半径，取整和能否通过由专服根据同一次检测决定。
function BPWidget_DayNightCountdown:GetPassageText(PC)
    local Hint = PC.PassageHint
    if not Hint or not Hint.zone or Hint.zone <= 0 then return end
    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    if not UE.IsValid(Pawn) or Pawn.RopeTerrainId ~= Hint.zone then return end
    local Text = Hint.bFree and "洞尺寸已经最大" or string.format("洞尺寸：%d 厘米",Hint.hole)
    if Hint.treasure > 0 then Text = Text .. string.format("    宝物尺寸：%d 厘米",Hint.treasure) end
    return Text
end

-- 警告异步创建，仅移动标题所在的面板，四周红框不动。
function BPWidget_DayNightCountdown:ArrangeWarning(Manager,bShowSize)
    local Warning = Manager:GetWidgetWithName("GuardianChaseWarning",false)
    if not UE.IsValid(Warning) then return end
    if self.WarningWidget == Warning and self.bSizeVisible == bShowSize then return end
    local Panel = UGCWidgetUtility.GetSubWidget(Warning,"Border_Result")
    if UE.IsValid(Panel) then
        Panel:SetRenderTranslation(Vector2D.New(0,bShowSize and 42 or 0))
        self.WarningWidget,self.bSizeVisible = Warning,bShowSize
    end
end

-- 白天显示剩余秒数，夜晚交给入口倒计时，界面收起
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
    local PassageText = bDay and self:GetPassageText(PC) or nil
    self:ArrangeWarning(Manager,PassageText ~= nil)
    if not bDay and not bShowZero then return end

    local Seconds = bShowZero and 0 or math.ceil(Component:GetRemainSeconds())
    local Text = "距天黑 " .. string.format("%02d:%02d", math.floor(Seconds / 60), Seconds % 60)
    if PassageText then Text = Text .. "\n" .. PassageText end
    if Text ~= self.LastText then
        self.LastText = Text
        self.TextBlock_Countdown:SetText(Text)
    end
end

return BPWidget_DayNightCountdown
