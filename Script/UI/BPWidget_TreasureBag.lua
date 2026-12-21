---@class BPWidget_TreasureBag_C:UUserWidget
---@field Button_Cancel UButton
---@field Button_Carry UButton
---@field Button_Close UButton
---@field Button_OriginalTreasure UButton
---@field Button_Return UButton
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
---@field TextBlock_Carry UTextBlock
---@field TextBlock_DetailMissing UTextBlock
---@field TextBlock_DetailName UTextBlock
---@field TextBlock_DetailScale UTextBlock
---@field TextBlock_Return UTextBlock
---@field WrapBox_OriginalTreasure UWrapBox
---@field WrapBox_Treasure UWrapBox
--Edit Below--
local BPWidget_TreasureBag = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local TreasureTablePath = GameData.TreasureTablePath
local ItemClassPath = "Asset/UI/BPWidget_TreasureBagItem.BPWidget_TreasureBagItem_C"
function BPWidget_TreasureBag:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_OriginalTreasure.OnClicked:Add(self.ShowOriginalTreasure, self)
    self.Button_Treasure.OnClicked:Add(self.ShowTreasure, self)
    self.Button_Close.OnClicked:Add(self.CloseBag, self)
    self.Button_Cancel.OnClicked:Add(self.HideDetail, self)
    self.Button_Carry.OnClicked:Add(self.CarrySelected, self)
    self.Button_Return.OnClicked:Add(self.ReturnHeld, self)
end
function BPWidget_TreasureBag:OnOpen()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    self:OnClose()
    self.OriginalTreasureBagChanged = PC:GetOriginalTreasureBagChanged()
    self.OriginalTreasureBagChanged:Add(self.RefreshOriginalTreasureBag, self)
    self:RefreshOriginalTreasureBag(PC.OriginalTreasureBag)
    self:ShowOriginalTreasure()
    self:RefreshCarryButtons()
    self.TrapHoldChanged = PC:GetTrapHoldChanged()
    self.TrapHoldChanged:Add(self.RefreshCarryButtons, self)
end
function BPWidget_TreasureBag:OnClose()
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    local PC = UGCGameSystem.GetLocalPlayerController()
    if UE.IsValid(PC) and PC.TreasureBagView == self then PC.TreasureBagView = nil end
    self.TreasureRequest = nil
    if self.TrapHoldChanged then
        self.TrapHoldChanged:Remove(self.RefreshCarryButtons, self)
        self.TrapHoldChanged = nil
    end
    if self.OriginalTreasureBagChanged then
        self.OriginalTreasureBagChanged:Remove(self.RefreshOriginalTreasureBag, self)
        self.OriginalTreasureBagChanged = nil
    end
end
function BPWidget_TreasureBag:RefreshOriginalTreasureBag(Items)
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self:ClearItems(true)
    for Position, Item in ipairs(Items or {}) do
        self:AddItem(Item, true, Position)
    end
end
function BPWidget_TreasureBag:Destruct()
    if UGCGameSystem.IsServer() then return end
    self:OnClose()
    self.Button_OriginalTreasure.OnClicked:Remove(self.ShowOriginalTreasure, self)
    self.Button_Treasure.OnClicked:Remove(self.ShowTreasure, self)
    self.Button_Close.OnClicked:Remove(self.CloseBag, self)
    self.Button_Cancel.OnClicked:Remove(self.HideDetail, self)
    self.Button_Carry.OnClicked:Remove(self.CarrySelected, self)
    self.Button_Return.OnClicked:Remove(self.ReturnHeld, self)
end
function BPWidget_TreasureBag:HideDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self.Selection = nil
    self.CanvasPanel_Detail:SetVisibility(ESlateVisibility.Collapsed)
    self.ScrollBox_OriginalTreasure:SetRenderTranslation(Vector2D.New(0, 0))
    self.ScrollBox_Treasure:SetRenderTranslation(Vector2D.New(0, 0))
end
-- 仅供本控件使用。受困时仍能浏览两个页签，解除后沿用当前格子的可操作状态。
function BPWidget_TreasureBag:RefreshCarryButtons()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local bCanUse = UE.IsValid(PC) and not PC:IsTrapped()
    local Visibility = bCanUse and ESlateVisibility.Visible or ESlateVisibility.Collapsed
    self.Button_Carry:SetVisibility(Visibility)
    self.Button_Return:SetVisibility(Visibility)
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
    self.TextBlock_DetailName:SetText(Config.Name)
    local Held = self.bOriginalTreasureTab and (PC.HeldOriginalTreasureSlot or 0) or (self.HeldTreasureSlot or 0)
    local bHeld = Position ~= nil and Held == Position
    self.Selection = { Position = Position, Data = Data, Held = Held }
    self.Button_Carry:SetIsEnabled(Position ~= nil and not bHeld)
    self.Button_Return:SetIsEnabled(Held > 0)
    self.TextBlock_Carry:SetText(bHeld and "已抱起" or "抱起")
    local Info = Position and string.format("缩放 ×%.2f", Data.Scale) or "该物品暂不可抱起"
    self.TextBlock_DetailScale:SetText(Info)
    -- 以 1920×1080 设计尺寸定位外层 ScaleBox，保留网格宽度和当前滚动位置。
    local List = self.bOriginalTreasureTab and self.ScrollBox_OriginalTreasure or self.ScrollBox_Treasure
    local Popup = self.CanvasPanel_Detail:GetParent()
    List:SetRenderTranslation(Vector2D.New(-375, 0))
    Popup:SetRenderScale(Vector2D.New(0.76, 0.76))
    Popup:SetRenderTranslation(Vector2D.New(520, 120))
    self.CanvasPanel_Detail:SetVisibility(V.Visible)
end
function BPWidget_TreasureBag:CarrySelected()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local Choice = self.Selection
    if not Choice or not Choice.Position or Choice.Position == Choice.Held then return end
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
    self:HideDetail()
    if self.bOriginalTreasureTab then
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CarryOriginalTreasure", Position, Data.TypeID, Data.Scale, bReturn)
    else
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CarryTreasure", Position, Data.TypeID, Data.Scale, Data.Hidden, bReturn)
    end
    self:CloseBag()
end
function BPWidget_TreasureBag:ShowOriginalTreasure()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self:SelectTab(true)
end
function BPWidget_TreasureBag:ShowTreasure()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    self:SelectTab(false)
    self:ClearItems(false)
    self.HeldTreasureSlot, self.HeldTreasureData = 0, nil
    PC.TreasureBagView = self
    PC.TreasureRequestSerial = (PC.TreasureRequestSerial or 0) % 2147483647 + 1
    self.TreasureRequest = PC.TreasureRequestSerial
    self.NextTreasureSlot = 1
    UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_RequestTreasurePage", self.TreasureRequest, 1)
end
-- 分页时保留服务端格子号。关闭、切页或重新打开后丢弃旧响应。
function BPWidget_TreasureBag:ReceiveTreasurePage(Request, First, NextSlot, Rows)
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    if self.bOriginalTreasureTab or self.TreasureRequest ~= Request or self.NextTreasureSlot ~= First then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or PC.TreasureBagView ~= self then return end
    self.NextTreasureSlot = NextSlot
    for Row in string.gmatch(Rows or "", "[^;]+") do
        local Slot, TypeID, Scale, Hidden, Held = string.match(Row, "^(%d+),(%d+),([^,]+),([01]),([01])$")
        if Slot then
            local Data = { TypeID = tonumber(TypeID), Scale = tonumber(Scale), Hidden = tonumber(Hidden) }
            if Held == "1" then
                self.HeldTreasureSlot, self.HeldTreasureData = tonumber(Slot), Data
                if self.Selection then
                    self.Selection.Held = self.HeldTreasureSlot
                    self.Button_Return:SetIsEnabled(true)
                end
            end
            self:AddItem(Data, false, tonumber(Slot))
        end
    end
    if NextSlot > 0 then
        UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_RequestTreasurePage", Request, NextSlot)
    end
end
function BPWidget_TreasureBag:SelectTab(bOriginalTreasure)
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
-- WrapBox 按添加顺序自动换行，BagSlot 保留服务端格子号。
function BPWidget_TreasureBag:AddItem(Data, bOriginalTreasure, BagSlot)
    if UGCGameSystem.IsServer() then return end
    local TypeID = type(Data) == "table" and tonumber(Data.TypeID) or tonumber(Data)
    local Index = GameData.GetTreasureIndex(TreasureTablePath)
    local Config = Index and Index.ByType[TypeID]
    if not Config then
        ugcprint("[BPWidget_TreasureBag] 未找到宝物配置 TypeID=" .. tostring(TypeID))
        return
    end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    if not UE.IsValid(self.ItemClass) then
        self.ItemClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(ItemClassPath))
    end
    if not UE.IsValid(self.ItemClass) then
        ugcprint("[BPWidget_TreasureBag] 加载物品控件失败 " .. ItemClassPath)
        return
    end
    local Item = UserWidget.NewWidgetObjectBP(PC, self.ItemClass)
    if not UE.IsValid(Item) then return end
    local WrapBox = bOriginalTreasure and self.WrapBox_OriginalTreasure or self.WrapBox_Treasure
    if not WrapBox:AddChildWrapBox(Item) then return end
    local Entry = type(Data) == "table" and Data or { TypeID = TypeID }
    local Appearance = GameData.TreasureAppearanceIndex(Config, bOriginalTreasure, Entry.Hidden)
    Item:SetItem(Entry, Config, self, BagSlot, GameData.TreasureArrayItem(Config.Image, Appearance))
    self:RefreshEmptyState()
    return Item
end
function BPWidget_TreasureBag:ClearItems(bOriginalTreasure)
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    local WrapBox = bOriginalTreasure and self.WrapBox_OriginalTreasure or self.WrapBox_Treasure
    WrapBox:ClearChildren()
    self:RefreshEmptyState()
end
-- 填充或清空物品列表后调用。
function BPWidget_TreasureBag:RefreshEmptyState()
    if UGCGameSystem.IsServer() then return end
    local V = ESlateVisibility
    self.CanvasPanel_OriginalTreasureEmpty:SetVisibility(self.WrapBox_OriginalTreasure:GetChildrenCount() == 0
        and V.HitTestInvisible or V.Collapsed)
    self.CanvasPanel_TreasureEmpty:SetVisibility(self.WrapBox_Treasure:GetChildrenCount() == 0
        and V.HitTestInvisible or V.Collapsed)
end
function BPWidget_TreasureBag:CloseBag()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local Manager = UE.IsValid(PC) and PC.YXWidgetMangerComponent
    if Manager and UE.IsValid(Manager) and Manager:GetWidgetWithName("TreasureBag", false) == self then
        Manager:CloseUIByName("TreasureBag")
    else
        self:RemoveFromParent()
    end
end
return BPWidget_TreasureBag
