---@class BPWidget_QuickBar_C:UUserWidget
---@field Button_Cancel UButton
---@field Button_Done UButton
---@field Button_Edit UButton
---@field Button_Fold UButton
---@field Button_Sort UButton
---@field CanvasPanel_Bar UCanvasPanel
---@field Image_Hint UImage
---@field Text_Cancel UTextBlock
---@field Text_Done UTextBlock
---@field Text_Edit UTextBlock
---@field Text_Fold UTextBlock
---@field Text_Hint UTextBlock
---@field Text_Sort UTextBlock
---@field SlotSize float
---@field Columns int32
---@field Gap float
---@field BottomMargin float
---@field AdjustWidth float
---@field FoldOpacity float
---@field EditScale float
---@field DragDelay float
---@field IdleTimeout float
---@field bCanDrag bool
---@field bCanSort bool
---@field bStartExpanded bool
---@field KeepRows int32
---@field bCloseBagAfterAdd bool
--Edit Below--
local BPWidget_QuickBar = {}
local Item = UGCGameSystem.UGCRequire("Script.Common.QuickBarItem")
local V, UI = ESlateVisibility, UGCWidgetUtility
local SlotPath = "Asset/UI/BPWidget_QuickSlot.BPWidget_QuickSlot_C"

function BPWidget_QuickBar:Construct()
    if UGCGameSystem.IsServer() then return end
    self.Cells, self.Picker, self.Buttons = {}, {}, {}
    self.CanvasPanel_Bar:SetVisibility(V.Collapsed)
    self.SlotClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(SlotPath))
    for Name, Action in pairs({Edit=self.BeginEdit, Fold=self.Fold, Sort=self.Sort, Done=self.Done, Cancel=self.Cancel}) do
        local Button = self["Button_" .. Name]
        Button.OnClicked:Add(Action, self)
        self.Buttons[Button] = Action
    end
    self:Connect()
    self.Timer = UGCTimerUtility.CreateLuaTimer(.1, function()
        if UE.IsValid(self) then self:Update() end
    end, true, nil, nil, false, false)
end

function BPWidget_QuickBar:Connect()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or not UE.IsValid(PC.YXQuickBarComponent) or not UE.IsValid(self.SlotClass) then return end
    self.PC, self.Component = PC, PC.YXQuickBarComponent
    self.Component.View = self
    self.Component:BindInventory()
    self:Receive(PC.QuickBarSnapshot)
    self.Changed = PC:GetQuickBarChanged()
    self.Changed:Add(self.Receive, self)
    self.Held = PC:GetHeldBagTreasureChanged()
    self.Original = PC:GetOriginalTreasureBagChanged()
    self.Held:Add(self.RefreshItems, self)
    self.Original:Add(self.RefreshItems, self)
end

function BPWidget_QuickBar:Destruct()
    if UGCGameSystem.IsServer() then return end
    if self.Timer then UGCTimerUtility.RemoveLuaTimer(self.Timer) end
    self.Timer = nil
    if self.Changed then self.Changed:Remove(self.Receive, self) end
    if self.Held then self.Held:Remove(self.RefreshItems, self) end
    if self.Original then self.Original:Remove(self.RefreshItems, self) end
    for Button, Action in pairs(self.Buttons or {}) do Button.OnClicked:Remove(Action, self) end
    if UE.IsValid(self.Component) and self.Component.View == self then
        self.Component.View = nil
        if self.Draft and not self.Waiting then self.Component:Send("cancel") end
    end
    for _, List in ipairs({self.Cells, self.Picker}) do
        for _, Cell in ipairs(List) do Cell:RemoveFromParent() end
    end
    self.Component, self.PC, self.Draft, self.PressInfo = nil, nil, nil, nil
    self.Current, self.Waiting, self.Pending = nil, nil, nil
    self.OpenBag, self.DetailOnAck = nil, nil
end

function BPWidget_QuickBar:Tip(Text)
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.PC.YXWidgetMangerComponent) then self.PC.YXWidgetMangerComponent:ShowTipsUI(Text) end
end

function BPWidget_QuickBar:Receive(Snapshot)
    if UGCGameSystem.IsServer() or not Snapshot then return end
    local Revision, Fold, Pending, Ack, Result, Data = string.match(Snapshot, "^(%d+)|(%d+)|([^|]+)|(%d+)|(%d+)|(.+)$")
    if not Revision then return end
    self.Revision, self.Serial = tonumber(Revision), math.max(self.Serial or 0, tonumber(Ack))
    self.Current = {}
    for Token in string.gmatch(Data, "[^,]+") do
        local View = Item.ReadView(Token)
        View.Version = self.Revision
        self.Current[#self.Current + 1] = View
    end
    self.Pending = Pending ~= Item.Empty and Pending or nil
    self.bFolded = Fold == "1" or (Fold == "2" and not self.bStartExpanded)
    if self.Waiting and tonumber(Ack) >= self.Waiting then
        self.Waiting, self.Draft, self.PressInfo, self.bPickerOpen = nil, nil, nil, nil
        local Choice = self.DetailOnAck
        self.DetailOnAck = nil
        if Result ~= "1" then
            self:Tip("道具栏保存失败，已恢复当前排列")
        elseif Choice and UE.IsValid(self.OpenBag) and self.OpenBag.Selection == Choice then
            self.OpenBag:HideDetail()
        end
    end
    if not self.Draft then self:Layout() end
end

-- 仅供本控件使用。原点固定在栏底中央，增加行数时向上扩展。
function BPWidget_QuickBar.Place(Widget, X, Y, W, H)
    if UGCGameSystem.IsServer() then return end
    local Slot = UI.SlotAsCanvasSlot(Widget)
    Slot:SetPosition(Vector2D.New(X, Y))
    Slot:SetSize(Vector2D.New(W, H))
end

function BPWidget_QuickBar:Cell(List, I)
    if UGCGameSystem.IsServer() then return end
    if not List[I] then
        local Widget = UserWidget.NewWidgetObjectBP(self.PC, self.SlotClass)
        self.CanvasPanel_Bar:AddChildToCanvas(Widget)
        Widget.Bar, Widget.Position, Widget.bPicker = self, I, List == self.Picker
        List[I] = Widget
    end
    return List[I]
end

function BPWidget_QuickBar:Layout()
    if UGCGameSystem.IsServer() or not self.Current then return end
    local List = self.Draft or self.Current
    local bForced = self.Pending ~= nil and not self.Draft
    local bEdit = self.Draft ~= nil or bForced
    local Cols = math.min(#List, math.max(1, math.floor(self.Columns)))
    local Rows = math.ceil(#List / Cols)
    if not bEdit and self.bFolded then Rows = math.max(0, math.min(Rows, self.KeepRows or 0)) end
    local Screen = UI.GetViewportSize()
    local Scale = math.max(.01, UI.GetViewportScale())
    local W, H = Screen.X / Scale, Screen.Y / Scale
    self.ScreenX, self.ScreenY = Screen.X, Screen.Y
    local Gap = math.min(16, math.max(0, self.Gap))
    local L = math.max(54, self.SlotSize * (bEdit and math.max(1, self.EditScale) or 1))
    local Width = Cols * L + (Cols - 1) * Gap
    local Buttons = bEdit and 41 or 32
    local Height = Rows * (L + Gap) + Buttons
    local Extra = bForced and 56 or (self.bPickerOpen and L + Gap or 0)
    local Margin = math.max(0, self.BottomMargin)
    local Fit = math.max(.1, math.min(1, (W - 32) / Width, (H - Margin - 24) / (Height + Extra)))
    local Panel = self.CanvasPanel_Bar
    Panel:SetVisibility(V.SelfHitTestInvisible)
    Panel:SetRenderTransformPivot(Vector2D.New(.5,1))
    Panel:SetRenderScale(Vector2D.New(Fit, Fit))
    BPWidget_QuickBar.Place(Panel, 0, -Margin, Width, Height)
    self.Length, self.Step, self.ColumnCount = L, L + Gap, Cols
    for I = 1, #List do
        local Cell = self:Cell(self.Cells, I)
        Cell:SetVisibility(I <= Rows * Cols and V.SelfHitTestInvisible or V.Collapsed)
        BPWidget_QuickBar.Place(Cell, ((I - 1) % Cols) * self.Step, math.floor((I - 1) / Cols) * self.Step, L, L)
    end
    local EditWidth = math.min(Width * .66, L * math.max(.6, self.AdjustWidth))
    local Third = (Width - 2 * Gap) / 3
    local function PlaceButton(Button, bShow, Left, Size)
        Button:SetVisibility(bShow and V.Visible or V.Collapsed)
        if bShow then BPWidget_QuickBar.Place(Button, Left, -Buttons, Size, Buttons) end
    end
    PlaceButton(self.Button_Edit, not bEdit, 0, EditWidth)
    PlaceButton(self.Button_Fold, not bEdit, EditWidth + Gap, Width - EditWidth - Gap)
    self.Text_Fold:SetText(self.bFolded and "▲" or "▼")
    self.Button_Fold:SetRenderOpacity(math.max(.1, math.min(1, self.FoldOpacity)))
    PlaceButton(self.Button_Sort, self.Draft and self.bCanSort, 0, Third)
    PlaceButton(self.Button_Cancel, self.Draft, Third + Gap, Third)
    PlaceButton(self.Button_Done, self.Draft, 2 * (Third + Gap), Third)
    self.Image_Hint:SetVisibility(bForced and V.HitTestInvisible or V.Collapsed)
    self.Text_Hint:SetVisibility(bForced and V.HitTestInvisible or V.Collapsed)
    if bForced then
        local Tool = Item.Present(self.PC, {Ref=self.Pending})
        self.Text_Hint:SetText("获得" .. Tool.Label .. "，点击 × 移出一件宝物")
        BPWidget_QuickBar.Place(self.Image_Hint, 0, -56, Width, 46)
        BPWidget_QuickBar.Place(self.Text_Hint, 0, -54, Width, 42)
    end
    for _, Widget in ipairs(self.Picker) do Widget:SetVisibility(V.Collapsed) end
    if self.bPickerOpen then
        local Size = math.min(L, Width / #self.Choices)
        for I, Ref in ipairs(self.Choices) do
            local Widget = self:Cell(self.Picker, I)
            BPWidget_QuickBar.Place(Widget, (I - 1) * Size, -Size - Gap, Size - Gap, Size - Gap)
            Widget:SetVisibility(V.SelfHitTestInvisible)
            Widget:Present(Item.Present(self.PC, {Ref=Ref}), false, false)
        end
    end
    self:RefreshItems()
end

function BPWidget_QuickBar:RefreshItems()
    if UGCGameSystem.IsServer() or not self.Current or not UE.IsValid(self.PC) then return end
    local bForced = self.Pending ~= nil and not self.Draft
    if self.Draft then self.Choices = Item.OwnedShovels(self.PC) end
    for I, View in ipairs(self.Draft or self.Current) do
        local Data = Item.Present(self.PC, View, self.Draft ~= nil, self.Draft and #self.Choices > 1)
        self.Cells[I]:Present(Data, self.Draft ~= nil or bForced, bForced)
    end
end

function BPWidget_QuickBar:Touch()
    if UGCGameSystem.IsServer() then return end
    self.ActiveAt = UGCGameSystem.GetTimeSeconds(self.PC)
end

function BPWidget_QuickBar:BeginEdit()
    if UGCGameSystem.IsServer() or self.Waiting or self.Draft or self.Pending or not self.Current then return end
    self:Touch()
    self.Draft = {}
    for I, View in ipairs(self.Current) do self.Draft[I] = View end
    self.Component:Send("begin")
    self:Layout()
end

function BPWidget_QuickBar:Submit(Action, Payload)
    if UGCGameSystem.IsServer() or self.Waiting then return end
    self.Serial = self.Serial + 1
    self.Waiting = self.Serial
    self:Touch()
    self.Component:Send(Action, Payload, self.Serial)
end

function BPWidget_QuickBar:Done()
    if UGCGameSystem.IsServer() or not self.Draft or self.Waiting then return end
    local Tokens = {}
    for I, View in ipairs(self.Draft) do
        local Ref = View.Ref
        Tokens[I] = Item.IsTreasure(Ref) and Ref .. "@" .. View.Version or Ref
    end
    self:Submit("edit", table.concat(Tokens, ","))
end

function BPWidget_QuickBar:Cancel()
    if UGCGameSystem.IsServer() or not self.Draft or self.Waiting then return end
    self:ResetDrag()
    self.Component:Send("cancel")
    self.Draft, self.bPickerOpen = nil, nil
    self:Layout()
end

function BPWidget_QuickBar:Fold()
    if UGCGameSystem.IsServer() or self.Draft or self.Pending or self.Waiting then return end
    self.bFolded = not self.bFolded
    self:Layout()
    self:Submit("fold", self.bFolded and "1" or "0")
end

function BPWidget_QuickBar:Sort()
    if UGCGameSystem.IsServer() or not self.Draft or self.Waiting then return end
    self:Touch()
    local Keys, Views = {}, {}
    for I, View in ipairs(self.Draft) do
        Keys[I] = View.Ref
        Views[View.Ref] = View
    end
    for I, Key in ipairs(Item.Sorted(Keys)) do self.Draft[I] = Views[Key] end
    self.bPickerOpen = false
    self:Layout()
end

function BPWidget_QuickBar:Click(Pos)
    if UGCGameSystem.IsServer() or self.Waiting then return end
    self:Touch()
    if self.Draft then
        if self.Draft[Pos].Ref == Item.Empty then
            self.PC.YXWidgetMangerComponent:ShowUIByName("TreasureBag")
        end
    elseif not self.Pending then
        self.Component:UseSlot(Pos, self.Current[Pos], self.Revision)
    end
end

function BPWidget_QuickBar:Option(Pos)
    if UGCGameSystem.IsServer() or self.Waiting then return end
    self:Touch()
    local View = (self.Draft or self.Current)[Pos]
    if self.Pending and not self.Draft and View.bRemovable then
        self:Submit("replace", table.concat({Pos, self.Revision, View.Ref}, ":"))
    elseif self.Draft then
        if View.bRemovable then
            self.Draft[Pos] = {Ref = Item.Empty}
            self.bPickerOpen = false
        else
            self.bPickerOpen = not self.bPickerOpen
            self.ShovelPosition = Pos
        end
        self:Layout()
    end
end

function BPWidget_QuickBar:SelectShovel(Pos)
    if UGCGameSystem.IsServer() or self.Waiting or not self.bPickerOpen or not self.Draft then return end
    self:Touch()
    if self.Choices[Pos] then self.Draft[self.ShovelPosition] = {Ref=self.Choices[Pos]} end
    self.bPickerOpen = false
    self:Layout()
end

function BPWidget_QuickBar:AddTreasure(View, Version)
    if UGCGameSystem.IsServer() or not self.Current or self.Waiting then return false end
    self:Touch()
    Version = Version or self.Revision
    local Free
    for I, Bound in ipairs(self.Draft or self.Current) do
        if Bound.Ref == View.Ref and Bound.Version == Version then
            self:Tip("该宝物已在道具栏")
            return false
        end
        if Bound.Ref == Item.Empty and not Free then Free = I end
    end
    if not Free or (self.Pending and not self.Draft) then
        self:Tip("道具栏已满")
        return false
    end
    if self.Draft then
        View.Version = Version
        self.Draft[Free] = View
        self:Layout()
        if self.bCloseBagAfterAdd and UE.IsValid(self.OpenBag) then self.OpenBag:HideDetail() end
    else
        -- 服务端确认时只收起这次选择的详情，保留背包和之后选中的其他宝物。
        self.DetailOnAck = self.bCloseBagAfterAdd and UE.IsValid(self.OpenBag) and self.OpenBag.Selection or nil
        self:Submit("pin", View.Ref .. "@" .. Version)
    end
    return true
end

function BPWidget_QuickBar:OnBagVisibility(Bag, bCarryAction)
    if UGCGameSystem.IsServer() then return end
    -- 关闭或重新打开背包时，让旧请求的详情失效。
    self.OpenBag, self.DetailOnAck = Bag, nil
    self:Touch()
    if not Bag and bCarryAction and self.Draft then self:Done() end
end

-- 移动端优先取落在当前格子的手指。鼠标和触摸都从视口像素换算到栏内坐标。
function BPWidget_QuickBar:Pointer(Press)
    if UGCGameSystem.IsServer() then return end
    local Geo = self.CanvasPanel_Bar:GetCachedGeometry()
    local Origin = UI.GetAbsolutePosition(UI.GetViewportWidgetGeometry())
    local function Convert(X, Y)
        return UI.AbsoluteToLocal(Geo, Vector2D.New(Origin.X + X, Origin.Y + Y))
    end
    if self.PC.GetInputTouchState and Press.Finger ~= false then
        for I = Press.Finger or 0, Press.Finger or 4 do
            local X, Y, bHeld = self.PC:GetInputTouchState(I)
            if type(X) == "boolean" then bHeld, X, Y = X, Y, bHeld end
            if bHeld and type(X) == "number" and type(Y) == "number" then
                local Point = Convert(X,Y)
                if Press.Finger or self:IndexAt(Point) == Press.Position then
                    Press.Finger = I
                    return Point
                end
            end
        end
        if Press.Finger then return Press.Last end
    end
    local X, Y, Other = self.PC:GetMousePosition()
    if type(X) == "boolean" then X, Y = Y, Other end
    if X and Y then return Convert(X,Y) end
end

function BPWidget_QuickBar:IndexAt(Point)
    if UGCGameSystem.IsServer() or not Point or not self.Draft then return end
    local X, Y = math.floor(Point.X / self.Step), math.floor(Point.Y / self.Step)
    if X < 0 or Y < 0 or X >= self.ColumnCount or Point.X % self.Step > self.Length or Point.Y % self.Step > self.Length then return end
    local Index = Y * self.ColumnCount + X + 1
    if Index <= #self.Draft then return Index end
end

function BPWidget_QuickBar:Press(Pos)
    if UGCGameSystem.IsServer() or self.Waiting or self.PressInfo or not self.Draft then return end
    self:Touch()
    if not self.bCanDrag or self.Draft[Pos].Ref == Item.Empty or self.bPickerOpen then return end
    local Info = {Position = Pos, Start = self.ActiveAt}
    self.PressInfo = Info
    Info.Last = self:Pointer(Info)
end

function BPWidget_QuickBar:Track()
    if UGCGameSystem.IsServer() then return end
    local Press = self.PressInfo
    if not Press or not self.Draft then return end
    local Point = self:Pointer(Press) or Press.Last
    if not Point then return end
    if not Press.Last or Point.X ~= Press.Last.X or Point.Y ~= Press.Last.Y then
        self:Touch()
    elseif Press.bMoving then
        return
    end
    Press.Last = Point
    if not Press.bMoving then
        if self:IndexAt(Point) ~= Press.Position then self.PressInfo = nil return end
        if UGCGameSystem.GetTimeSeconds(self.PC) - Press.Start < self.DragDelay then return end
        Press.bMoving = true
        UI.SlotAsCanvasSlot(self.Cells[Press.Position]):SetZOrder(20)
    end
    local X = (Press.Position - 1) % self.ColumnCount * self.Step
    local Y = math.floor((Press.Position - 1) / self.ColumnCount) * self.Step
    self.Cells[Press.Position]:SetRenderTranslation(Vector2D.New(Point.X - X - self.Length/2, Point.Y - Y - self.Length/2))
end

-- 拖动跟随界面刷新，背包同步和超时检查仍使用低频计时器。
function BPWidget_QuickBar:Tick(MyGeometry, InDeltaTime)
    if UGCGameSystem.IsServer() or not self.PressInfo then return end
    self:Track()
end

function BPWidget_QuickBar:ResetDrag()
    if UGCGameSystem.IsServer() then return end
    local Press = self.PressInfo
    self.PressInfo = nil
    if Press and Press.bMoving then
        local Cell = self.Cells[Press.Position]
        Cell:SetRenderTranslation(Vector2D.New(0,0))
        UI.SlotAsCanvasSlot(Cell):SetZOrder(0)
    end
end

function BPWidget_QuickBar:Release(Pos)
    if UGCGameSystem.IsServer() then return end
    local Press = self.PressInfo
    if not Press or Pos ~= Press.Position then return false end
    self:ResetDrag()
    if not Press.bMoving then return false end
    self:Touch()
    local Target = self:IndexAt(self:Pointer(Press) or Press.Last)
    if Target then self.Draft[Pos], self.Draft[Target] = self.Draft[Target], self.Draft[Pos] end
    self:RefreshItems()
    return true
end

function BPWidget_QuickBar:Update()
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(self.Component) then self:Connect() return end
    if not self.Current or not UE.IsValid(self.PC) then return end
    local Now = UGCGameSystem.GetTimeSeconds(self.PC)
    if self.Waiting and Now - self.ActiveAt > 6 then
        self.Waiting, self.DetailOnAck = nil, nil
        self:Cancel()
        self:Tip("道具栏确认超时，请重试")
    end
    if self.Draft and not self.Waiting and not self.OpenBag and Now - self.ActiveAt >= math.max(1, self.IdleTimeout) then
        self:Cancel()
        if not self.bFolded and not self.Pending then self:Fold() end
    end
    if self.PressInfo then return end
    local Screen = UI.GetViewportSize()
    if self.ScreenX ~= Screen.X or self.ScreenY ~= Screen.Y then self:Layout() end
    -- 装备切换和举铃收尾不会改变物品数量。
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self.PC)
    local Weapon, Mode
    if UE.IsValid(Pawn) then
        Weapon = UGCWeaponManagerSystem.GetCurrentWeaponSlot(Pawn)
        if UE.IsValid(Pawn.YXDumbbellTrainingComponent) then Mode = Pawn.YXDumbbellTrainingComponent:GetInteractionMode() end
    end
    if Pawn ~= self.Pawn or Weapon ~= self.Weapon or Mode ~= self.Mode then
        self.Pawn, self.Weapon, self.Mode = Pawn, Weapon, Mode
        self:RefreshItems()
    end
end

return BPWidget_QuickBar
