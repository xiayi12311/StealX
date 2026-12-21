---@class BPWidget_PopupTips_C:UUserWidget
---@field RichText UUTRichTextBlock
--Edit Below--
local BPWidget_PopupTips = { bInitDoOnce = false }

-- 普通提示单独计时，受困提示只跟随本地角色的控制锁。
BPWidget_PopupTips.ShowDuration = 2

-- 由界面管理器缓存控件后调用，覆盖陷阱先于 UI 加载完成的情况。
function BPWidget_PopupTips:BindTrapHold(PC)
    if UGCGameSystem.IsServer() then return end
    self:RefreshTips()
    self.TrapHoldChanged = PC:GetTrapHoldChanged()
    self.TrapHoldChanged:Add(self.RefreshTips, self)
end

-- 仅供本控件使用。普通提示到期或受困解除时，保留另一条仍有效的提示。
function BPWidget_PopupTips:RefreshTips()
    if UGCGameSystem.IsServer() then return end
    local PC = self:GetOwningPlayer()
    if not UE.IsValid(PC) or not UE.IsValid(PC.YXWidgetMangerComponent) or not self.RichText then return end
    local Manager = PC.YXWidgetMangerComponent
    local Text = self.TemporaryTip
    if PC:IsTrapped() then
        Text = "触发陷阱，暂时无法行动" .. (Text and ("\n" .. Text) or "")
    end
    if Text then
        self.RichText:SetText(Text)
        Manager:ShowUIByName("PopupTips")
    elseif Manager:IsInViewportByName("PopupTips") then
        Manager:CloseUIByName("PopupTips")
    end
end

function BPWidget_PopupTips:ShowTipsUI(TipsContent)
    if UGCGameSystem.IsServer() then return end
    self.TemporaryTip = TipsContent
    self:RefreshTips()
    if self.HideTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.HideTimer)
    end
    self.HideTimer = UGCTimerUtility.CreateLuaTimer(self.ShowDuration, function()
        if not UE.IsValid(self) then return end
        self.HideTimer = nil
        self.TemporaryTip = nil
        self:RefreshTips()
    end, false)
end

function BPWidget_PopupTips:Destruct()
    if self.TrapHoldChanged then
        self.TrapHoldChanged:Remove(self.RefreshTips, self)
        self.TrapHoldChanged = nil
    end
    self.TemporaryTip = nil
    if self.HideTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.HideTimer)
        self.HideTimer = nil
    end
end

return BPWidget_PopupTips
