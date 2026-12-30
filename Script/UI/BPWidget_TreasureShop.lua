---@class BPWidget_TreasureShop_C:UUserWidget
---@field Button_Cancel UButton
---@field Button_Close UButton
---@field Button_OriginalTreasure UButton
---@field Button_Sell UButton
---@field Button_Shop UButton
---@field Button_Treasure UButton
---@field CanvasPanel_Detail UCanvasPanel
---@field CanvasPanel_OriginalTreasure UCanvasPanel
---@field CanvasPanel_OriginalTreasureEmpty UCanvasPanel
---@field CanvasPanel_Treasure UCanvasPanel
---@field CanvasPanel_TreasureEmpty UCanvasPanel
---@field Image_Accent UImage
---@field Image_DetailFrame UImage
---@field Image_DetailIcon UImage
---@field Image_Frame UImage
---@field Image_OriginalTreasureLeft UImage
---@field Image_OriginalTreasureRight UImage
---@field Image_OriginalTreasureSelected UImage
---@field Image_PopupBody UImage
---@field Image_PopupEdge UImage
---@field Image_PopupLine UImage
---@field Image_TreasureLeft UImage
---@field Image_TreasureRight UImage
---@field Image_TreasureSelected UImage
---@field Image_Well UImage
---@field ScrollBox_OriginalTreasure UScrollBox
---@field ScrollBox_Treasure UScrollBox
---@field TextBlock_DetailMissing UTextBlock
---@field TextBlock_DetailName UTextBlock
---@field TextBlock_DetailScale UTextBlock
---@field TextBlock_Sell UTextBlock
---@field TextBlock_Shop UTextBlock
---@field TextBlock_Title UTextBlock
---@field WrapBox_OriginalTreasure UWrapBox
---@field WrapBox_Treasure UWrapBox
--Edit Below--
local BPWidget_TreasureShop = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local TreasureTablePath = GameData.TreasureTablePath
local ItemClassPath = "Asset/UI/BPWidget_TreasureShopItem.BPWidget_TreasureShopItem_C"

--- 初始化宝物商店。
--- 执行端：仅客户端
function BPWidget_TreasureShop:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Close.OnClicked:Add(self.CloseShop, self)
    self.Button_Shop.OnClicked:Add(self.ReturnToBag, self)
    self.Button_OriginalTreasure.OnClicked:Add(self.ShowOriginalTreasure, self)
    self.Button_Treasure.OnClicked:Add(self.ShowTreasure, self)
    self.Button_Cancel.OnClicked:Add(self.HideDetail, self)
    self.Button_Sell.OnClicked:Add(self.SellSelected, self)
    self:PreloadItemClass()
end

--- 清理商店界面绑定。
--- 执行端：仅客户端
function BPWidget_TreasureShop:Destruct()
    if UGCGameSystem.IsServer() then return end
    self:OnClose()
    self.Button_Close.OnClicked:Remove(self.CloseShop, self)
    self.Button_Shop.OnClicked:Remove(self.ReturnToBag, self)
    self.Button_OriginalTreasure.OnClicked:Remove(self.ShowOriginalTreasure, self)
    self.Button_Treasure.OnClicked:Remove(self.ShowTreasure, self)
    self.Button_Cancel.OnClicked:Remove(self.HideDetail, self)
    self.Button_Sell.OnClicked:Remove(self.SellSelected, self)
end

--- 关闭宝物商店。
--- 执行端：仅客户端
function BPWidget_TreasureShop:CloseShop()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local Manager = UE.IsValid(PC) and PC.YXWidgetMangerComponent
    if Manager and UE.IsValid(Manager) and Manager:GetWidgetWithName("Shop", false) == self then
        Manager:CloseUIByName("Shop")
    else
        self:RemoveFromParent()
    end
end

--- 从商店返回背包。
--- 执行端：仅客户端
function BPWidget_TreasureShop:ReturnToBag()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or not UE.IsValid(PC.YXWidgetMangerComponent) then return end
    self:CloseShop()
    PC.YXWidgetMangerComponent:ShowUIByName("TreasureBag")
end

--- 打开商店并刷新物品。
--- 执行端：仅客户端
function BPWidget_TreasureShop:OnOpen()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    self:OnClose()
    self.OriginalTreasureBagChanged = PC:GetOriginalTreasureBagChanged()
    self.OriginalTreasureBagChanged:Add(self.RefreshOriginalTreasureBag, self)
    self:RefreshOriginalTreasureBag(PC.OriginalTreasureBag)
    self:ShowOriginalTreasure()
    self:RefreshActionButtons()
    self.TrapHoldChanged = PC:GetTrapHoldChanged()
    self.TrapHoldChanged:Add(self.RefreshActionButtons, self)
end

--- 关闭商店时清理状态。
--- 执行端：仅客户端
function BPWidget_TreasureShop:OnClose()
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    local PC = UGCGameSystem.GetLocalPlayerController()
    if UE.IsValid(PC) and PC.TreasureBagView == self then PC.TreasureBagView = nil end
    self.PendingTreasure = nil
    if self.TrapHoldChanged then
        self.TrapHoldChanged:Remove(self.RefreshActionButtons, self)
        self.TrapHoldChanged = nil
    end
    if self.OriginalTreasureBagChanged then
        self.OriginalTreasureBagChanged:Remove(self.RefreshOriginalTreasureBag, self)
        self.OriginalTreasureBagChanged = nil
    end
end

--- 预加载商店条目类。
--- 执行端：仅客户端
function BPWidget_TreasureShop:PreloadItemClass()
    if UGCGameSystem.IsServer() or self.bLoadingItems or UE.IsValid(self.ItemClass) then return end
    self.bLoadingItems = true
    local bAccepted = UGCObjectUtility.AsyncLoadClass(UGCGameSystem.GetUGCResourcesFullPath(ItemClassPath), function(Class)
        if not UE.IsValid(self) then return end
        self.bLoadingItems = false
        if not UE.IsValid(Class) then
            ugcprint("[BPWidget_TreasureShop] 格子预加载失败 " .. ItemClassPath)
            return
        end
        self.ItemClass = Class
    end, nil)
    if not bAccepted then self.bLoadingItems = false end
end

--- 更新原始宝物出售列表。
--- 执行端：仅客户端
---@param Items table 宝物记录列表
function BPWidget_TreasureShop:RefreshOriginalTreasureBag(Items)
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    -- 同步表可能原地变化，格子只缓存公开字段的副本。
    local Rows = {}
    for Slot, Item in ipairs(Items or {}) do
        Rows[#Rows + 1] = { BagSlot = Slot, TypeID = tonumber(Item.TypeID), Scale = Item.Scale }
    end
    self:ApplyRows(true, Rows)
end

--- 切换到原始宝物页。
--- 执行端：仅客户端
function BPWidget_TreasureShop:ShowOriginalTreasure()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) or self.bOriginalTreasureTab then return end
    self:SelectTab(true)
end

--- 显示成品出售列表。
--- 执行端：仅客户端
---@param bForceRefresh boolean|nil 是否跳过缓存重新请求列表
function BPWidget_TreasureShop:ShowTreasure(bForceRefresh)
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    local bSwitching = self.bOriginalTreasureTab ~= false
    local Pending = self.PendingTreasure
    local Now = UGCGameSystem.GetTimeSeconds(PC)
    -- 切回宝物页时沿用在途请求。出售成功强制刷新，长时间未收到响应允许重试。
    if not bForceRefresh then
        if not Pending and not bSwitching then return end
        if Pending and Now - Pending.LastProgress < GameData.TreasurePageTimeout then
            if bSwitching then self:SelectTab(false) end
            return
        end
    end
    PC.TreasureBagView = self
    PC.TreasureRequestSerial = (PC.TreasureRequestSerial or 0) % 2147483647 + 1
    self.PendingTreasure = {
        Request = PC.TreasureRequestSerial, NextSlot = 1, Rows = {}, HeldSlot = 0, LastProgress = Now,
    }
    if bSwitching then self:SelectTab(false) end
    if self.Selection then self:RefreshSelection() end
    UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_RequestTreasurePage", PC.TreasureRequestSerial, 1)
end

-- 沿用控制器的分页协议，出售时提交服务端原始格子号。
--- 接收成品分页。
--- 执行端：仅客户端
---@param Request number 客户端请求序号
---@param First number 本页起始槽位
---@param NextSlot number 下一页起始槽位
---@param Rows table 宝物展示条目列表
function BPWidget_TreasureShop:ReceiveTreasurePage(Request, First, NextSlot, Rows)
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local Pending = self.PendingTreasure
    if not Pending or Pending.Request ~= Request or Pending.NextSlot ~= First then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or PC.TreasureBagView ~= self then return end
    Pending.NextSlot = NextSlot
    Pending.LastProgress = UGCGameSystem.GetTimeSeconds(PC)
    for Row in string.gmatch(Rows or "", "[^;]+") do
        local Slot, TypeID, Scale, Variant, MutationMask, Held = string.match(Row, "^(%d+),(%d+),([^,]+),(%d+),(%d+),([01])$")
        local Hidden, TraitMask = GameData.DecodeTreasureVariant(Variant)
        if Slot then
            if Held == "1" then Pending.HeldSlot = tonumber(Slot) end
            Pending.Rows[#Pending.Rows + 1] = {
                BagSlot = tonumber(Slot), TypeID = tonumber(TypeID), Scale = tonumber(Scale), Hidden = Hidden, TraitMask = TraitMask, MutationMask = tonumber(MutationMask),
            }
        end
    end
    if NextSlot > 0 then
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_RequestTreasurePage", Request, NextSlot)
        return
    end
    self.PendingTreasure = nil
    self.HeldTreasureSlot = Pending.HeldSlot
    self:ApplyRows(false, Pending.Rows)
end

--- 切换出售分类。
--- 执行端：仅客户端
---@param bOriginalTreasure boolean 是否为原始宝物
function BPWidget_TreasureShop:SelectTab(bOriginalTreasure)
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    local V = ESlateVisibility
    self.bOriginalTreasureTab = bOriginalTreasure
    self.CanvasPanel_OriginalTreasure:SetVisibility(bOriginalTreasure and V.SelfHitTestInvisible or V.Collapsed)
    self.CanvasPanel_Treasure:SetVisibility(bOriginalTreasure and V.Collapsed or V.SelfHitTestInvisible)
    self.Image_OriginalTreasureSelected:SetVisibility(bOriginalTreasure and V.HitTestInvisible or V.Collapsed)
    self.Image_TreasureSelected:SetVisibility(bOriginalTreasure and V.Collapsed or V.HitTestInvisible)
    self:RefreshEmptyState()
end

--- 创建出售条目。
--- 执行端：仅客户端
---@param WrapBox UWrapBox 出售条目容器
---@return BPWidget_TreasureShopItem_C|nil 新建的条目控件
function BPWidget_TreasureShop:CreateItem(WrapBox)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    if not UE.IsValid(self.ItemClass) then
        self.ItemClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(ItemClassPath))
    end
    if not UE.IsValid(self.ItemClass) then
        ugcprint("[BPWidget_TreasureShop] 加载物品控件失败 " .. ItemClassPath)
        return
    end
    local Item = UserWidget.NewWidgetObjectBP(PC, self.ItemClass)
    if not UE.IsValid(Item) then return end
    if not WrapBox:AddChildWrapBox(Item) then return end
    return Item
end

--- 比较商店展示记录。
--- 执行端：仅客户端
---@param A table|nil 待比较的第一条宝物记录
---@param B table|nil 待比较的第二条宝物记录
---@return boolean 两条记录的显示数据是否一致
function BPWidget_TreasureShop.SameRow(A, B)
    return A ~= nil and B ~= nil and A.BagSlot == B.BagSlot and A.TypeID == B.TypeID
        and A.Scale == B.Scale and A.Hidden == B.Hidden and A.TraitMask == B.TraitMask and A.MutationMask == B.MutationMask
end

-- 两个页签分别复用格子。只有列表增长超过历史最大长度时才创建新控件。
--- 按分类更新出售条目。
--- 执行端：仅客户端
---@param bOriginal boolean 是否为原始宝物
---@param Rows table 宝物展示条目列表
function BPWidget_TreasureShop:ApplyRows(bOriginal, Rows)
    if UGCGameSystem.IsServer() then return end
    self.OriginalSlots = self.OriginalSlots or {}
    self.TreasureSlots = self.TreasureSlots or {}
    local Slots = bOriginal and self.OriginalSlots or self.TreasureSlots
    local Wrap = bOriginal and self.WrapBox_OriginalTreasure or self.WrapBox_Treasure
    local Index = #Rows > 0 and GameData.GetTreasureIndex(TreasureTablePath)
    local Count = 0
    local Choice = self.bOriginalTreasureTab == bOriginal and self.Selection
    local SelectedRow
    for _, Row in ipairs(Rows) do
        local Config = GameData.GetCoffinConfig(Row.TypeID) or (Index and Index.ByType[Row.TypeID])
        if Config then
            local Item = Slots[Count + 1] or self:CreateItem(Wrap)
            if not UE.IsValid(Item) then break end
            Count = Count + 1
            Slots[Count] = Item
            if not BPWidget_TreasureShop.SameRow(Item.ItemData, Row) then
                local Icon = GameData.GetBagIcon(Row.TypeID, Config, bOriginal, Row.Hidden)
                Item:SetItem(Row, Config, self, Row.BagSlot, Icon, bOriginal)
            end
            if Choice and BPWidget_TreasureShop.SameRow(Choice.Data, Row) then SelectedRow = Row end
        else
            ugcprint("[BPWidget_TreasureShop] 未找到宝物配置 TypeID=" .. tostring(Row.TypeID))
        end
    end
    for Position = Count + 1, #Slots do
        local Item = Slots[Position]
        if Item.ItemData then Item:ClearItem() end
    end
    if bOriginal then self.OriginalCount = Count else self.TreasureCount = Count end
    self:RefreshEmptyState()
    if not Choice then return end
    if not SelectedRow then
        self:HideDetail()
        return
    end
    Choice.Data = SelectedRow
    if bOriginal then
        local PC = UGCGameSystem.GetLocalPlayerController()
        if not UE.IsValid(PC) then self:HideDetail() return end
        Choice.Held = PC.HeldOriginalTreasureSlot or 0
    else
        Choice.Held = self.HeldTreasureSlot
    end
    self:RefreshSelection()
end

--- 刷新空列表提示。
--- 执行端：仅客户端
function BPWidget_TreasureShop:RefreshEmptyState()
    if UGCGameSystem.IsServer() then return end
    local V = ESlateVisibility
    self.CanvasPanel_OriginalTreasureEmpty:SetVisibility(self.OriginalCount == 0
        and V.HitTestInvisible or V.Collapsed)
    self.CanvasPanel_TreasureEmpty:SetVisibility(self.TreasureCount == 0
        and V.HitTestInvisible or V.Collapsed)
end

--- 展示待售宝物详情。
--- 执行端：仅客户端
---@param Data table 宝物数据条目
---@param Config table 宝物配置行
---@param Position number 宝物背包槽位序号
---@param Icon UObject|nil 宝物图标资源
function BPWidget_TreasureShop:ShowDetail(Data, Config, Position, Icon)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    local V = ESlateVisibility
    local bHasIcon = UE.IsValid(Icon)
    if bHasIcon then self.Image_DetailIcon:SetBrushFromTexture(Icon, false) end
    self.Image_DetailIcon:SetVisibility(bHasIcon and V.HitTestInvisible or V.Collapsed)
    self.TextBlock_DetailMissing:SetVisibility(bHasIcon and V.Collapsed or V.HitTestInvisible)
    self.TextBlock_DetailName:SetText(GameData.TreasureDisplayName(Config, Data))
    local Held = self.bOriginalTreasureTab and (PC.HeldOriginalTreasureSlot or 0) or (self.HeldTreasureSlot or 0)
    self.Selection = { Position = Position, Data = Data, Held = Held, Config = Config }
    self:RefreshSelection()
    self.CanvasPanel_Detail:SetVisibility(V.Visible)
end

--- 隐藏待售宝物详情。
--- 执行端：仅客户端
function BPWidget_TreasureShop:HideDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self.Selection = nil
    self.CanvasPanel_Detail:SetVisibility(ESlateVisibility.Collapsed)
end

--- 刷新出售操作按钮。
--- 执行端：仅客户端
function BPWidget_TreasureShop:RefreshActionButtons()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local bCanUse = UE.IsValid(PC) and not PC:IsTrapped()
    self.Button_Sell:SetVisibility(bCanUse and ESlateVisibility.Visible or ESlateVisibility.Collapsed)
end

--- 更新选中宝物的显示。
--- 执行端：仅客户端
function BPWidget_TreasureShop:RefreshSelection()
    if UGCGameSystem.IsServer() then return end
    local Choice = self.Selection
    local Price = GameData.GetBagSalePrice(Choice.Data.TypeID, self.bOriginalTreasureTab)
    Choice.Price = Price
    local bCanSell = Choice.Position ~= nil and Choice.Held < Choice.Position and Price ~= nil
    local bRefreshing = not self.bOriginalTreasureTab and self.PendingTreasure ~= nil
    self.Button_Sell:SetIsEnabled(bCanSell and not bRefreshing)
    self.TextBlock_Sell:SetText(bRefreshing and "刷新中" or (bCanSell and "确认出售" or "暂不可出售"))
    local Info = "该物品暂不可出售"
    if Choice.Position and Choice.Held >= Choice.Position then
        Info = "请先返回背包收回手持物"
    elseif bCanSell and GameData.IsCoffin(Choice.Data.TypeID) then
        Info = string.format("售价 %s 金币", GameData.FormatCoins(Price))
    elseif bCanSell then
        Info = string.format("缩放 %.2f    售价 %s 金币", Choice.Data.Scale, GameData.FormatCoins(Price))
    end
    self.TextBlock_DetailScale:SetText(Info)
end

--- 请求出售选中宝物。
--- 执行端：仅客户端
function BPWidget_TreasureShop:SellSelected()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    if not self.bOriginalTreasureTab and self.PendingTreasure then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local Choice = self.Selection
    if not Choice or not Choice.Price or not Choice.Position
        or Choice.Held >= Choice.Position or not UE.IsValid(PC) or PC:IsTrapped() then return end
    self:HideDetail()
    PC.SaleRequest = (PC.SaleRequest or 0) + 1
    UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_SellTreasure", PC.SaleRequest, self.bOriginalTreasureTab,
        Choice.Position, Choice.Data.TypeID, Choice.Data.Scale, self.bOriginalTreasureTab and 0 or GameData.TreasureVariant(Choice.Data), Choice.Data.MutationMask or 0)
end

return BPWidget_TreasureShop
