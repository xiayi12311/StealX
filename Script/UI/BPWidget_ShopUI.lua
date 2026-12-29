---@class BPWidget_ShopUI_C:UUserWidget
---@field BalanceText UTextBlock
---@field CoinTab UButton
---@field SpeedTab UButton
---@field StrengthTab UButton
---@field Card1Size USizeBox
---@field Card1Name UTextBlock
---@field Card1Effect UTextBlock
---@field Card1Price UTextBlock
---@field Card1Buy UButton
---@field Card1BuyLabel UTextBlock
---@field Card2Size USizeBox
---@field Card2Name UTextBlock
---@field Card2Effect UTextBlock
---@field Card2Price UTextBlock
---@field Card2Buy UButton
---@field Card2BuyLabel UTextBlock
---@field Card3Size USizeBox
---@field Card3Name UTextBlock
---@field Card3Effect UTextBlock
---@field Card3Price UTextBlock
---@field Card3Buy UButton
---@field Card3BuyLabel UTextBlock
---@field Card4Size USizeBox
---@field Card4Name UTextBlock
---@field Card4Effect UTextBlock
---@field Card4Price UTextBlock
---@field Card4Buy UButton
---@field Card4BuyLabel UTextBlock
---@field Card5Size USizeBox
---@field Card5Name UTextBlock
---@field Card5Effect UTextBlock
---@field Card5Price UTextBlock
---@field Card5Buy UButton
---@field Card5BuyLabel UTextBlock
---@field Card6Size USizeBox
---@field Card6Name UTextBlock
---@field Card6Effect UTextBlock
---@field Card6Price UTextBlock
---@field Card6Buy UButton
---@field Card6BuyLabel UTextBlock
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

local MaxCards = 6
local DefaultCategory = "Coin"
local BuyDescs = { Coin = "购买后自动到账，不受金钱翻倍影响" }
local PackEffect = "购买后直接到账"

local function Card(Widget, Index, Suffix)
    return Widget[string.format("Card%d%s", Index, Suffix)]
end

-- 分类可能多于现有页签控件，取不到就跳过绑定
local function GetTab(Widget, Category)
    local Ok, Tab = pcall(function() return Widget[Category .. "Tab"] end)
    if Ok then return Tab end
end

local function MakeTabHandler(Category)
    return function(Self) Self:SelectCategory(Category) end
end

local function MakeBuyHandler(Index)
    return function(Self) Self:BuyCard(Index) end
end

-- 只放行在售的绿洲币商品，价格取官方折后价
local function GetOffers(Category)
    local Offers = {}
    for _, Pack in ipairs(GameData.GetShopPacks(Category)) do
        local Row = Pack.Row
        if Row.AvailableForSale == EAvailableForSale.PermanentSale
            and Row.CurrencyType == ECurrencyType.OasisCoin and Row.StoreId == EStoreId.InGame then
            Offers[#Offers + 1] = { Row = Row, Price = Commerce.GetPrice(Row.ProductId) }
        end
    end
    return Offers
end

function BPWidget_ShopUI:Construct()
    self.Category = DefaultCategory
    -- 2..6 卡沿用第 1 卡布局，避免长说明文字压到购买按钮
    for Index = 2, MaxCards do
        for _, Suffix in ipairs({ "Name", "Effect", "Price", "Buy" }) do
            local SourceSlot = Card(self, 1, Suffix).Slot
            local TargetSlot = Card(self, Index, Suffix).Slot
            if SourceSlot and TargetSlot then
                TargetSlot:SetLayout(SourceSlot:GetLayout())
            end
        end
    end
    -- 金币卡说明是设计器静态文本，切走分类后靠它还原
    self.CoinTexts = {}
    for _, Suffix in ipairs({ "Effect", "Price" }) do
        self.CoinTexts[Suffix] = Card(self, 1, Suffix):GetText()
    end
    self.TabHandlers = {}
    for _, Category in ipairs(GameData.ShopPackCategories or {}) do
        local Tab = GetTab(self, Category)
        if Tab then
            self.TabHandlers[Category] = { Tab = Tab, Handler = MakeTabHandler(Category) }
            Tab.OnClicked:Add(self.TabHandlers[Category].Handler, self)
        end
    end
    self.BuyHandlers = {}
    for Index = 1, MaxCards do
        self.BuyHandlers[Index] = MakeBuyHandler(Index)
        Card(self, Index, "Buy").OnClicked:Add(self.BuyHandlers[Index], self)
    end
    self.CloseButton.OnClicked:Add(self.CloseShop, self)
    Commerce.OnBuyResult:Add(self.RefreshOffer, self)
    Commerce.OnProductsChanged:Add(self.RefreshOffer, self)
    Commerce.OnObjectsChanged:Add(self.RefreshOffer, self)
end

function BPWidget_ShopUI:OnOpen()
    self.Category = DefaultCategory
    self:RefreshOffer()
end

function BPWidget_ShopUI:SelectCategory(Category)
    if Category == self.Category then return end
    self.Category = Category
    ugcprint("[Shop] 切换分类 " .. tostring(Category))
    self:RefreshOffer()
end

function BPWidget_ShopUI:RefreshOffer()
    local Balance = Commerce.GetBalance()
    self.BalanceText:SetText(Balance and tostring(Balance) or "—")
    local Offers = GetOffers(self.Category)
    self.Offers = Offers
    local bHas = #Offers > 0
    self.ProductScroll:SetVisibility(bHas and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
    local EmptyVisibility = bHas and ESlateVisibility.Collapsed or ESlateVisibility.SelfHitTestInvisible
    self.EmptyText:SetVisibility(EmptyVisibility)
    for I = 0, 15 do
        self[string.format("Chest%02d", I)]:SetVisibility(EmptyVisibility)
    end
    for Index = 1, MaxCards do
        local Offer = Offers[Index]
        Card(self, Index, "Size"):SetVisibility(Offer and ESlateVisibility.SelfHitTestInvisible or ESlateVisibility.Collapsed)
        if Offer then
            Card(self, Index, "Name"):SetText(Offer.Row.ProductName)
            if self.Category ~= DefaultCategory then
                Card(self, Index, "Effect"):SetText(PackEffect)
                Card(self, Index, "Price"):SetText("")
            else
                for Suffix, Text in pairs(self.CoinTexts) do
                    if Text then Card(self, Index, Suffix):SetText(Text) end
                end
            end
            Card(self, Index, "BuyLabel"):SetText(Offer.Price and tostring(Offer.Price) .. " 绿洲币" or "暂不可售")
            Card(self, Index, "Buy"):SetIsEnabled(Offer.Price ~= nil)
        end
    end
end

-- 下单前重新取当前分类与官方价，商品或价格与界面不一致就只刷新
function BPWidget_ShopUI:BuyCard(Index)
    if UGCGameSystem.IsServer() then return end
    local Shown = self.Offers and self.Offers[Index]
    local Offer = GetOffers(self.Category)[Index]
    if not Shown or not Offer or Offer.Row.ProductId ~= Shown.Row.ProductId
        or Offer.Price == nil or Offer.Price ~= Shown.Price then
        ugcprint("[Shop] 下单前校验失败 Index=" .. tostring(Index))
        self:RefreshOffer()
        return
    end
    Commerce.Buy(Offer.Row.ProductId, 1, "", BuyDescs[self.Category] or "")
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
    for _, Entry in pairs(self.TabHandlers or {}) do
        Entry.Tab.OnClicked:Remove(Entry.Handler, self)
    end
    for Index = 1, MaxCards do
        local Handler = self.BuyHandlers and self.BuyHandlers[Index]
        if Handler then Card(self, Index, "Buy").OnClicked:Remove(Handler, self) end
    end
    Commerce.OnBuyResult:Remove(self.RefreshOffer, self)
    Commerce.OnProductsChanged:Remove(self.RefreshOffer, self)
    Commerce.OnObjectsChanged:Remove(self.RefreshOffer, self)
    self:CloseShop()
end

return BPWidget_ShopUI
