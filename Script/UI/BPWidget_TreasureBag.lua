---@class BPWidget_TreasureBag_C:UUserWidget
---@field Button_Cancel UButton
---@field Button_Carry UButton
---@field Button_Close UButton
---@field Button_OriginalTreasure UButton
---@field Button_Return UButton
---@field Button_Shop UButton
---@field Button_DisplayBest UButton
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
--- 初始化宝物背包界面。
--- 执行端：仅客户端
function BPWidget_TreasureBag:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_OriginalTreasure.OnClicked:Add(self.ShowOriginalTreasure, self)
    self.Button_Treasure.OnClicked:Add(self.ShowTreasure, self)
    self.Button_Close.OnClicked:Add(self.CloseMenu, self)
    self.Button_Cancel.OnClicked:Add(self.HideDetail, self)
    self.Button_Shop.OnClicked:Add(self.SwitchMenu, self)
    self.Button_DisplayBest.OnClicked:Add(self.DisplayBest, self)
    self.CanvasPanel_OriginalTreasureEmpty:SetVisibility(ESlateVisibility.Collapsed)
    self.CanvasPanel_TreasureEmpty:SetVisibility(ESlateVisibility.Collapsed)
    self:BindActions()
    self:PreloadItemClass()
end

--- 预加载背包条目类。
--- 执行端：仅客户端
function BPWidget_TreasureBag:PreloadItemClass()
    if UGCGameSystem.IsServer() or self.bLoadingItems then return end
    if UE.IsValid(self.ItemClass) then
        self:PrepareSlots()
        return
    end
    self.bLoadingItems = true
    local Path = UGCGameSystem.GetUGCResourcesFullPath(ItemClassPath)
    --- 处理条目类加载结果。
    --- 执行端：仅客户端
    ---@param Class UClass 加载完成的条目控件类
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

--- 准备背包格子。
--- 执行端：仅客户端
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

--- 绑定背包操作。
--- 执行端：仅客户端
function BPWidget_TreasureBag:BindActions()
    if UGCGameSystem.IsServer() then return end
    self.Button_QuickBar.OnClicked:Add(self.PinSelection, self)
    self.Button_Carry.OnClicked:Add(self.CarrySelected, self)
    self.Button_Return.OnClicked:Add(self.ReturnHeld, self)
end
--- 打开背包并刷新数据。
--- 执行端：仅客户端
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
    self:ShowOriginalTreasure()
    self:RefreshActionButtons()
    self.TrapHoldChanged = PC:GetTrapHoldChanged()
    self.TrapHoldChanged:Add(self.RefreshActionButtons, self)
end
--- 关闭背包时清理状态。
--- 执行端：仅客户端
function BPWidget_TreasureBag:OnClose()
    if UGCGameSystem.IsServer() then return end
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
--- 刷新原始宝物列表。
--- 执行端：仅客户端
---@param Items table 宝物记录列表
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

--- 销毁背包界面并清理绑定。
--- 执行端：仅客户端
function BPWidget_TreasureBag:Destruct()
    if UGCGameSystem.IsServer() then return end
    self:OnClose()
    self.Button_OriginalTreasure.OnClicked:Remove(self.ShowOriginalTreasure, self)
    self.Button_Treasure.OnClicked:Remove(self.ShowTreasure, self)
    self.Button_Close.OnClicked:Remove(self.CloseMenu, self)
    self.Button_Cancel.OnClicked:Remove(self.HideDetail, self)
    self.Button_Shop.OnClicked:Remove(self.SwitchMenu, self)
    self.Button_DisplayBest.OnClicked:Remove(self.DisplayBest, self)
    self:UnbindActions()
end

--- 解除背包操作绑定。
--- 执行端：仅客户端
function BPWidget_TreasureBag:UnbindActions()
    if UGCGameSystem.IsServer() then return end
    self.Button_QuickBar.OnClicked:Remove(self.PinSelection, self)
    self.Button_Carry.OnClicked:Remove(self.CarrySelected, self)
    self.Button_Return.OnClicked:Remove(self.ReturnHeld, self)
end
--- 隐藏物品详情。
--- 执行端：仅客户端
function BPWidget_TreasureBag:HideDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self.Selection = nil
    self.CanvasPanel_Detail:SetVisibility(ESlateVisibility.Collapsed)
end
-- 仅供本控件使用。受困时仍能浏览两个页签，解除后沿用当前格子的可操作状态。
--- 刷新当前可用操作。
--- 执行端：仅客户端
function BPWidget_TreasureBag:RefreshActionButtons()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local bCanUse = UE.IsValid(PC) and not PC:IsTrapped()
    local Visibility = bCanUse and ESlateVisibility.Visible or ESlateVisibility.Collapsed
    self.Button_Carry:SetVisibility(Visibility)
    self.Button_Return:SetVisibility(Visibility)
    self.Button_QuickBar:SetVisibility(ESlateVisibility.Visible)
end
--- 显示指定槽位的宝物详情。
--- 执行端：仅客户端
---@param Data table 宝物数据条目
---@param Config table 宝物配置行
---@param Position number 宝物背包槽位序号
---@param Icon UObject|nil 宝物图标资源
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
    self.TextBlock_DetailName:SetText(Name)
    local Held = self.bOriginalTreasureTab and (PC.HeldOriginalTreasureSlot or 0) or (self.HeldTreasureSlot or 0)
    self.Selection = { Position = Position, Data = Data, Held = Held, Config = Config }
    self:RefreshSelection()
    self.CanvasPanel_Detail:SetVisibility(V.Visible)
end

--- 更新选中状态。
--- 执行端：仅客户端
function BPWidget_TreasureBag:RefreshSelection()
    if UGCGameSystem.IsServer() then return end
    local Position, Data, Held = self.Selection.Position, self.Selection.Data, self.Selection.Held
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
        if GameData.IsCoffin(Data.TypeID) then
            Info = "鉴定 " .. self.Selection.Config.AppraisalTime .. " 秒，开启获得 2～5 件宝物"
        end
    end
    self.TextBlock_DetailScale:SetText(Info)
end
--- 将选中宝物固定到快捷栏。
function BPWidget_TreasureBag:PinSelection()
    if UGCGameSystem.IsServer() then return end
    local Choice, PC = self.Selection, UGCGameSystem.GetLocalPlayerController()
    if not Choice or not Choice.Position or not UE.IsValid(PC) or not UE.IsValid(PC.YXQuickBarComponent) then return end
    if not UE.IsValid(self.QuickBarView) then return end
    PC.YXQuickBarComponent:AddTreasure(self.bOriginalTreasureTab, Choice.Data)
end

--- 抱起选中的宝物。
--- 执行端：仅客户端
function BPWidget_TreasureBag:CarrySelected()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local Choice = self.Selection
    if not Choice or not Choice.Position then return end
    if Choice.Position == Choice.Held then return end
    self:RequestCarry(Choice.Position, Choice.Data, false)
end
-- 无论正在查看哪个格子，收回按钮始终操作当前手持的那件。
--- 收回手持宝物。
--- 执行端：仅客户端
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
--- 发送宝物取放请求。
--- 执行端：仅客户端
---@param Position number 宝物背包槽位序号
---@param Data table 宝物数据条目
---@param bReturn boolean 是否收回手持宝物
function BPWidget_TreasureBag:RequestCarry(Position, Data, bReturn)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or PC:IsTrapped() then return end
    local Reason = PC:GetTreasureCarryBlockReason(UGCGameSystem.GetPlayerStateByPlayerController(PC), bReturn)
    if Reason then
        if UE.IsValid(PC.YXWidgetMangerComponent) then PC.YXWidgetMangerComponent:ShowTipsUI(Reason) end
        return
    end
    self.bQuickCarryAction = true
    self:HideDetail()
    if self.bOriginalTreasureTab then
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CarryOriginalTreasure", Position, Data.TypeID, Data.Scale, bReturn)
    else
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CarryTreasure", Position, Data.TypeID, Data.Scale, GameData.TreasureVariant(Data), bReturn, Data.MutationMask or 0)
    end
    self:CloseMenu()
end
function BPWidget_TreasureBag:DisplayBest()
    if UGCGameSystem.IsServer() or self.bOriginalTreasureTab then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or PC:IsTrapped() then return end
    self:HideDetail()
    UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_DisplayBestTreasures")
end

--- 显示原始宝物页。
--- 执行端：仅客户端
function BPWidget_TreasureBag:ShowOriginalTreasure()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) or self.bOriginalTreasureTab then return end
    self:SelectTab(true)
end

--- 显示成品宝物页。
--- 执行端：仅客户端
---@param bForceRefresh boolean|nil 是否跳过缓存重新请求列表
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
        if Pending and Now - Pending.LastProgress < GameData.TreasurePageTimeout then return end
        if not Pending and not bSwitching then return end
    end
    PC.TreasureBagView = self
    PC.TreasureRequestSerial = (PC.TreasureRequestSerial or 0) % 2147483647 + 1
    self.PendingTreasure = {
        Request = PC.TreasureRequestSerial, NextSlot = 1, Rows = {}, HeldSlot = 0, LastProgress = Now,
    }
    UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_RequestTreasurePage", PC.TreasureRequestSerial, 1)
end

-- 分页期间不改动已显示的格子、容量和手持状态。关闭或发起新请求后丢弃旧响应。
--- 接收并合并成品分页。
---@param Request number 客户端请求序号
---@param First number 本页起始槽位
---@param NextSlot number 下一页起始槽位
---@param Rows table 宝物展示条目列表
---@param Used number 成品背包已占用的格数
---@param QuickRevision number 快捷栏数据版本号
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
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_RequestTreasurePage", Request, NextSlot)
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
--- 切换宝物分类。
--- 执行端：仅客户端
---@param bOriginalTreasure boolean 是否为原始宝物
function BPWidget_TreasureBag:SelectTab(bOriginalTreasure)
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    local V = ESlateVisibility
    self.bOriginalTreasureTab = bOriginalTreasure
    self.Button_DisplayBest:SetVisibility(bOriginalTreasure and V.Collapsed or V.Visible)
    self.WidgetSwitcher_Treasure:SetActiveWidgetIndex(bOriginalTreasure and 0 or 1)
    self:RefreshCapacity()
    self.Image_OriginalTreasureSelected:SetVisibility(bOriginalTreasure and V.HitTestInvisible or V.Collapsed)
    self.Image_TreasureSelected:SetVisibility(bOriginalTreasure and V.Collapsed or V.HitTestInvisible)
end

--- 刷新背包容量显示。
--- 执行端：仅客户端
function BPWidget_TreasureBag:RefreshCapacity()
    if UGCGameSystem.IsServer() then return end
    local Used = self.TreasureUsed
    local Capacity = GameData.TreasureBagCapacity
    if self.bOriginalTreasureTab then
        Used = #(self.OriginalRows or {})
        Capacity = GameData.OriginalTreasureBagCapacity
    end
    local Text = tostring(Used or "--") .. "/" .. tostring(Capacity)
    if self.CapacityText == Text then return end
    self.CapacityText = Text
    self.TextBlock_Capacity:SetText(Text)
end

--- 比较两条背包展示记录。
--- 执行端：仅客户端
---@param A table|nil 待比较的第一条宝物记录
---@param B table|nil 待比较的第二条宝物记录
---@return boolean 两条记录的显示数据是否一致
function BPWidget_TreasureBag.SameRow(A, B)
    return A ~= nil and B ~= nil and A.BagSlot == B.BagSlot and A.TypeID == B.TypeID
        and A.QuickRevision == B.QuickRevision and A.Scale == B.Scale and A.Hidden == B.Hidden and A.TraitMask == B.TraitMask
        and A.MutationMask == B.MutationMask and A.IncomeText == B.IncomeText
end

-- 只对显示行排序，BagSlot 始终保留服务端存档下标。
--- 按分类填充背包格子。
--- 执行端：仅客户端
---@param bOriginal boolean 是否为原始宝物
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
        local Config = Row and (GameData.GetCoffinConfig(Row.TypeID) or (Index and Index.ByType[Row.TypeID]))
        if Config and not BPWidget_TreasureBag.SameRow(Item.ItemData, Row) then
            local Icon = GameData.GetBagIcon(Row.TypeID, Config, bOriginal, Row.Hidden)
            Item:SetItem(Row, Config, self, Row.BagSlot, Icon)
        elseif not Config and Item.ItemData then
            Item:ClearItem()
        end
    end
end

--- 切换背包菜单显示状态。
--- 执行端：仅客户端
function BPWidget_TreasureBag:SwitchMenu()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or not UE.IsValid(PC.YXWidgetMangerComponent) then return end
    local Target = self.OtherMenuName
    self:CloseMenu()
    PC.YXWidgetMangerComponent:ShowUIByName(Target)
end

--- 关闭背包菜单。
--- 执行端：仅客户端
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
