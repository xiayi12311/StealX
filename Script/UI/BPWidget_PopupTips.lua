---@class BPWidget_PopupTips_C:UUserWidget
---@field RichText UUTRichTextBlock
--Edit Below--
local BPWidget_PopupTips = { bInitDoOnce = false }

-- Tips 显示时长（秒）
BPWidget_PopupTips.ShowDuration = 2

-- 显示提示：设置文本 → 界面管理器显示 → ShowDuration 秒后由界面管理器关闭
function BPWidget_PopupTips:ShowTipsUI(TipsContent)
    if self.RichText == nil then
        ugcprint("[BPWidget_PopupTips:ShowTipsUI] 找不到文本控件 RichText")
        return
    end
    self.RichText:SetText(TipsContent)

    local WidgetManager = self:GetWidgetManager()
    if WidgetManager == nil then
        ugcprint("[BPWidget_PopupTips:ShowTipsUI] YXWidgetMangerComponent 不存在")
        return
    end
    WidgetManager:ShowUIByName("PopupTips")

    -- 重复触发时刷新计时，避免旧计时提前关掉新提示
    if self.HideTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.HideTimer)
    end
    self.HideTimer = UGCTimerUtility.CreateLuaTimer(self.ShowDuration, function()
        self.HideTimer = nil
        local Manager = self:GetWidgetManager()
        if Manager ~= nil then
            Manager:CloseUIByName("PopupTips")
        end
    end, false)
end

-- 取本地玩家界面管理器
function BPWidget_PopupTips:GetWidgetManager()
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController ~= nil then
        return PlayerController.YXWidgetMangerComponent
    end
    return nil
end

function BPWidget_PopupTips:Destruct()
    if self.HideTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.HideTimer)
        self.HideTimer = nil
    end
end

return BPWidget_PopupTips
