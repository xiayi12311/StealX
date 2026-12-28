---@class BPWidget_TreasureBagItem_C:UUserWidget
---@field Button_Item UButton
---@field Image_Base UImage
---@field Image_Icon UImage
---@field Image_NameBar UImage
---@field TextBlock_Name UTextBlock
--Edit Below--
local BPWidget_TreasureBagItem = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

--- 初始化背包格子。
--- 执行端：仅客户端
function BPWidget_TreasureBagItem:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Add(self.OpenDetail, self)
end

--- 清理格子事件绑定。
--- 执行端：仅客户端
function BPWidget_TreasureBagItem:Destruct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Remove(self.OpenDetail, self)
    self.Bag = nil
end

--- 打开格子中的宝物详情。
--- 执行端：仅客户端
function BPWidget_TreasureBagItem:OpenDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    if self.ItemData and UE.IsValid(self.Bag) then
        self.Bag:ShowDetail(self.ItemData, self.Config, self.BagSlot, self.ItemIcon)
    end
end

--- 清空格子显示。
--- 执行端：仅客户端
function BPWidget_TreasureBagItem:ClearItem()
    if UGCGameSystem.IsServer() then return end
    self.Bag, self.BagSlot, self.Config, self.ItemData, self.ItemIcon = nil, nil, nil, nil, nil
    self.Button_Item:SetVisibility(ESlateVisibility.Collapsed)
    self.Image_Icon:SetVisibility(ESlateVisibility.Collapsed)
    self.Image_NameBar:SetVisibility(ESlateVisibility.Collapsed)
    self.TextBlock_Name:SetText("")
end

--- 设置格子内容和所属背包。
--- 执行端：仅客户端
---@param Data table 宝物数据条目
---@param Config table 宝物配置行
---@param Bag BPWidget_TreasureBag_C 所属宝物背包界面
---@param BagSlot number 宝物背包槽位序号
---@param Icon UObject|nil 宝物图标资源
function BPWidget_TreasureBagItem:SetItem(Data, Config, Bag, BagSlot, Icon)
    if UGCGameSystem.IsServer() then return end
    self.Button_Item:SetVisibility(ESlateVisibility.Visible)
    self.Image_NameBar:SetVisibility(ESlateVisibility.HitTestInvisible)
    self.Bag = Bag
    self.BagSlot = BagSlot
    self.Config = Config
    self.ItemData = Data
    self.ItemIcon = Icon
    self.TextBlock_Name:SetText(GameData.TreasureDisplayName(Config, Data))
    local V = ESlateVisibility
    local bHasIcon = UE.IsValid(Icon)
    if bHasIcon then
        self.Image_Icon:SetBrushFromTexture(Icon, false)
    end
    self.Image_Icon:SetVisibility(bHasIcon and V.HitTestInvisible or V.Collapsed)
end

return BPWidget_TreasureBagItem
