---@class BPWidget_TreasureAtlasItem_C:UUserWidget
---@field Button_Item UButton
---@field Image_Base UImage
---@field Image_Icon UImage
---@field TextBlock_Name UTextBlock
--Edit Below--
local BPWidget_TreasureAtlasItem = {}

local AtlasLockedBase = { R = 0.28, G = 0.28, B = 0.28, A = 1 }
local AtlasLockedIcon = { R = 0, G = 0, B = 0, A = 0.72 }
local AtlasUnlockedIcon = { R = 1, G = 1, B = 1, A = 1 }

local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

--- 初始化图鉴条目。
--- 执行端：仅客户端
function BPWidget_TreasureAtlasItem:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Add(self.OpenDetail, self)
end

--- 清理条目绑定。
--- 执行端：仅客户端
function BPWidget_TreasureAtlasItem:Destruct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Item.OnClicked:Remove(self.OpenDetail, self)
    self.Atlas = nil
end

--- 打开当前条目详情。
--- 执行端：仅客户端
function BPWidget_TreasureAtlasItem:OpenDetail()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    if UE.IsValid(self.Atlas) then self.Atlas:ShowDetail(self.TypeID) end
end

--- 设置图鉴条目及解锁状态。
--- 执行端：仅客户端
---@param ID number 宝物类型编号
---@param Row table 对应的数据表配置行
---@param bUnlocked boolean 是否已解锁该宝物
---@param Atlas BPWidget_TreasureAtlas_C 所属图鉴界面
function BPWidget_TreasureAtlasItem:SetTreasure(ID, Row, bUnlocked, Atlas)
    if UGCGameSystem.IsServer() then return end
    self.Atlas, self.TypeID = Atlas, ID
    self.TextBlock_Name:SetText(bUnlocked and Row.Name or string.format("#%03d  ???", ID))
    local Icon = GameData.TreasureArrayItem(Row.Image, GameData.TreasureAppearanceIndex(Row, false, 0))
    if not UE.IsValid(Icon) then Icon = GameData.TreasureArrayItem(Row.Image, 1) end
    if not UE.IsValid(Icon) then
        self.Image_Icon:SetVisibility(ESlateVisibility.Collapsed)
        return
    end
    self.Image_Icon:SetBrushFromTexture(Icon, false)
    -- 黑色消除原图 RGB，保留透明轮廓，与中性底色混合得到灰色剪影。
    if not bUnlocked then
        self.Image_Base:SetColorAndOpacity(AtlasLockedBase)
    end
    self.Image_Icon:SetColorAndOpacity(bUnlocked and AtlasUnlockedIcon or AtlasLockedIcon)
    self.Image_Icon:SetVisibility(ESlateVisibility.HitTestInvisible)
end

return BPWidget_TreasureAtlasItem
