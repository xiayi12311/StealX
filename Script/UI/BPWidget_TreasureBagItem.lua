---@class BPWidget_TreasureBagItem_C:UUserWidget
---@field Button_Item UButton
---@field Image_Base UImage
---@field Image_Icon UImage
---@field Image_NameBar UImage
---@field TextBlock_Name UTextBlock
--Edit Below--
local BPWidget_TreasureBagItem = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

function BPWidget_TreasureBagItem:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Add(self.OpenDetail, self)
end

function BPWidget_TreasureBagItem:Destruct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Remove(self.OpenDetail, self)
    self.Bag = nil
end

function BPWidget_TreasureBagItem:OpenDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    if self.ItemData and UE.IsValid(self.Bag) then
        self.Bag:ShowDetail(self.ItemData, self.Config, self.BagSlot, self.ItemIcon)
    end
end

function BPWidget_TreasureBagItem:ClearItem()
    if UGCGameSystem.IsServer() then return end
    self.Bag, self.BagSlot, self.Config, self.ItemData, self.ItemIcon = nil, nil, nil, nil, nil
    self.Button_Item:SetVisibility(ESlateVisibility.Collapsed)
    self.Image_Icon:SetVisibility(ESlateVisibility.Collapsed)
    self.Image_NameBar:SetVisibility(ESlateVisibility.Collapsed)
    self.TextBlock_Name:SetText("")
end

function BPWidget_TreasureBagItem:SetItem(Data, Config, Bag, BagSlot, Icon)
    if UGCGameSystem.IsServer() then return end
    self.Button_Item:SetVisibility(ESlateVisibility.Visible)
    self.Image_NameBar:SetVisibility(ESlateVisibility.HitTestInvisible)
    self.Bag = Bag
    self.BagSlot = BagSlot
    self.Config = Config
    self.ItemData = Data
    self.ItemIcon = Icon
    self.TextBlock_Name:SetText(GameData.TreasureDisplayName(Config, Data))
    local V = ESlateVisibility
    local bHasIcon = UE.IsValid(Icon)
    if bHasIcon then
        self.Image_Icon:SetBrushFromTexture(Icon, false)
    end
    self.Image_Icon:SetVisibility(bHasIcon and V.HitTestInvisible or V.Collapsed)
end

return BPWidget_TreasureBagItem
