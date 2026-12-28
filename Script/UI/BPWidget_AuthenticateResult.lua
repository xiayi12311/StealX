---@class BPWidget_AuthenticateResult_C:UUserWidget
---@field Image_Currency UImage
---@field TextBlock_Description UTextBlock
---@field TextBlock_Income UTextBlock
---@field TextBlock_TreasureName UTextBlock
--Edit Below--
local BPWidget_AuthenticateResult = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

--- 显示鉴定结果。
--- 执行端：仅客户端
---@param Config table 宝物配置行
---@param Appearance table 鉴定结果的外观与收益数据
---@return boolean 是否成功填充结果界面
function BPWidget_AuthenticateResult:SetResult(Config, Appearance)
    if UGCGameSystem.IsServer() or not Appearance or not Appearance.Income then return false end
    if not UE.IsValid(self.TextBlock_TreasureName) or not UE.IsValid(self.TextBlock_Description)
        or not UE.IsValid(self.TextBlock_Income) then return false end

    local Desc = tostring(Config.Desc or "")
    self.TextBlock_TreasureName:SetText(GameData.TreasureDisplayName(Config, Appearance))
    self.TextBlock_Description:SetText(Desc ~= "" and ("“" .. Desc .. "”") or "")
    self.TextBlock_Income:SetText("+" .. GameData.FormatTreasureIncome(Appearance.Income) .. "/s")
    return true
end

return BPWidget_AuthenticateResult
