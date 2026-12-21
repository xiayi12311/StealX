---@class BPWidget_AuthenticateResult_C:UUserWidget
---@field Image_Currency UImage
---@field TextBlock_Description UTextBlock
---@field TextBlock_Income UTextBlock
---@field TextBlock_TreasureName UTextBlock
--Edit Below--
local BPWidget_AuthenticateResult = {}

function BPWidget_AuthenticateResult:SetResult(Config)
    if UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(self.TextBlock_TreasureName) or not UE.IsValid(self.TextBlock_Description)
        or not UE.IsValid(self.TextBlock_Income) then return false end

    local Desc = tostring(Config.Desc or "")
    self.TextBlock_TreasureName:SetText(Config.Name or "")
    self.TextBlock_Description:SetText(Desc ~= "" and ("“" .. Desc .. "”") or "")
    self.TextBlock_Income:SetText("+" .. tostring(tonumber(Config.CoinsPerSecond) or 0) .. "/s")
    return true
end

return BPWidget_AuthenticateResult
