---@class BPWidget_TreasureShopItem_C:UUserWidget
---@field Button_Item UButton
---@field Image_Base UImage
---@field Image_Icon UImage
---@field Image_NameBar UImage
---@field TextBlock_Name UTextBlock
---@field TextBlock_Price UTextBlock
--Edit Below--
local BPWidget_TreasureShopItem = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

--- 初始化商店条目。
--- 执行端：仅客户端
function BPWidget_TreasureShopItem:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Add(self.OpenDetail, self)
end

--- 解除商店条目绑定。
--- 执行端：仅客户端
function BPWidget_TreasureShopItem:Destruct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Remove(self.OpenDetail, self)
    self.Shop = nil
end

--- 清空出售条目。
--- 执行端：仅客户端
function BPWidget_TreasureShopItem:ClearItem()
    if UGCGameSystem.IsServer() then return end
    self.Shop, self.BagSlot, self.ItemData, self.Config, self.ItemIcon = nil, nil, nil, nil, nil
    self:SetVisibility(ESlateVisibility.Collapsed)
end

--- 填充出售条目。
--- 执行端：仅客户端
---@param Data table 宝物数据条目
---@param Config table 宝物配置行
---@param Shop BPWidget_TreasureShop_C 所属宝物商店界面
---@param BagSlot number 宝物背包槽位序号
---@param Icon UObject|nil 宝物图标资源
---@param bOriginalTreasure boolean 是否为原始宝物
function BPWidget_TreasureShopItem:SetItem(Data, Config, Shop, BagSlot, Icon, bOriginalTreasure)
    if UGCGameSystem.IsServer() then return end
    if not self.ItemData then self:SetVisibility(ESlateVisibility.SelfHitTestInvisible) end
    self.Shop = Shop
    self.BagSlot = BagSlot
    self.ItemData = Data
    self.Config = Config
    self.ItemIcon = Icon
    self.TextBlock_Name:SetText(GameData.TreasureDisplayName(Config, Data))
    local Price = GameData.GetTreasureSalePrice(Config, bOriginalTreasure)
    self.TextBlock_Price:SetText(Price and string.format("%s 金币", GameData.FormatCoins(Price)) or "暂不可出售")
    local bHasIcon = UE.IsValid(Icon)
    if bHasIcon then self.Image_Icon:SetBrushFromTexture(Icon, false) end
    self.Image_Icon:SetVisibility(bHasIcon and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
end

--- 打开待售宝物详情。
--- 执行端：仅客户端
function BPWidget_TreasureShopItem:OpenDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) or not UE.IsValid(self.Shop) then return end
    self.Shop:ShowDetail(self.ItemData, self.Config, self.BagSlot, self.ItemIcon)
end

return BPWidget_TreasureShopItem
