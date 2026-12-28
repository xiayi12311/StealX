---@class BPWidget_AuthenticateProgress_C:UUserWidget
---@field Image_0 UImage
---@field ProgressBar_Authenticate UProgressBar
---@field TextBlock_0 UTextBlock
---@field TextBlock_CountDown UTextBlock
--Edit Below--
local BPWidget_AuthenticateProgress = { bInitDoOnce = false }

function BPWidget_AuthenticateProgress.FormatCountdown(Seconds)
    if Seconds > 3600 then
        local Minutes = math.floor(Seconds / 60)
        return string.format("%dh%02dm", math.floor(Minutes / 60), Minutes % 60)
    end
    if Seconds > 60 then
        return string.format("%dm%02ds", math.floor(Seconds / 60), math.floor(Seconds % 60))
    end
    return string.format("%.1fs", Seconds)
end

-- 客户端和主机共用，进度条始终按常速秒数计算。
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
        local Text = BPWidget_AuthenticateProgress.FormatCountdown(RemainSeconds)
        if Text ~= self.LastCountdownText then
            self.TextBlock_CountDown:SetText(Text)
            self.LastCountdownText = Text
        end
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
