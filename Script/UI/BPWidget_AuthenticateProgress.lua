---@class BPWidget_AuthenticateProgress_C:UUserWidget
---@field Image_0 UImage
---@field ProgressBar_Authenticate UProgressBar
---@field TextBlock_0 UTextBlock
---@field TextBlock_CountDown UTextBlock
--Edit Below--
-- 鉴定进度标牌（挂在 BP_OriginalTreasure_Base 的世界空间 Widget 组件上）：
-- 只负责展示「倒计时文本 + 鉴定进度条」，数值由 BP_OriginalTreasure_Base 每帧推过来。
-- 标牌整体只在鉴定中显示（Widget 组件的可见性由 BP_OriginalTreasure_Base 控制），本控件不做显隐。
local BPWidget_AuthenticateProgress = { bInitDoOnce = false }

-- ⭐ 鉴定进度展示 ⭐

--- 刷新倒计时与进度条：进度条正向填充（0%→100%），文本保留一位小数（如「12.3s」）
--- 执行端：仅客户端（由 BP_OriginalTreasure_Base 在本端每帧调用）
---@param Remain number 剩余鉴定秒数（<0 按 0 处理）
---@param Total number 鉴定总时长（秒）；<=0 时进度按 0 处理，避免除零
function BPWidget_AuthenticateProgress:SetIncubateProgress(Remain, Total)
    local RemainSeconds = tonumber(Remain) or 0
    local TotalSeconds = tonumber(Total) or 0
    if RemainSeconds < 0 then
        RemainSeconds = 0
    end

    if UE.IsValid(self.ProgressBar_Authenticate) then
        -- 进度条：Percent = 已过时间 / 总时长（正向填充，越满越接近鉴定结束）
        local Percent = 0
        if TotalSeconds > 0 then
            Percent = 1 - (RemainSeconds / TotalSeconds)
        end
        if Percent < 0 then
            Percent = 0
        elseif Percent > 1 then
            Percent = 1
        end
        self.ProgressBar_Authenticate:SetPercent(Percent)
    end

    if UE.IsValid(self.TextBlock_CountDown) then
        self.TextBlock_CountDown:SetText(string.format("%.1fs", RemainSeconds))
    end
end

--[==[ Construct
function BPWidget_AuthenticateProgress:Construct()
	
end
-- Construct ]==]

-- function BPWidget_AuthenticateProgress:Tick(MyGeometry, InDeltaTime)

-- end

-- function BPWidget_AuthenticateProgress:Destruct()

-- end

return BPWidget_AuthenticateProgress