---@class BPWidget_QuickSlot_C:UUserWidget
--Edit Below--
local BPWidget_QuickSlot = {}
local V = ESlateVisibility

function BPWidget_QuickSlot:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Use.OnPressed:Add(self.Press, self)
    self.Button_Use.OnReleased:Add(self.Release, self)
    self.Button_Use.OnClicked:Add(self.Click, self)
    self.Button_Option.OnClicked:Add(self.Option, self)
end

function BPWidget_QuickSlot:Destruct()
    if UGCGameSystem.IsServer() then return end
    self.Button_Use.OnPressed:Remove(self.Press, self)
    self.Button_Use.OnReleased:Remove(self.Release, self)
    self.Button_Use.OnClicked:Remove(self.Click, self)
    self.Button_Option.OnClicked:Remove(self.Option, self)
    self.Bar, self.Data = nil, nil
end

function BPWidget_QuickSlot:Press()
    if UGCGameSystem.IsServer() then return end
    self.bDragged = false
    if UE.IsValid(self.Bar) and not self.bPicker then self.Bar:Press(self.Position) end
end

function BPWidget_QuickSlot:Release()
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.Bar) and not self.bPicker then self.bDragged = self.Bar:Release(self.Position) end
end

function BPWidget_QuickSlot:Click()
    if UGCGameSystem.IsServer() then return end
    if self.bDragged or not UE.IsValid(self.Bar) then return end
    if self.bPicker then self.Bar:SelectShovel(self.Position) else self.Bar:Click(self.Position) end
end

function BPWidget_QuickSlot:Option()
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.Bar) then self.Bar:Option(self.Position) end
end

-- 异步返回时按当前格子的内容绘制。宝物沿用背包图标，不伪造 V2 实例。
function BPWidget_QuickSlot:PaintNative()
    if UGCGameSystem.IsServer() then return end
    local Data = self.Data
    if not Data or not Data.ID or not UE.IsValid(self.CommonItem) then return end
    if self.NativeID ~= Data.ID then
        self.CommonItem:SetItemInfo({Item = Data.ID, Count = 1})
        self.NativeID = Data.ID
    end
    self.CommonItem:SetIsSelect(Data.bSelected == true)
    self.CanvasPanel_Native:SetVisibility(V.HitTestInvisible)
    self.Text_Mark:SetVisibility(V.Collapsed)
end

function BPWidget_QuickSlot:Present(Data, bEdit, bForced)
    if UGCGameSystem.IsServer() then return end
    self.Data = Data
    self.Image_Rim:SetColorAndOpacity(Data.bSelected and {R=1,G=.72,B=.14,A=1} or {R=.55,G=.66,B=.72,A=.68})
    self.Button_Use:SetIsEnabled(not bForced and (bEdit or Data.bEnabled == true))
    self:SetRenderOpacity((bEdit and not bForced or Data.bEnabled or bForced and Data.bRemovable) and 1 or .56)
    local bOption = bEdit and (Data.bRemovable or not bForced and Data.bHasOptions)
    self.Button_Option:SetVisibility(bOption and V.Visible or V.Collapsed)
    if bOption then self.Text_Option:SetText(Data.bRemovable and "×" or "▲") end
    self.CanvasPanel_Native:SetVisibility(V.Collapsed)
    self.Image_Art:SetVisibility(V.Collapsed)
    self.Text_Mark:SetText(Data.Label or "")
    self.Text_Mark:SetVisibility(V.HitTestInvisible)
    self.Text_Count:SetText(Data.Count and tostring(Data.Count) or "")
    if Data.Icon and UE.IsValid(Data.Icon) then
        self.Image_Art:SetBrushFromTexture(Data.Icon, false)
        self.Image_Art:SetVisibility(V.HitTestInvisible)
        self.Text_Mark:SetVisibility(V.Collapsed)
    elseif Data.ID then
        if UE.IsValid(self.CommonItem) then
            self:PaintNative()
        elseif not self.bLoading then
            self.bLoading = true
            UGCBackpackSystemV2.CreateCommonItemWidget(self.CanvasPanel_Native, function(Widget)
                if not UE.IsValid(self) then return end
                self.bLoading = false
                if UE.IsValid(Widget) then
                    self.CommonItem = Widget
                    self:PaintNative()
                end
            end)
        end
    end
end

return BPWidget_QuickSlot
