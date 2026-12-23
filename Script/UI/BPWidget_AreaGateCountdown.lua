---@class BPWidget_AreaGateCountdown_C:UUserWidget
---@field TextBlock_Countdown UTextBlock
--Edit Below--
local BPWidget_AreaGateCountdown = { bInitDoOnce = false }

function BPWidget_AreaGateCountdown:SetCountdownText(InText)
    if self.TextBlock_Countdown == nil then return end
    self.TextBlock_Countdown:SetText(InText)
end

return BPWidget_AreaGateCountdown
