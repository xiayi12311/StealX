---@class BPWidget_TreasureAtlas_C:UUserWidget
---@field Button_Close UButton
---@field Button_CloseDetail UButton
---@field Button_OriginalTreasure UButton
---@field Button_Treasure UButton
---@field CanvasPanel_Detail UCanvasPanel
---@field CanvasPanel_OriginalTreasure UCanvasPanel
---@field Image_Accent UImage
---@field Image_DetailBody UImage
---@field Image_DetailEdge UImage
---@field Image_DetailLine UImage
---@field Image_Frame UImage
---@field Image_Well UImage
---@field ScrollBox_OriginalTreasure UScrollBox
---@field TextBlock_Desc UTextBlock
---@field TextBlock_DetailName UTextBlock
---@field TextBlock_Title UTextBlock
---@field WrapBox_OriginalTreasure UWrapBox
--Edit Below--
local BPWidget_TreasureAtlas = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local ItemPath = "Asset/UI/BPWidget_TreasureAtlasItem.BPWidget_TreasureAtlasItem_C"

function BPWidget_TreasureAtlas:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Close.OnClicked:Add(self.Close, self)
    self.Button_CloseDetail.OnClicked:Add(self.HideDetail, self)
    self.Button_OriginalTreasure.OnClicked:Add(self.PreviousArea, self)
    self.Button_Treasure.OnClicked:Add(self.NextArea, self)
    self:PreloadItemClass()
end

-- 随主面板预载，避免首次点击时同步加载格子触发引擎清空异步加载队列。
function BPWidget_TreasureAtlas:PreloadItemClass()
    if UGCGameSystem.IsServer() or self.bLoadingItems or UE.IsValid(self.ItemClass) then return end
    self.bLoadingItems = true
    local bAccepted = UGCObjectUtility.AsyncLoadClass(UGCGameSystem.GetUGCResourcesFullPath(ItemPath), function(Class)
        if not UE.IsValid(self) then return end
        self.bLoadingItems = false
        if UE.IsValid(Class) then
            self.ItemClass = Class
        else
            ugcprint("[BPWidget_TreasureAtlas] 格子蓝图加载失败 " .. ItemPath)
        end
        if self.Changed then self:Refresh() end
    end, nil)
    if not bAccepted and self.bLoadingItems then
        self.bLoadingItems = false
        ugcprint("[BPWidget_TreasureAtlas] 格子蓝图加载请求失败 " .. ItemPath)
    end
end

function BPWidget_TreasureAtlas:Destruct()
    if UGCGameSystem.IsServer() then return end
    self:OnClose()
    self.Button_Close.OnClicked:Remove(self.Close, self)
    self.Button_CloseDetail.OnClicked:Remove(self.HideDetail, self)
    self.Button_OriginalTreasure.OnClicked:Remove(self.PreviousArea, self)
    self.Button_Treasure.OnClicked:Remove(self.NextArea, self)
end

function BPWidget_TreasureAtlas:Close()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if UE.IsValid(PC) then PC.YXWidgetMangerComponent:CloseUIByName("TreasureAtlas") end
end

function BPWidget_TreasureAtlas:OnClose()
    if UGCGameSystem.IsServer() then return end
    self:HideDetail()
    if self.Changed then
        self.Changed:Remove(self.Refresh, self)
        self.Changed = nil
    end
end

function BPWidget_TreasureAtlas:HideDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    self.SelectedID = nil
    self.CanvasPanel_Detail:SetVisibility(ESlateVisibility.Collapsed)
    self.ScrollBox_OriginalTreasure:SetRenderTranslation(Vector2D.New(0, 0))
end

function BPWidget_TreasureAtlas:ShowDetail(ID)
    if UGCGameSystem.IsServer() then return end
    local Row = ID and self.Rows[ID]
    if not Row or (tonumber(Row.AreaID) or 0) ~= self.Areas[self.Page] then
        self:HideDetail()
        return
    end
    self.SelectedID = ID
    local bUnlocked = self.Unlocked[ID] == true
    self.TextBlock_DetailName:SetText(bUnlocked and Row.Name or "宝物详情")
    self.TextBlock_Desc:SetText(bUnlocked and (Row.Desc or "") or "宝物未鉴定")
    -- 1920×1080 设计尺寸下，左侧保留完整的 1024 宽网格，右侧显示详情。
    self.ScrollBox_OriginalTreasure:SetRenderTranslation(Vector2D.New(-375, 0))
    self.CanvasPanel_Detail:SetRenderScale(Vector2D.New(0.8, 0.8))
    self.CanvasPanel_Detail:SetRenderTranslation(Vector2D.New(520, 120))
    self.CanvasPanel_Detail:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
end

function BPWidget_TreasureAtlas:OnOpen()
    if UGCGameSystem.IsServer() then return end
    self:OnClose()
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    self:PreloadItemClass()
    self.Changed = PC:GetTreasureAtlasChanged()
    self.Changed:Add(self.Refresh, self)
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    self.Rows = Index and Index.ByType or {}
    self.Areas, self.Groups, self.Page = {}, {}, 1
    -- 图鉴包含零掉落权重的宝物，不能按服务端生成池筛选。
    for ID, Row in pairs(self.Rows) do
        local Area = tonumber(Row.AreaID) or 0
        if not self.Groups[Area] then
            self.Areas[#self.Areas + 1] = Area
            self.Groups[Area] = {}
        end
        local Group = self.Groups[Area]
        Group[#Group + 1] = ID
    end
    table.sort(self.Areas)
    for _, Group in pairs(self.Groups) do table.sort(Group) end
    self:Refresh()
end

function BPWidget_TreasureAtlas:PreviousArea()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) or self.Page <= 1 then return end
    self.Page = self.Page - 1
    self:Refresh()
end

function BPWidget_TreasureAtlas:NextArea()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) or self.Page >= #self.Areas then return end
    self.Page = self.Page + 1
    self:Refresh()
end

function BPWidget_TreasureAtlas:Refresh()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    local Area = self.Areas[self.Page]
    local Grid = self.WrapBox_OriginalTreasure
    Grid:ClearChildren()
    self.Unlocked = {}
    for Token in string.gmatch(PC.TreasureAtlas or "", "%d+") do
        self.Unlocked[tonumber(Token)] = true
    end
    self:ShowDetail(self.SelectedID)
    local bReady = UE.IsValid(self.ItemClass)
    self.Button_OriginalTreasure:SetIsEnabled(bReady and self.Page > 1)
    self.Button_Treasure:SetIsEnabled(bReady and self.Page < #self.Areas)
    if not bReady then
        self.TextBlock_Title:SetText(self.bLoadingItems and "宝物图鉴    加载中…" or "宝物图鉴    加载失败，请重新打开")
        return
    end
    if not Area then
        self.TextBlock_Title:SetText("宝物图鉴    暂无数据")
        return
    end
    local Count = 0
    local Group = self.Groups[Area]
    for _, ID in ipairs(Group) do
        local bUnlocked = self.Unlocked[ID] == true
        if bUnlocked then Count = Count + 1 end
        local Item = UserWidget.NewWidgetObjectBP(PC, self.ItemClass)
        if UE.IsValid(Item) and Grid:AddChildWrapBox(Item) then
            Item:SetTreasure(ID, self.Rows[ID], bUnlocked, self)
        end
    end
    self.ScrollBox_OriginalTreasure:ScrollToStart()
    local Index = GameData.GetAreaIndex()
    local Row = Index and Index.ByID[Area]
    self.TextBlock_Title:SetText(string.format("宝物图鉴     区域 %02d  %s     已鉴定 %d/%d",
        Area, Row and tostring(Row.Name) or "", Count, #Group))
end

return BPWidget_TreasureAtlas
