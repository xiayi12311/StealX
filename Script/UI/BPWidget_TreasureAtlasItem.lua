---@class BPWidget_TreasureAtlasItem_C:UUserWidget
---@field Button_Item UButton
---@field Image_Base UImage
---@field Image_Icon UImage
---@field TextBlock_Name UTextBlock
--Edit Below--
local BPWidget_TreasureAtlasItem = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

function BPWidget_TreasureAtlasItem:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Add(self.OpenDetail, self)
end

function BPWidget_TreasureAtlasItem:Destruct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Remove(self.OpenDetail, self)
    self.Atlas = nil
end

function BPWidget_TreasureAtlasItem:OpenDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    if UE.IsValid(self.Atlas) then self.Atlas:ShowDetail(self.TypeID) end
end

function BPWidget_TreasureAtlasItem:SetTreasure(ID, Row, bUnlocked, Atlas)
    if UGCGameSystem.IsServer() then return end
    self.Atlas, self.TypeID = Atlas, ID
    self.TextBlock_Name:SetText(bUnlocked and Row.Name or string.format("#%03d  ???", ID))
    local Icon = GameData.TreasureArrayItem(Row.Image, GameData.TreasureAppearanceIndex(Row, false, 0))
    if not UE.IsValid(Icon) then Icon = GameData.TreasureArrayItem(Row.Image, 1) end
    if not UE.IsValid(Icon) then
        self.Image_Icon:SetVisibility(ESlateVisibility.Collapsed)
        return
    end
    self.Image_Icon:SetBrushFromTexture(Icon, false)
    -- 黑色消除原图 RGB，保留透明轮廓，与中性底色混合得到灰色剪影。
    if not bUnlocked then
        self.Image_Base:SetColorAndOpacity(StealXConfig.Treasure.AtlasLockedBase)
    end
    self.Image_Icon:SetColorAndOpacity(bUnlocked and StealXConfig.Treasure.AtlasUnlockedIcon or StealXConfig.Treasure.AtlasLockedIcon)
    self.Image_Icon:SetVisibility(ESlateVisibility.HitTestInvisible)
end

return BPWidget_TreasureAtlasItem
