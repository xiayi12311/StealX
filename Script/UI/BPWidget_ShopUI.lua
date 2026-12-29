---@class BPWidget_ShopUI_C:UUserWidget
---@field BalanceText UTextBlock
---@field Card1Buy UButton
---@field Card1BuyLabel UTextBlock
---@field CategoryList UVerticalBox
---@field Chest00 UImage
---@field Chest01 UImage
---@field Chest02 UImage
---@field Chest03 UImage
---@field Chest04 UImage
---@field Chest05 UImage
---@field Chest06 UImage
---@field Chest07 UImage
---@field Chest08 UImage
---@field Chest09 UImage
---@field Chest10 UImage
---@field Chest11 UImage
---@field Chest12 UImage
---@field Chest13 UImage
---@field Chest14 UImage
---@field Chest15 UImage
---@field CloseButton UButton
---@field EmptyText UTextBlock
---@field ProductGrid UUniformGridPanel
---@field ProductScroll UScrollBox
--Edit Below--
local BPWidget_ShopUI = {}
local Commerce = UGCGameSystem.UGCRequire("Script.Common.YX_CommerceManager")
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

local function GetOffer()
    local Row = GameData.GetCoinPack()
    if not Row or Row.AvailableForSale ~= EAvailableForSale.PermanentSale
        or Row.CurrencyType ~= ECurrencyType.OasisCoin or Row.StoreId ~= EStoreId.InGame then return end
    return Row, Commerce.GetPrice(Row.ProductId)
end

function BPWidget_ShopUI:Construct()
    self.CloseButton.OnClicked:Add(self.CloseShop, self)
    self.Card1Buy.OnClicked:Add(self.BuyCoinPack, self)
    Commerce.OnBuyResult:Add(self.RefreshOffer, self)
    Commerce.OnProductsChanged:Add(self.RefreshOffer, self)
    Commerce.OnObjectsChanged:Add(self.RefreshOffer, self)
end

function BPWidget_ShopUI:OnOpen()
    self:RefreshOffer()
end

function BPWidget_ShopUI:RefreshOffer()
    local Balance = Commerce.GetBalance()
    self.BalanceText:SetText(Balance and tostring(Balance) or "—")
    local Row, Price = GetOffer()
    self.ProductScroll:SetVisibility(Row and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
    local EmptyVisibility = Row and ESlateVisibility.Collapsed or ESlateVisibility.SelfHitTestInvisible
    self.EmptyText:SetVisibility(EmptyVisibility)
    for I = 0, 15 do
        self[string.format("Chest%02d", I)]:SetVisibility(EmptyVisibility)
    end
    self.OfferPrice = Price
    self.Card1BuyLabel:SetText(Price and tostring(Price) .. " 绿洲币" or "暂不可售")
    self.Card1Buy:SetIsEnabled(Price ~= nil)
end

function BPWidget_ShopUI:BuyCoinPack()
    if UGCGameSystem.IsServer() then return end
    local Row, Price = GetOffer()
    if not Price or Price ~= self.OfferPrice then
        self:RefreshOffer()
        return
    end
    Commerce.Buy(Row.ProductId, 1, "", "购买后自动到账，不受金钱翻倍影响")
end

function BPWidget_ShopUI:CloseShop()
    local PC = self:GetOwningPlayer()
    if UE.IsValid(PC) and UE.IsValid(PC.YXWidgetMangerComponent) then
        PC.YXWidgetMangerComponent:CloseCommerceShop()
    end
end

function BPWidget_ShopUI:OnClose()
    self:CloseShop()
end

function BPWidget_ShopUI:Destruct()
    self.CloseButton.OnClicked:Remove(self.CloseShop, self)
    self.Card1Buy.OnClicked:Remove(self.BuyCoinPack, self)
    Commerce.OnBuyResult:Remove(self.RefreshOffer, self)
    Commerce.OnProductsChanged:Remove(self.RefreshOffer, self)
    Commerce.OnObjectsChanged:Remove(self.RefreshOffer, self)
    self:CloseShop()
end

return BPWidget_ShopUI
