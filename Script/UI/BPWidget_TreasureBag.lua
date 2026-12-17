---@class BPWidget_TreasureBag_C:UUserWidget
---@field Button_Cancel UButton
---@field Button_Carry UButton
---@field Button_Close UButton
---@field Button_Raw UButton
---@field Button_Return UButton
---@field Button_Treasure UButton
---@field CanvasPanel_Detail UCanvasPanel
---@field CanvasPanel_Raw UCanvasPanel
---@field CanvasPanel_RawEmpty UCanvasPanel
---@field CanvasPanel_Treasure UCanvasPanel
---@field CanvasPanel_TreasureEmpty UCanvasPanel
---@field Grid_Raw UUniformGridPanel
---@field Grid_Treasure UUniformGridPanel
---@field Image_Accent UImage
---@field Image_DetailFrame UImage
---@field Image_DetailIcon UImage
---@field Image_Dim UImage
---@field Image_Frame UImage
---@field Image_PopupBody UImage
---@field Image_PopupEdge UImage
---@field Image_PopupLine UImage
---@field Image_RawLeft UImage
---@field Image_RawRight UImage
---@field Image_RawSelected UImage
---@field Image_TreasureLeft UImage
---@field Image_TreasureRight UImage
---@field Image_TreasureSelected UImage
---@field Image_Well UImage
---@field ScrollBox_Raw UScrollBox
---@field ScrollBox_Treasure UScrollBox
---@field TextBlock_Carry UTextBlock
---@field TextBlock_DetailMissing UTextBlock
---@field TextBlock_DetailName UTextBlock
---@field TextBlock_DetailScale UTextBlock
---@field TextBlock_Return UTextBlock
--Edit Below--
local BPWidget_TreasureBag = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local TreasureTablePath = "Asset/Data/Table/YX_TreasureTable.YX_TreasureTable"
local ItemClassPath = "Asset/UI/BPWidget_TreasureBagItem.BPWidget_TreasureBagItem_C"
local Columns = 5

function BPWidget_TreasureBag:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Raw.OnClicked:Add(self.ShowRaw, self)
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
    self.OriginalTreasureBagChanged:Add(self.RefreshRawBag, self)
    self:RefreshRawBag(PC.OriginalTreasureBag)
    self:ShowRaw()
end

function BPWidget_TreasureBag:OnClose()
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    if self.OriginalTreasureBagChanged then
        self.OriginalTreasureBagChanged:Remove(self.RefreshRawBag, self)
        self.OriginalTreasureBagChanged = nil
    end
end

function BPWidget_TreasureBag:RefreshRawBag(Items)
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self:ClearItems(true)
    for Position, Item in ipairs(Items or {}) do
        self:AddItem(Item, true, Position)
    end
end

function BPWidget_TreasureBag:Destruct()
    if UGCGameSystem.IsServer() then return end
    self:OnClose()
    self.Button_Raw.OnClicked:Remove(self.ShowRaw, self)
    self.Button_Treasure.OnClicked:Remove(self.ShowTreasure, self)
    self.Button_Close.OnClicked:Remove(self.CloseBag, self)
    self.Button_Cancel.OnClicked:Remove(self.HideDetail, self)
    self.Button_Dismiss.OnClicked:Remove(self.HideDetail, self)
    self.Button_Carry.OnClicked:Remove(self.CarrySelected, self)
    self.Button_Return.OnClicked:Remove(self.ReturnHeld, self)
end

function BPWidget_TreasureBag:HideDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self.Selection = nil
    self.CanvasPanel_Detail:SetVisibility(ESlateVisibility.Collapsed)
    self.Grid_Raw:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
    self.Grid_Treasure:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
end

function BPWidget_TreasureBag:ShowDetail(Data, Config, Position)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    local V = ESlateVisibility
    local bHasIcon = UE.IsValid(Config.Image)
    if bHasIcon then self.Image_DetailIcon:SetBrushFromTexture(Config.Image, false) end
    self.Image_DetailIcon:SetVisibility(bHasIcon and V.HitTestInvisible or V.Collapsed)
    self.TextBlock_DetailMissing:SetVisibility(bHasIcon and V.Collapsed or V.HitTestInvisible)
    self.TextBlock_DetailName:SetText(Config.Name)
    local Held = PC.HeldOriginalTreasureSlot or 0
    local bHeld = Position ~= nil and Held == Position
    self.Selection = { Position = Position, Data = Data, Held = Held }
    self.Button_Carry:SetIsEnabled(Position ~= nil and not bHeld)
    self.Button_Return:SetIsEnabled(Held > 0)
    self.TextBlock_Carry:SetText(bHeld and "已抱起" or "抱起")
    local Info = Position and string.format("缩放 ×%.2f", Data.Scale) or "该物品暂不可抱起"
    self.TextBlock_DetailScale:SetText(Info)
    -- 弹窗在上层时，底下的滚动列表不能再收到物品点击。
    self.Grid_Raw:SetVisibility(V.HitTestInvisible)
    self.Grid_Treasure:SetVisibility(V.HitTestInvisible)
    self.CanvasPanel_Detail:SetVisibility(V.SelfHitTestInvisible)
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
    if not UE.IsValid(PC) or Choice.Held ~= PC.HeldOriginalTreasureSlot then return end
    local Data = PC.OriginalTreasureBag and PC.OriginalTreasureBag[Choice.Held]
    if Data then self:RequestCarry(Choice.Held, Data, true) end
end

function BPWidget_TreasureBag:RequestCarry(Position, Data, bReturn)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    self:HideDetail()
    UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_CarryOriginalTreasure",
        Position, Data.TypeID, Data.Scale, bReturn)
    self:CloseBag()
end

function BPWidget_TreasureBag:ShowRaw()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self:SelectTab(true)
end

function BPWidget_TreasureBag:ShowTreasure()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self:SelectTab(false)
end

function BPWidget_TreasureBag:SelectTab(bRaw)
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    local V = ESlateVisibility
    self.CanvasPanel_Raw:SetVisibility(bRaw and V.SelfHitTestInvisible or V.Collapsed)
    self.CanvasPanel_Treasure:SetVisibility(bRaw and V.Collapsed or V.SelfHitTestInvisible)
    self.Image_RawSelected:SetVisibility(bRaw and V.HitTestInvisible or V.Collapsed)
    self.Image_TreasureSelected:SetVisibility(bRaw and V.Collapsed or V.HitTestInvisible)
    self:RefreshEmptyState()
end

-- 两类物品共用同一套数据。默认添加到 Grid_Treasure，传 true 添加到 Grid_Raw。
function BPWidget_TreasureBag:AddItem(Data, bRaw, BagSlot)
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
    local Grid = bRaw and self.Grid_Raw or self.Grid_Treasure
    local Position = Grid:GetChildrenCount()
    local Slot = Grid:AddChildToUniformGrid(Item)
    if not Slot then return end
    Slot:SetRow(math.floor(Position / Columns))
    Slot:SetColumn(Position % Columns)
    Item:SetItem(type(Data) == "table" and Data or { TypeID = TypeID }, Config, self, BagSlot)
    self:RefreshEmptyState()
    return Item
end

function BPWidget_TreasureBag:ClearItems(bRaw)
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    local Grid = bRaw and self.Grid_Raw or self.Grid_Treasure
    Grid:ClearChildren()
    self:RefreshEmptyState()
end

-- 填充或清空物品网格后调用。
function BPWidget_TreasureBag:RefreshEmptyState()
    if UGCGameSystem.IsServer() then return end
    local V = ESlateVisibility
    self.CanvasPanel_RawEmpty:SetVisibility(self.Grid_Raw:GetChildrenCount() == 0
        and V.HitTestInvisible or V.Collapsed)
    self.CanvasPanel_TreasureEmpty:SetVisibility(self.Grid_Treasure:GetChildrenCount() == 0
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
