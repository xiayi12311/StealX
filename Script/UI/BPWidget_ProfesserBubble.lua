---@class BPWidget_ProfesserBubble_C:UUserWidget
---@field NewAnimation_1 UWidgetAnimation
---@field CanvasPanel_Bubble UCanvasPanel
---@field Image_BG UImage
---@field TextBlock_Bubble UTextBlock
--Edit Below--
local BPWidget_ProfesserBubble = {}

function BPWidget_ProfesserBubble:Construct()
    if UGCGameSystem.IsServer() then return end
    self:HideBubble()
end

function BPWidget_ProfesserBubble:ShowBubble(Content)
    if UGCGameSystem.IsServer() then return end
    if not self.CanvasPanel_Bubble or not self.TextBlock_Bubble or not self.NewAnimation_1 then return end
    self.TextBlock_Bubble:SetText(Content)
    self.CanvasPanel_Bubble:SetVisibility(ESlateVisibility.HitTestInvisible)
    self:PlayAnimation(self.NewAnimation_1, 0, 1, EUMGSequencePlayMode.Forward, 1)
    local Duration = self.NewAnimation_1:GetEndTime()
    return Duration and Duration > 0 and Duration or 2.5
end

function BPWidget_ProfesserBubble:HideBubble()
    if UGCGameSystem.IsServer() then return end
    if self.NewAnimation_1 and self:IsAnimationPlaying(self.NewAnimation_1) then
        self:StopAnimation(self.NewAnimation_1)
    end
    if self.CanvasPanel_Bubble then
        self.CanvasPanel_Bubble:SetVisibility(ESlateVisibility.Collapsed)
    end
end

function BPWidget_ProfesserBubble:Destruct()
    if UGCGameSystem.IsServer() then return end
    self:HideBubble()
end

return BPWidget_ProfesserBubble
