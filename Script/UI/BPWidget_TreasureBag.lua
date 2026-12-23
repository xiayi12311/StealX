---@class BPWidget_TreasureBag_C:UUserWidget
---@field Button_Cancel UButton
---@field Button_Carry UButton
---@field Button_Close UButton
---@field Button_OriginalTreasure UButton
---@field Button_Return UButton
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
---@field TextBlock_Capacity UTextBlock
---@field TextBlock_Carry UTextBlock
---@field Button_QuickBar UButton
---@field TextBlock_DetailMissing UTextBlock
---@field TextBlock_DetailName UTextBlock
---@field TextBlock_DetailScale UTextBlock
---@field TextBlock_Return UTextBlock
---@field TextBlock_Shop UTextBlock
---@field TextBlock_Title UTextBlock
---@field WidgetSwitcher_Treasure UWidgetSwitcher
---@field WrapBox_OriginalTreasure UWrapBox
---@field WrapBox_Treasure UWrapBox
--Edit Below--
local BPWidget_TreasureBag = { MenuName = "TreasureBag", OtherMenuName = "Shop" }
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local TreasureTablePath = GameData.TreasureTablePath
local ItemClassPath = "Asset/UI/BPWidget_TreasureBagItem.BPWidget_TreasureBagItem_C"
function BPWidget_TreasureBag:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_OriginalTreasure.OnClicked:Add(self.ShowOriginalTreasure, self)
    self.Button_Treasure.OnClicked:Add(self.ShowTreasure, self)
    self.Button_Close.OnClicked:Add(self.CloseMenu, self)
    self.Button_Cancel.OnClicked:Add(self.HideDetail, self)
    self.Button_Shop.OnClicked:Add(self.SwitchMenu, self)
    self.CanvasPanel_OriginalTreasureEmpty:SetVisibility(ESlateVisibility.Collapsed)
    self.CanvasPanel_TreasureEmpty:SetVisibility(ESlateVisibility.Collapsed)
    self:BindActions()
    self:PreloadItemClass()
end

function BPWidget_TreasureBag:PreloadItemClass()
    if UGCGameSystem.IsServer() or self.bLoadingItems then return end
    if UE.IsValid(self.ItemClass) then
        self:PrepareSlots()
        return
    end
    self.bLoadingItems = true
    local Path = UGCGameSystem.GetUGCResourcesFullPath(ItemClassPath)
    local function Loaded(Class)
        if not UE.IsValid(self) then return end
        self.bLoadingItems = false
        if not UE.IsValid(Class) then
            ugcprint("[BPWidget_TreasureBag] 格子预加载失败 " .. ItemClassPath)
            return
        end
        self.ItemClass = Class
        self:PrepareSlots()
    end
    local bAccepted = UGCObjectUtility.AsyncLoadClass(Path, Loaded, nil)
    if not bAccepted and self.bLoadingItems then Loaded(UE.LoadClass(Path)) end
end

function BPWidget_TreasureBag:PrepareSlots()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    self.OriginalRows = self.OriginalRows or {}
    self.TreasureRows = self.TreasureRows or {}
    self.OriginalSlots = self.OriginalSlots or {}
    self.TreasureSlots = self.TreasureSlots or {}
    for _, bOriginal in ipairs({ true, false }) do
        local Slots = bOriginal and self.OriginalSlots or self.TreasureSlots
        local Wrap = bOriginal and self.WrapBox_OriginalTreasure or self.WrapBox_Treasure
        local Capacity = bOriginal and GameData.OriginalTreasureBagCapacity or GameData.TreasureBagCapacity
        for Position = #Slots + 1, Capacity do
            local Item = UserWidget.NewWidgetObjectBP(PC, self.ItemClass)
            if not UE.IsValid(Item) or not Wrap:AddChildWrapBox(Item) then
                ugcprint("[BPWidget_TreasureBag] 创建格子失败 Original=" .. tostring(bOriginal) .. " Position=" .. Position)
                return
            end
            Item:ClearItem()
            Slots[Position] = Item
        end
    end
    self.bSlotsReady = true
    -- 打开界面或收到分页响应可能早于异步加载完成。
    self:FillSlots(true)
    self:FillSlots(false)
end

function BPWidget_TreasureBag:BindActions()
    if UGCGameSystem.IsServer() then return end
    self.Button_QuickBar.OnClicked:Add(self.PinSelection, self)
    self.Button_Carry.OnClicked:Add(self.CarrySelected, self)
    self.Button_Return.OnClicked:Add(self.ReturnHeld, self)
end
function BPWidget_TreasureBag:OnOpen()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    self:OnClose()
    local Component = PC.YXQuickBarComponent
    self.QuickBarView = UE.IsValid(Component) and Component.View or nil
    if UE.IsValid(self.QuickBarView) then self.QuickBarView:OnBagVisibility(self) end
    if not self.bSlotsReady then self:PreloadItemClass() end
    self.OriginalTreasureBagChanged = PC:GetOriginalTreasureBagChanged()
    self.OriginalTreasureBagChanged:Add(self.RefreshOriginalTreasureBag, self)
    self:RefreshOriginalTreasureBag(PC.OriginalTreasureBag)
    self.MutationSelection = PC.PendingMutationSelection
    PC.PendingMutationSelection = nil
    if self.MutationSelection then
        self.TreasureRows, self.TreasureUsed = {}, nil
        self.HeldTreasureSlot, self.HeldTreasureData = 0, nil
        self:FillSlots(false)
        self.NormalTitle = self.TextBlock_Title:GetText()
        self.TextBlock_Title:SetText(self.MutationSelection.Row.MutationName .. "  选择鉴定中的宝物")
        self.Button_OriginalTreasure:SetIsEnabled(false)
        self.Button_Shop:SetIsEnabled(false)
        self:ShowTreasure(true)
    else
        self:ShowOriginalTreasure()
    end
    self:RefreshActionButtons()
    self.TrapHoldChanged = PC:GetTrapHoldChanged()
    self.TrapHoldChanged:Add(self.RefreshActionButtons, self)
end
function BPWidget_TreasureBag:OnClose()
    if UGCGameSystem.IsServer() then return end
    if self.MutationSelection then
        self.MutationSelection = nil
        self.TreasureRows, self.TreasureUsed = {}, nil
        self:FillSlots(false)
        self.TextBlock_Title:SetText(self.NormalTitle)
        self.NormalTitle = nil
        self.Button_OriginalTreasure:SetIsEnabled(true)
        self.Button_Shop:SetIsEnabled(true)
    end
    self:HideDetail()
    if UE.IsValid(self.QuickBarView) then self.QuickBarView:OnBagVisibility(nil, self.bQuickCarryAction) end
    self.QuickBarView, self.bQuickCarryAction = nil, nil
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
function BPWidget_TreasureBag:RefreshOriginalTreasureBag(Items)
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    if self.bOriginalTreasureTab then self:HideDetail() end
    local Rows = {}
    for Slot, Item in ipairs(Items or {}) do
        Rows[#Rows + 1] = { BagSlot = Slot, TypeID = tonumber(Item.TypeID), Scale = Item.Scale, IncomeText = Item.IncomeText, QuickRevision = Item.QuickRevision }
    end
    self.OriginalRows = Rows
    if self.bOriginalTreasureTab then self:RefreshCapacity() end
    self:FillSlots(true)
end

function BPWidget_TreasureBag:Destruct()
    if UGCGameSystem.IsServer() then return end
    self:OnClose()
    self.Button_OriginalTreasure.OnClicked:Remove(self.ShowOriginalTreasure, self)
    self.Button_Treasure.OnClicked:Remove(self.ShowTreasure, self)
    self.Button_Close.OnClicked:Remove(self.CloseMenu, self)
    self.Button_Cancel.OnClicked:Remove(self.HideDetail, self)
    self.Button_Shop.OnClicked:Remove(self.SwitchMenu, self)
    self:UnbindActions()
end

function BPWidget_TreasureBag:UnbindActions()
    if UGCGameSystem.IsServer() then return end
    self.Button_QuickBar.OnClicked:Remove(self.PinSelection, self)
    self.Button_Carry.OnClicked:Remove(self.CarrySelected, self)
    self.Button_Return.OnClicked:Remove(self.ReturnHeld, self)
end
function BPWidget_TreasureBag:HideDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self.Selection = nil
    self.CanvasPanel_Detail:SetVisibility(ESlateVisibility.Collapsed)
end
-- 仅供本控件使用。受困时仍能浏览两个页签，解除后沿用当前格子的可操作状态。
function BPWidget_TreasureBag:RefreshActionButtons()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local bCanUse = UE.IsValid(PC) and not PC:IsTrapped()
    local Visibility = bCanUse and ESlateVisibility.Visible or ESlateVisibility.Collapsed
    self.Button_Carry:SetVisibility(Visibility)
    self.Button_Return:SetVisibility(self.MutationSelection and ESlateVisibility.Collapsed or Visibility)
    self.Button_QuickBar:SetVisibility(self.MutationSelection and ESlateVisibility.Collapsed or ESlateVisibility.Visible)
end
function BPWidget_TreasureBag:ShowDetail(Data, Config, Position, Icon)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    local V = ESlateVisibility
    local bHasIcon = UE.IsValid(Icon)
    if bHasIcon then self.Image_DetailIcon:SetBrushFromTexture(Icon, false) end
    self.Image_DetailIcon:SetVisibility(bHasIcon and V.HitTestInvisible or V.Collapsed)
    self.TextBlock_DetailMissing:SetVisibility(bHasIcon and V.Collapsed or V.HitTestInvisible)
    local Name = GameData.TreasureDisplayName(Config, Data)
    if self.MutationSelection then Name = string.format("%s ×%.2f", Name, Data.Scale) end
    self.TextBlock_DetailName:SetText(Name)
    local Held = self.bOriginalTreasureTab and (PC.HeldOriginalTreasureSlot or 0) or (self.HeldTreasureSlot or 0)
    self.Selection = { Position = Position, Data = Data, Held = Held, Config = Config }
    self:RefreshSelection()
    self.CanvasPanel_Detail:SetVisibility(V.Visible)
end

function BPWidget_TreasureBag:RefreshSelection()
    if UGCGameSystem.IsServer() then return end
    local Position, Data, Held = self.Selection.Position, self.Selection.Data, self.Selection.Held
    if self.MutationSelection then
        local Row = self.MutationSelection.Row
        local NextMask, Reason = GameData.NextMutationMask(Data.MutationMask or 0, Row)
        self.Button_Carry:SetIsEnabled(Position ~= nil and NextMask ~= nil)
        self.TextBlock_Carry:SetText("确认变异")
        self.TextBlock_DetailScale:SetText(Reason or string.format("%s %.0f%%，无论成败消耗1枚", Row.MutationName, Row.Probability * 100))
        return
    end
    local bHeld = Position ~= nil and Held == Position
    self.Button_Carry:SetIsEnabled(Position ~= nil and not bHeld)
    self.Button_Return:SetIsEnabled(Held > 0)
    self.Button_QuickBar:SetIsEnabled(Position ~= nil and UE.IsValid(self.QuickBarView))
    self.TextBlock_Carry:SetText(bHeld and "已抱起" or "抱起")
    local Info = "该物品暂不可抱起"
    if Position then
        local Amount = Data.IncomeText
        if not self.bOriginalTreasureTab then
            local Rate = GameData.TreasureIncome(self.Selection.Config, Data.Scale, Data.TraitMask, Data.MutationMask)
            Amount = GameData.FormatTreasureIncome(Rate)
        end
        Info = Amount and ("+" .. Amount .. " 金币/秒") or "收益暂不可用"
    end
    self.TextBlock_DetailScale:SetText(Info)
end
function BPWidget_TreasureBag:PinSelection()
    if UGCGameSystem.IsServer() or self.MutationSelection then return end
    local Choice, PC = self.Selection, UGCGameSystem.GetLocalPlayerController()
    if not Choice or not Choice.Position or not UE.IsValid(PC) or not UE.IsValid(PC.YXQuickBarComponent) then return end
    if not UE.IsValid(self.QuickBarView) then return end
    PC.YXQuickBarComponent:AddTreasure(self.bOriginalTreasureTab, Choice.Data)
end

function BPWidget_TreasureBag:CarrySelected()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local Choice = self.Selection
    if not Choice or not Choice.Position then return end
    if self.MutationSelection then
        if self.bOriginalTreasureTab or self.PendingTreasure then return end
        local PC = UGCGameSystem.GetLocalPlayerController()
        if not UE.IsValid(PC) then return end
        local Serial = self.MutationSelection.Serial
        self:CloseMenu()
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_ConfirmMutation", Serial, Choice.Position)
        return
    end
    if Choice.Position == Choice.Held then return end
    self:RequestCarry(Choice.Position, Choice.Data, false)
end
-- 无论正在查看哪个格子，收回按钮始终操作当前手持的那件。
function BPWidget_TreasureBag:ReturnHeld()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local Choice = self.Selection
    if not Choice or Choice.Held <= 0 then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    if not self.bOriginalTreasureTab then
        if self.HeldTreasureSlot == Choice.Held and self.HeldTreasureData then
            self:RequestCarry(Choice.Held, self.HeldTreasureData, true)
        end
        return
    end
    if Choice.Held ~= PC.HeldOriginalTreasureSlot then return end
    local Data = PC.OriginalTreasureBag and PC.OriginalTreasureBag[Choice.Held]
    if Data then self:RequestCarry(Choice.Held, Data, true) end
end
function BPWidget_TreasureBag:RequestCarry(Position, Data, bReturn)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or PC:IsTrapped() then return end
    self.bQuickCarryAction = true
    self:HideDetail()
    if self.bOriginalTreasureTab then
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CarryOriginalTreasure", Position, Data.TypeID, Data.Scale, bReturn)
    else
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CarryTreasure", Position, Data.TypeID, Data.Scale, GameData.TreasureVariant(Data), bReturn, Data.MutationMask or 0)
    end
    self:CloseMenu()
end
function BPWidget_TreasureBag:ShowOriginalTreasure()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) or self.bOriginalTreasureTab then return end
    self:SelectTab(true)
end

function BPWidget_TreasureBag:ShowTreasure(bForceRefresh)
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    local bSwitching = self.bOriginalTreasureTab ~= false
    if bSwitching then self:SelectTab(false) end
    -- 快速切回时复用在途请求。限流或丢包导致长时间无响应时，允许再次点击重试。
    local Pending = self.PendingTreasure
    local Now = UGCGameSystem.GetTimeSeconds(PC)
    if not bForceRefresh then
        if Pending and Now - Pending.LastProgress < 3 then return end
        if not Pending and not bSwitching then return end
    end
    PC.TreasureBagView = self
    PC.TreasureRequestSerial = (PC.TreasureRequestSerial or 0) % 2147483647 + 1
    self.PendingTreasure = {
        Request = PC.TreasureRequestSerial, NextSlot = 1, Rows = {}, HeldSlot = 0, LastProgress = Now,
    }
    UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_RequestTreasurePage", PC.TreasureRequestSerial, 1, self.MutationSelection and self.MutationSelection.Serial or 0)
end

-- 分页期间不改动已显示的格子、容量和手持状态。关闭或发起新请求后丢弃旧响应。
function BPWidget_TreasureBag:ReceiveTreasurePage(Request, First, NextSlot, Rows, Used, QuickRevision)
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local Pending = self.PendingTreasure
    if not Pending or Pending.Request ~= Request or Pending.NextSlot ~= First then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or PC.TreasureBagView ~= self then return end
    if First == 1 and Used and Used >= 0 then Pending.Used = Used end
    Pending.NextSlot = NextSlot
    Pending.LastProgress = UGCGameSystem.GetTimeSeconds(PC)
    for Row in string.gmatch(Rows or "", "[^;]+") do
        local Slot, TypeID, Scale, Variant, MutationMask, Held = string.match(Row, "^(%d+),(%d+),([^,]+),(%d+),(%d+),([01])$")
        local Hidden, TraitMask = GameData.DecodeTreasureVariant(Variant)
        if Slot then
            local Data = { TypeID = tonumber(TypeID), Scale = tonumber(Scale), Hidden = Hidden, TraitMask = TraitMask, MutationMask = tonumber(MutationMask) }
            if Held == "1" then
                Pending.HeldSlot, Pending.HeldData = tonumber(Slot), Data
            end
            Data.BagSlot, Data.QuickRevision = tonumber(Slot), QuickRevision
            Pending.Rows[#Pending.Rows + 1] = Data
        end
    end
    if NextSlot > 0 then
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_RequestTreasurePage", Request, NextSlot, self.MutationSelection and self.MutationSelection.Serial or 0)
        return
    end

    self.PendingTreasure = nil
    self.TreasureRows = Pending.Rows
    self.TreasureUsed = Pending.Used or #Pending.Rows
    self.HeldTreasureSlot, self.HeldTreasureData = Pending.HeldSlot, Pending.HeldData
    self:FillSlots(false)
    if self.bOriginalTreasureTab then return end
    self:RefreshCapacity()
    -- 用户可能在刷新期间打开了缓存物品的详情。
    local Choice = self.Selection
    if Choice then
        for _, Row in ipairs(Pending.Rows) do
            if BPWidget_TreasureBag.SameRow(Choice.Data, Row) then
                Choice.Data, Choice.Held = Row, Pending.HeldSlot
                self:RefreshSelection()
                return
            end
        end
        self:HideDetail()
    end
end
function BPWidget_TreasureBag:SelectTab(bOriginalTreasure)
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    local V = ESlateVisibility
    self.bOriginalTreasureTab = bOriginalTreasure
    self.WidgetSwitcher_Treasure:SetActiveWidgetIndex(bOriginalTreasure and 0 or 1)
    self:RefreshCapacity()
    self.Image_OriginalTreasureSelected:SetVisibility(bOriginalTreasure and V.HitTestInvisible or V.Collapsed)
    self.Image_TreasureSelected:SetVisibility(bOriginalTreasure and V.Collapsed or V.HitTestInvisible)
end

function BPWidget_TreasureBag:RefreshCapacity()
    if UGCGameSystem.IsServer() then return end
    local Used = self.TreasureUsed
    local Capacity = GameData.TreasureBagCapacity
    if self.bOriginalTreasureTab then
        Used = #(self.OriginalRows or {})
        Capacity = GameData.OriginalTreasureBagCapacity
    end
    local Text = tostring(Used or "--") .. "/" .. tostring(Capacity)
    if self.MutationSelection then Text = "鉴定中 " .. tostring(#self.TreasureRows) end
    if self.CapacityText == Text then return end
    self.CapacityText = Text
    self.TextBlock_Capacity:SetText(Text)
end

function BPWidget_TreasureBag.SameRow(A, B)
    return A ~= nil and B ~= nil and A.BagSlot == B.BagSlot and A.TypeID == B.TypeID
        and A.QuickRevision == B.QuickRevision and A.Scale == B.Scale and A.Hidden == B.Hidden and A.TraitMask == B.TraitMask
        and A.MutationMask == B.MutationMask and A.IncomeText == B.IncomeText
end

-- 只对显示行排序，BagSlot 始终保留服务端存档下标。
function BPWidget_TreasureBag:FillSlots(bOriginal)
    if UGCGameSystem.IsServer() or not self.bSlotsReady then return end
    local Slots = bOriginal and self.OriginalSlots or self.TreasureSlots
    local Rows = bOriginal and self.OriginalRows or self.TreasureRows
    table.sort(Rows, function(A, B)
        if A.TypeID == B.TypeID then return A.BagSlot < B.BagSlot end
        return A.TypeID < B.TypeID
    end)
    local Index = #Rows > 0 and GameData.GetTreasureIndex(TreasureTablePath)
    for Position, Item in ipairs(Slots) do
        local Row = Rows[Position]
        local Config = Row and Index and Index.ByType[Row.TypeID]
        if Config and not BPWidget_TreasureBag.SameRow(Item.ItemData, Row) then
            local Appearance = GameData.TreasureAppearanceIndex(Config, bOriginal or self.MutationSelection ~= nil, Row.Hidden)
            local Icon = GameData.TreasureArrayItem(Config.Image, Appearance)
            Item:SetItem(Row, Config, self, Row.BagSlot, Icon)
        elseif not Config and Item.ItemData then
            Item:ClearItem()
        end
    end
end

function BPWidget_TreasureBag:SwitchMenu()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or not UE.IsValid(PC.YXWidgetMangerComponent) then return end
    local Target = self.OtherMenuName
    self:CloseMenu()
    PC.YXWidgetMangerComponent:ShowUIByName(Target)
end

function BPWidget_TreasureBag:CloseMenu()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local Manager = UE.IsValid(PC) and PC.YXWidgetMangerComponent
    if Manager and UE.IsValid(Manager) and Manager:GetWidgetWithName(self.MenuName, false) == self then
        Manager:CloseUIByName(self.MenuName)
    else
        self:RemoveFromParent()
    end
end
return BPWidget_TreasureBag
