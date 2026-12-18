---@class BPWidget_TreasureBagItem_C:UUserWidget
---@field Button_Item UButton
---@field Image_Icon UImage
---@field TextBlock_Name UTextBlock
---@field TextBlock_Placeholder UTextBlock
--Edit Below--
local BPWidget_TreasureBagItem = {}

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
    if UE.IsValid(self.Bag) then
        self.Bag:ShowDetail(self.ItemData, self.Config, self.BagSlot, self.ItemIcon)
    end
end

function BPWidget_TreasureBagItem:SetItem(Data, Config, Bag, BagSlot, Icon)
    if UGCGameSystem.IsServer() then return end
    self.Bag = Bag
    self.BagSlot = BagSlot
    self.Config = Config
    self.ItemData = Data
    self.ItemIcon = Icon
    self.TextBlock_Name:SetText(Config.Name)
    local V = ESlateVisibility
    local bHasIcon = UE.IsValid(Icon)
    if bHasIcon then
        self.Image_Icon:SetBrushFromTexture(Icon, false)
    end
    self.Image_Icon:SetVisibility(bHasIcon and V.HitTestInvisible or V.Collapsed)
    self.TextBlock_Placeholder:SetVisibility(bHasIcon and V.Collapsed or V.HitTestInvisible)
end

return BPWidget_TreasureBagItem
