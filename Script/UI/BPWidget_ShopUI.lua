---@class BPWidget_ShopUI_C:UUserWidget
---@field BalanceText UTextBlock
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

local ResRow = "UI"
local CardResKey = "ShopCard"
local TabResKey = "ShopTab"
local GridColumns = 2
local PackEffect = "购买后直接到账"
local CoinNote = "不受金钱翻倍影响"
local UnavailableLabel = "暂不可售"
local BuyDescs = { Coin = "购买后自动到账，不受金钱翻倍影响" }
local PendingTimeout = 30
local PendingLabel = "处理中…"
local SuccessTip = "支付成功，等待到账"
local FailTip = "购买未完成"
local TimeoutTip = "购买结果待确认，请核对后再购买"

local function CardControl(CardWidget, Suffix)
    return CardWidget["Card1" .. Suffix]
end

local function IsSameProduct(A, B)
    local Left, Right = tonumber(A), tonumber(B)
    return Left ~= nil and Left == Right
end

local function MakeTabHandler(Entry)
    return function(Self) Self:SelectTab(Entry.TabID) end
end

local function MakeBuyHandler(Index)
    return function(Self) Self:BuyCard(Index) end
end

local function GetOffers(TabID)
    local Offers = {}
    if TabID == nil then return Offers end
    for _, Pack in ipairs(GameData.GetShopPacksByTab(TabID)) do
        local Row = Pack.Row
        local Rule = GameData.GetShopVoucher(Row.ItemID)
        local Price = Rule and Commerce.GetPrice(Row.ProductId) or nil
        Offers[#Offers + 1] = {
            Row = Row,
            Price = Price,
            Payable = Rule ~= nil and Price ~= nil,
            Category = Rule and Rule.Category,
        }
    end
    return Offers
end

function BPWidget_ShopUI:Construct()
    self.TabID = nil
    self.Cards = {}
    self.BuyHandlers = {}
    self.Offers = {}
    self.PendingOrder = nil
    self.CardClass = nil
    self.TabClass = nil
    self.bLoadingCardClass = false
    self.bLoadingTabClass = false
    self.bDestructed = false
    self.bDynamicTabs = false
    self.TabEntries = {}
    self:RemoveTabEntries()
    self.CloseButton.OnClicked:Add(self.CloseShop, self)
    Commerce.OnBuyResult:Add(self.OnBuyResult, self)
    Commerce.OnProductsChanged:Add(self.RefreshOffer, self)
    Commerce.OnObjectsChanged:Add(self.RefreshOffer, self)
    self:LoadTabClass()
    self:LoadCardClass()
end

function BPWidget_ShopUI:RemoveTabEntries()
    for _, Entry in ipairs(self.TabEntries or {}) do
        if UE.IsValid(Entry.Button) then
            Entry.Button.OnClicked:Remove(Entry.Handler, self)
        end
    end
    self.TabEntries = {}
end

function BPWidget_ShopUI:EnableDynamicTabs()
    if self.bDynamicTabs then return end
    self:RemoveTabEntries()
    if UE.IsValid(self.CategoryList) then
        self.CategoryList:ClearChildren()
    end
    self.bDynamicTabs = true
end

function BPWidget_ShopUI:LoadTabClass()
    if self.bLoadingTabClass or UE.IsValid(self.TabClass) then return end
    self.bLoadingTabClass = true
    YX_Res.GetAsync(ResRow, TabResKey, self.OnTabClassLoaded, self)
end

function BPWidget_ShopUI:OnTabClassLoaded(Class)
    if not UE.IsValid(self) or self.bDestructed then return end
    self.bLoadingTabClass = false
    if not UE.IsValid(Class) then
        ugcprint("[Shop] 页签类加载失败 " .. ResRow .. "/" .. TabResKey)
        return
    end
    self.TabClass = Class
    self:RefreshOffer()
end

function BPWidget_ShopUI:CreateTab(Index)
    local PC = self:GetOwningPlayer()
    if not UE.IsValid(PC) or not UE.IsValid(self.TabClass) then return nil end
    local TabWidget = UserWidget.NewWidgetObjectBP(PC, self.TabClass)
    if not UE.IsValid(TabWidget) then
        ugcprint("[Shop] 创建页签失败 Index=" .. tostring(Index))
        return nil
    end
    local Slot = self.CategoryList:AddChildToVerticalBox(TabWidget)
    if not Slot then
        ugcprint("[Shop] 添加页签失败 Index=" .. tostring(Index))
        TabWidget:RemoveFromParent()
        return nil
    end
    local Button = TabWidget.TabButton
    local Label = TabWidget.TabLabel
    if not UE.IsValid(Button) or not UE.IsValid(Label) then
        ugcprint("[Shop] 页签控件缺失 Index=" .. tostring(Index))
        TabWidget:RemoveFromParent()
        return nil
    end
    local Entry = { Widget = TabWidget, Button = Button, Label = Label }
    Entry.Handler = MakeTabHandler(Entry)
    Button.OnClicked:Add(Entry.Handler, self)
    self.TabEntries[Index] = Entry
    return Entry
end

function BPWidget_ShopUI:EnsureDynamicTabs(Catalog)
    self:EnableDynamicTabs()
    for Index = 1, #Catalog do
        local Entry = self.TabEntries[Index]
        if not Entry then
            Entry = self:CreateTab(Index)
        end
        if not Entry then break end
        local Tab = Catalog[Index]
        Entry.TabID = Tab.TabID
        Entry.Widget:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
        Entry.Label:SetText(Tab.Name)
    end
    for Index = #Catalog + 1, #self.TabEntries do
        local Entry = self.TabEntries[Index]
        if Entry and UE.IsValid(Entry.Widget) then
            Entry.Widget:SetVisibility(ESlateVisibility.Collapsed)
        end
    end
end

function BPWidget_ShopUI:RefreshTabs()
    local Catalog = GameData.GetShopCatalog()
    if UE.IsValid(self.TabClass) then
        self:EnsureDynamicTabs(Catalog)
    end
    local bFound = false
    for _, Tab in ipairs(Catalog) do
        if Tab.TabID == self.TabID then
            bFound = true
            break
        end
    end
    if not bFound then
        self.TabID = Catalog[1] and Catalog[1].TabID or nil
    end
    return Catalog
end

function BPWidget_ShopUI:LoadCardClass()
    if self.bLoadingCardClass or UE.IsValid(self.CardClass) then return end
    self.bLoadingCardClass = true
    YX_Res.GetAsync(ResRow, CardResKey, self.OnCardClassLoaded, self)
end

function BPWidget_ShopUI:OnCardClassLoaded(Class)
    if not UE.IsValid(self) or self.bDestructed then return end
    self.bLoadingCardClass = false
    if not UE.IsValid(Class) then
        ugcprint("[Shop] 商品卡类加载失败 " .. ResRow .. "/" .. CardResKey)
        return
    end
    self.CardClass = Class
    self:RefreshOffer()
end

function BPWidget_ShopUI:CreateCard(Index)
    local PC = self:GetOwningPlayer()
    if not UE.IsValid(PC) or not UE.IsValid(self.CardClass) then return nil end
    local CardWidget = UserWidget.NewWidgetObjectBP(PC, self.CardClass)
    if not UE.IsValid(CardWidget) then
        ugcprint("[Shop] 创建商品卡失败 Index=" .. tostring(Index))
        return nil
    end
    local GridSlot = self.ProductGrid:AddChildToUniformGrid(CardWidget)
    if not GridSlot then
        ugcprint("[Shop] 添加商品卡失败 Index=" .. tostring(Index))
        CardWidget:RemoveFromParent()
        return nil
    end
    GridSlot:SetRow(math.floor((Index - 1) / GridColumns))
    GridSlot:SetColumn((Index - 1) % GridColumns)
    local Handler = MakeBuyHandler(Index)
    self.BuyHandlers[Index] = Handler
    CardControl(CardWidget, "Buy").OnClicked:Add(Handler, self)
    self.Cards[Index] = CardWidget
    return CardWidget
end

function BPWidget_ShopUI:OnOpen()
    self.TabID = nil
    self:LoadTabClass()
    self:LoadCardClass()
    self:RefreshOffer()
    if UE.IsValid(self.ProductScroll) then
        self.ProductScroll:ScrollToStart()
    end
end

function BPWidget_ShopUI:SelectTab(TabID)
    if TabID == self.TabID then return end
    self.TabID = TabID
    ugcprint("[Shop] 切换分类 TabID=" .. tostring(TabID))
    self:RefreshOffer()
    if UE.IsValid(self.ProductScroll) then
        self.ProductScroll:ScrollToStart()
    end
end

function BPWidget_ShopUI:RefreshOffer()
    local Balance = Commerce.GetBalance()
    if UE.IsValid(self.BalanceText) then
        self.BalanceText:SetText(Balance and tostring(Balance) or "—")
    end
    self:RefreshTabs()
    local Offers = GetOffers(self.TabID)
    self.Offers = Offers
    local bHas = #Offers > 0
    self.ProductScroll:SetVisibility(bHas and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
    local EmptyVisibility = bHas and ESlateVisibility.Collapsed or ESlateVisibility.SelfHitTestInvisible
    self.EmptyText:SetVisibility(EmptyVisibility)
    for I = 0, 15 do
        self[string.format("Chest%02d", I)]:SetVisibility(EmptyVisibility)
    end
    local Count = 0
    local PendingProductID = self.PendingOrder and self.PendingOrder.ProductId
    if UE.IsValid(self.CardClass) then
        for Index, Offer in ipairs(Offers) do
            local CardWidget = self.Cards[Index]
            if not UE.IsValid(CardWidget) then
                CardWidget = self:CreateCard(Index)
            end
            if not UE.IsValid(CardWidget) then break end
            Count = Index
            CardWidget:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
            CardControl(CardWidget, "Name"):SetText(Offer.Row.ProductName or "")
            CardControl(CardWidget, "Effect"):SetText(PackEffect)
            CardControl(CardWidget, "Price"):SetText(Offer.Category == "Coin" and CoinNote or "")
            local bCanBuy = Offer.Payable and Offer.Price ~= nil
            local bThisPending = PendingProductID ~= nil and IsSameProduct(Offer.Row.ProductId, PendingProductID)
            CardControl(CardWidget, "BuyLabel"):SetText(bThisPending and PendingLabel
                or (bCanBuy and (tostring(Offer.Price) .. " 绿洲币") or UnavailableLabel))
            CardControl(CardWidget, "Buy"):SetIsEnabled(bCanBuy and PendingProductID == nil)
            local IconImage = CardControl(CardWidget, "Icon")
            if UE.IsValid(IconImage) then
                local Icon = GameData.LoadCommerceIcon(Offer.Row.ItemID)
                if Icon ~= nil and UE.IsValid(Icon) then
                    IconImage:SetBrushFromTexture(Icon, false)
                    IconImage:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
                else
                    IconImage:SetVisibility(ESlateVisibility.Collapsed)
                end
            end
        end
    end
    for Index = Count + 1, #self.Cards do
        local CardWidget = self.Cards[Index]
        if UE.IsValid(CardWidget) then
            CardWidget:SetVisibility(ESlateVisibility.Collapsed)
        end
    end
end

-- 下单前重新取当前分类与官方价，商品或价格与界面不一致就只刷新
function BPWidget_ShopUI:BuyCard(Index)
    if UGCGameSystem.IsServer() then return end
    if self.PendingOrder then return end
    local Shown = self.Offers and self.Offers[Index]
    local Offer = GetOffers(self.TabID)[Index]
    if not Shown or not Offer or Offer.Row.ProductId ~= Shown.Row.ProductId
        or not Offer.Payable or not Shown.Payable
        or Offer.Price == nil or Offer.Price ~= Shown.Price then
        ugcprint("[Shop] 下单前校验失败 Index=" .. tostring(Index))
        self:RefreshOffer()
        return
    end
    local Order = { ProductId = Offer.Row.ProductId }
    self.PendingOrder = Order
    self:RefreshOffer()
    local Ok, Promise = pcall(Commerce.Buy, Offer.Row.ProductId, 1, "", BuyDescs[Offer.Category] or "")
    if not Ok or Promise == nil then
        ugcprint("[Shop] 下单失败 ProductId=" .. tostring(Order.ProductId) .. " " .. tostring(Promise))
        self:FinishOrder(Order, FailTip)
        return
    end
    if self.PendingOrder ~= Order then return end
    Order.Timer = UGCTimerUtility.CreateLuaTimer(PendingTimeout, function()
        self:OnOrderTimeout(Order)
    end, false)
    local Bound, BindError = pcall(function()
        Promise:Then(function(Result)
            if not UE.IsValid(self) or self.bDestructed or self.PendingOrder ~= Order then return end
            local UI = Result and Result:Get()
            if not UE.IsValid(UI) or not UI.ConfirmationOperationDelegate then return end
            UI.ConfirmationOperationDelegate:Add(function(_, Value)
                if not UE.IsValid(self) or self.bDestructed or self.PendingOrder ~= Order then return end
                if Value == false then
                    self:FinishOrder(Order, FailTip)
                end
            end, self)
        end)
        if Promise.Else then
            Promise:Else(function()
                self:FinishOrder(Order, FailTip)
            end)
        end
    end)
    if not Bound then
        ugcprint("[Shop] 绑定购买回调失败 " .. tostring(BindError))
    end
end

function BPWidget_ShopUI:OnOrderTimeout(Order)
    if not UE.IsValid(self) or self.bDestructed or self.PendingOrder ~= Order then return end
    Order.Timer = nil
    ugcprint("[Shop] 购买超时 ProductId=" .. tostring(Order.ProductId))
    self:FinishOrder(Order, TimeoutTip)
end

function BPWidget_ShopUI:FinishOrder(Order, TipText)
    if not Order or self.PendingOrder ~= Order then return end
    self.PendingOrder = nil
    if Order.Timer then
        UGCTimerUtility.RemoveLuaTimer(Order.Timer)
        Order.Timer = nil
    end
    if not UE.IsValid(self) or self.bDestructed then return end
    ugcprint("[Shop] 购买结束 ProductId=" .. tostring(Order.ProductId) .. " 提示=" .. tostring(TipText))
    self:RefreshOffer()
    self:ShowTip(TipText)
end

function BPWidget_ShopUI:ShowTip(Text)
    local PC = self:GetOwningPlayer()
    if UE.IsValid(PC) and UE.IsValid(PC.YXWidgetMangerComponent) then
        PC.YXWidgetMangerComponent:ShowTipsUI(Text)
    end
end

function BPWidget_ShopUI:OnBuyResult(Success, PlayerKey, CommodityID, Count, UID, ProductID)
    if UGCGameSystem.IsServer() then return end
    local Order = self.PendingOrder
    if Order and PlayerKey == UGCGameSystem.GetLocalPlayerKey()
        and IsSameProduct(ProductID, Order.ProductId) then
        self:FinishOrder(Order, Success == true and SuccessTip or FailTip)
        return
    end
    self:RefreshOffer()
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
    self.bDestructed = true
    self.bLoadingCardClass = false
    self.bLoadingTabClass = false
    if self.PendingOrder then
        if self.PendingOrder.Timer then
            UGCTimerUtility.RemoveLuaTimer(self.PendingOrder.Timer)
            self.PendingOrder.Timer = nil
        end
        self.PendingOrder = nil
    end
    self.CloseButton.OnClicked:Remove(self.CloseShop, self)
    self:RemoveTabEntries()
    for Index, CardWidget in ipairs(self.Cards or {}) do
        local Handler = self.BuyHandlers and self.BuyHandlers[Index]
        if Handler and UE.IsValid(CardWidget) and UE.IsValid(CardControl(CardWidget, "Buy")) then
            CardControl(CardWidget, "Buy").OnClicked:Remove(Handler, self)
        end
        if UE.IsValid(CardWidget) then CardWidget:RemoveFromParent() end
    end
    self.Cards, self.BuyHandlers, self.Offers = {}, {}, {}
    Commerce.OnBuyResult:Remove(self.OnBuyResult, self)
    Commerce.OnProductsChanged:Remove(self.RefreshOffer, self)
    Commerce.OnObjectsChanged:Remove(self.RefreshOffer, self)
    self:CloseShop()
end

return BPWidget_ShopUI
