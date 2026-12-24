-- 仅供客户端主栏使用。把同一组格子挂进 V2 全屏背包的装备区，详情弹窗仍由原生界面管理。
local Backpack = {}
local Item = UGCGameSystem.UGCRequire("Script.Common.QuickBarItem")
local UI, V = UGCWidgetUtility, ESlateVisibility
local RootPath = "/Game/UGC/UITemplate/Asset/Backpack/Arts_UI/UIBP/Backpack/UGC_BackpackMain_Full_UIBP.UGC_BackpackMain_Full_UIBP_C"
local DetailPath = "/Game/UGC/UITemplate/Asset/Backpack/Arts_UI/UIBP/UGC_Backpack_OpenAPI/UGC_ItemDetails_Open_UIBP.UGC_ItemDetails_Open_UIBP_C"
local DropPath = "/Game/UGC/UITemplate/CommonUI/DragDrop/UGCCommonDragDropItem.UGCCommonDragDropItem_C"

-- 仅供本模块使用。只查询全屏背包类，背包组件的 MainUI 是配置数组。
function Backpack.GetPanel(Bar)
    if UGCGameSystem.IsServer() then return end
    local Cached = Bar.BackpackPanel
    if UE.IsValid(Cached) and UI.IsWidgetAddedToSlot(Cached) then
        if Cached:GetVisibility() ~= V.Collapsed and Cached:GetVisibility() ~= V.Hidden then return Cached end
        return
    end
    if not UE.IsValid(Bar.BackpackClass) then Bar.BackpackClass = UE.LoadClass(RootPath) end
    if not UE.IsValid(Bar.BackpackClass) then return end
    for _, Panel in ipairs(UI.GetAllWidgetsOfClass(Bar.BackpackClass, true) or {}) do
        Bar.BackpackPanel = Panel
        if Panel:GetVisibility() ~= V.Collapsed and Panel:GetVisibility() ~= V.Hidden then return Panel end
    end
end

-- 仅供本模块使用。按原画布底部居中，层级只在装备区内部有效。
function Backpack.Mount(Bar, Parent)
    if UGCGameSystem.IsServer() then return end
    local Panel = Bar.CanvasPanel_Bar
    Panel:RemoveFromParent()
    local Slot = Parent:AddChildToCanvas(Panel)
    Slot:SetAnchors({Minimum=Vector2D.New(.5,1), Maximum=Vector2D.New(.5,1)})
    Slot:SetAlignment(Vector2D.New(.5,1))
    Slot:SetZOrder(4)
end

-- 仅供本模块使用。近战槽不计入背包容量，只在列表末尾的空位补它的原始 DefineID。
function Backpack.AppendMelee(Bar, Context, Group, Index, Size)
    if UGCGameSystem.IsServer() or not Group or not Group.ItemDatas then return end
    local Items = Group.ItemDatas
    Size = Size or #Items
    local Used = Context.GetUseCount()
    if not Used or not Size or Size < 1 or Index ~= math.floor(Used / Size) then return end
    local Pos = Used % Size + 1
    if not Items[Pos] or Items[Pos].State ~= 0 or Items[Pos].ItemDefineID then return end
    local Equipped = UGCBackpackSystemV2.GetEquippedItemBySlotName(Bar.PC, "EquipmentSlot.Core.MeleeSlot")
    local ID = Equipped and Equipped.TypeSpecificID
    local _, Row = Item.Tool(ID)
    if not Row or Row.ActionType ~= "Shovel" then return end
    for _, Cell in ipairs(Items) do
        if Cell.ItemDefineID and Cell.ItemDefineID.InstanceID == Equipped.InstanceID then return end
    end
    Items[Pos] = {ItemDefineID=Equipped, Count=1, State=1}
    local Selected = Bar.Native.Inner.SelectData
    if Selected and Selected.ItemDefineID and Selected.ItemDefineID.InstanceID == Equipped.InstanceID
        and Selected.ItemDefineID.TypeSpecificID == ID then
        Group.bShowExpandBut = true
        Group.SelectItem = Selected.ItemDefineID
    end
end

-- 仅供本模块使用。V2 的 3 是使用样式、5 是全丢、7 是销毁。新增按钮只走自定义事件。
function Backpack.Actions(Original, Define, Kind, ...)
    if UGCGameSystem.IsServer() then return end
    local Buttons = Original(Define, Kind, ...)
    if Kind ~= "BattleBackpack" or not Define then return Buttons end
    local _, Row = Item.Tool(Define.TypeSpecificID)
    local Result = {}
    for _, Info in ipairs(Buttons or {}) do
        local bNative = Info.FuncType == 0
        if not bNative or (Info.FuncIdx ~= 7 and not (Row and Row.ActionType == "Shovel" and Info.FuncIdx == 5)) then
            Result[#Result+1] = Info
        end
    end
    if Row then Result[#Result+1] = {FuncType=0, FuncIdx=3, bQuickEquip=true} end
    return Result
end

-- 仅供本模块使用。只装饰当前列表提供的查询和按钮回调，保留 V2 的排序、选中、详情和拖动。
function Backpack.BindList(Bar)
    if UGCGameSystem.IsServer() then return end
    local N = Bar.Native
    local List = N.Inner.BackpackListContainer:GetChildAt(0)
    if not UE.IsValid(List) or not List.Context then return end
    local Context = List.Context
    local Actions = Context.GetExpandContext and Context.GetExpandContext()
    if not Actions or not Context.GetGroupDatas then return end
    local Group, Buttons = Context.GetGroupDatas, Actions.GetAvailableBtnFuncList
    local Display, Event = Actions.GetBtnFuncDisplay, Actions.OnEvent
    local function GetGroup(Index, Size, ...)
        local Data = Group(Index, Size, ...)
        if Bar.Native == N then Backpack.AppendMelee(Bar, Context, Data, Index, Size) end
        return Data
    end
    local function GetButtons(Define, Kind, ...)
        return Backpack.Actions(Buttons, Define, Kind, ...)
    end
    local function GetLabel(Info, ...)
        if Info and Info.bQuickEquip then return "装备" end
        return Display(Info, ...)
    end
    local function OnEvent(Name, Data, ...)
        if Name == "OnExpandBtnClick" and Data and Data.FuncInfo and Data.FuncInfo.bQuickEquip then
            if UE.IsValid(Bar) and Bar.Native == N and Data.DataType == "BattleBackpack" and Data.SelectItem then
                Bar.Component:EquipItem({ItemDefineID=Data.SelectItem})
            end
            return
        end
        return Event(Name, Data, ...)
    end
    N.List = List
    N.Unbind = function()
        if Context.GetGroupDatas == GetGroup then Context.GetGroupDatas = Group end
        if Actions.GetAvailableBtnFuncList == GetButtons then Actions.GetAvailableBtnFuncList = Buttons end
        if Actions.GetBtnFuncDisplay == GetLabel then Actions.GetBtnFuncDisplay = Display end
        if Actions.OnEvent == OnEvent then Actions.OnEvent = Event end
    end
    Context.GetGroupDatas, Actions.GetAvailableBtnFuncList = GetGroup, GetButtons
    Actions.GetBtnFuncDisplay, Actions.OnEvent = GetLabel, OnEvent
    List:Refresh()
end

-- 仅供本模块使用。原生详情是独立画布。只调整它的层级，保留位置、尺寸和命中规则。
function Backpack.UpdateDetails(Bar)
    if UGCGameSystem.IsServer() then return end
    local N = Bar.Native
    if not N.Selected then return end
    if not N.Details and UE.IsValid(N.DetailClass) then
        for _, Widget in ipairs(UI.GetAllWidgetsOfClass(N.DetailClass, false) or {}) do
            local Canvas = Widget:GetParent()
            if UE.IsValid(Canvas) and UE.GetName(Canvas) == "CanvasPanel_ItemDetailsRight" then
                local Slot = UI.SlotAsCanvasSlot(Canvas)
                if UE.IsValid(Slot) then
                    N.Details, N.OriginalZ = Slot, Slot:GetZOrder()
                    Slot:SetZOrder(math.max(5, N.OriginalZ))
                    break
                end
            end
        end
    end
end

-- 仅供本模块使用。当前背包关闭时提交，保留进入背包前未完成的编辑。
function Backpack.Attach(Bar, Panel)
    if UGCGameSystem.IsServer() then return end
    local Inner = Panel.BackpackUIBP
    if not UE.IsValid(Inner) or not UE.IsValid(Inner.EquipWidget) then return end
    local Host = Inner.EquipWidget:GetParent()
    if not UE.IsValid(Host) or not Host.AddChildToCanvas then return end
    Bar:ResetDrag()
    local Native = {Panel=Panel, Inner=Inner, Host=Host, Previous=Inner.EquipWidget:GetVisibility(),
        Home=Bar.CanvasPanel_Bar:GetParent(), Targets={}, EditLabel=Bar.Text_Edit:GetText(),
        bStandalone=not Bar.Draft, DropClass=UE.LoadClass(DropPath),
        DetailClass=UE.LoadClass(DetailPath)}
    Bar.Native = Native
    Inner.EquipWidget:SetVisibility(V.Collapsed)
    Backpack.Mount(Bar, Host)
    Backpack.BindList(Bar)
    if Bar.Draft then Bar:Layout() else Bar:BeginEdit() end
end

function Backpack.Detach(Bar, bClosing)
    if UGCGameSystem.IsServer() or not Bar.Native then return end
    local Native = Bar.Native
    Bar:ResetDrag()
    if Native.Unbind then Native.Unbind() end
    if UE.IsValid(Native.Details) then Native.Details:SetZOrder(Native.OriginalZ) end
    for _, Target in ipairs(Native.Targets) do
        if UE.IsValid(Target) then
            Target.OnDragSuccess:Remove(Target.OnQuickDrop, Bar)
            Target:RemoveFromParent()
        end
    end
    if UE.IsValid(Native.Inner) and UE.IsValid(Native.Inner.EquipWidget) then
        Native.Inner.EquipWidget:SetVisibility(Native.Previous)
    end
    Bar.Native = nil
    Bar.Text_Edit:SetText(Native.EditLabel)
    Bar.Button_Edit:SetIsEnabled(true)
    if UE.IsValid(Native.Home) then Backpack.Mount(Bar, Native.Home) end
    if bClosing then return end
    Bar:Touch()
    if Native.bStandalone and Bar.Draft then
        if Native.bChanged then Bar:Done() else Bar:Cancel() end
        return
    end
    Bar:Layout()
end

function Backpack.Bounds(Bar)
    if UGCGameSystem.IsServer() then return end
    local N = Bar.Native
    local Geo = N.Host:GetCachedGeometry()
    local Rect = UI.GetLocalSize(Geo)
    N.W, N.H = Rect.X, Rect.Y
    local Left = 0
    if UE.IsValid(N.List) then
        Left = UI.AbsoluteToLocal(Geo, UI.GetAbsolutePosition(N.List:GetCachedGeometry())).X
    end
    N.LeftWidth = Left > 0 and Left or Rect.X
    return Rect.X, Rect.Y, 0, 54
end

-- 仅供本模块使用。原生列表已在拖动时才开启落点，平时由快捷格处理点击和长按。
function Backpack.AddTarget(Bar, Pos)
    if UGCGameSystem.IsServer() then return end
    local N = Bar.Native
    if not UE.IsValid(N.DropClass) then return end
    local Target = UserWidget.NewWidgetObjectBP(Bar.PC, N.DropClass)
    if not UE.IsValid(Target) then return end
    local Slot = Bar.CanvasPanel_Bar:AddChildToCanvas(Target)
    Slot:SetZOrder(10)
    Target:RegisterDragDropData({type="QuickBar", Position=Pos}, EDragDropMode and EDragDropMode.DDM_Drop or 2)
    Target.OnQuickDrop = function(Owner, Source, Destination)
        if Owner.Native ~= N or not Owner.Draft then return end
        local ID = N.DragID
        for _, Data in ipairs({Source, Destination}) do
            if type(Data) == "table" and Data.type == "BattleBackpack" then ID = Data.ItemID or ID end
        end
        if ID then Owner.Component:EquipItem({ItemID=ID}, Pos) end
    end
    Target.OnDragSuccess:Add(Target.OnQuickDrop, Bar)
    Target:SetVisibility(V.Collapsed)
    N.Targets[Pos] = Target
end

function Backpack.Arrange(Bar, Width, Buttons)
    if UGCGameSystem.IsServer() then return end
    local N, Cols, Step, L = Bar.Native, Bar.ColumnCount, Bar.Step, Bar.Length
    Bar.Button_Done:SetVisibility(V.Collapsed)
    Bar.Button_Cancel:SetVisibility(V.Collapsed)
    local Left = Bar.bCanSort and Width*.34 or 0
    Bar.Button_Edit:SetVisibility(V.Visible)
    Bar.Place(Bar.Button_Edit, Left, -Buttons, Width-Left, Buttons)
    Bar.Image_Hint:SetVisibility(V.HitTestInvisible)
    Bar.Text_Hint:SetVisibility(V.HitTestInvisible)
    Bar.Text_Hint:SetText("固定格可替换同类道具，宝物长按换位")
    Bar.Place(Bar.Image_Hint, 0, -54, Width, 44)
    Bar.Place(Bar.Text_Hint, 0, -52, Width, 40)
    for I = 1, #Bar.Cells do
        if not N.Targets[I] then Backpack.AddTarget(Bar, I) end
        if N.Targets[I] then Bar.Place(N.Targets[I], (I-1)%Cols*Step, math.floor((I-1)/Cols)*Step, L, L) end
    end
end

function Backpack.Refresh(Bar)
    if UGCGameSystem.IsServer() then return end
    local N, Seen = Bar.Native, {}
    for _, View in ipairs(Bar.Draft or Bar.Current) do Seen[View.Ref] = true end
    -- 背包所有格子占满时没有可追加的显示位置，保留已装备铲子的快捷入口。
    N.ButtonID = N.Selected
    local Selected = N.Selected and Item.Tool(N.Selected)
    local Label = N.Selected and "无法放入道具栏" or "请在右侧选择道具"
    if Selected then
        Label = Seen[Selected] and "已在道具栏" or (Item.LockedSlot(Selected) and "装备" or "放入道具栏")
    elseif not N.Selected and Bar.Melee and UE.IsValid(N.List) and N.List.Context.GetUseCount() >= N.List.Context.GetTotalGrid() then
        local Ref, Row = Item.Tool(Bar.Melee)
        if Row and Row.ActionType == "Shovel" and not Seen[Ref] then
            N.ButtonID, Selected, Label = Bar.Melee, Ref, "放回铲子"
        end
    end
    Bar.Text_Edit:SetText(Label)
    Bar.Button_Edit:SetIsEnabled(Selected ~= nil and not Seen[Selected])
end

function Backpack.Update(Bar, Now)
    if UGCGameSystem.IsServer() then return end
    local N = Bar.Native
    if not N and (Bar.Waiting or Bar.Pending or Bar.OpenBag or (not UE.IsValid(Bar.BackpackPanel) and Now < (Bar.NextBagCheck or 0))) then return end
    Bar.NextBagCheck = Now + .3
    local Panel = Backpack.GetPanel(Bar)
    if N and Panel ~= N.Panel then Backpack.Detach(Bar) return end
    if not Panel then return end
    if not N then Backpack.Attach(Bar, Panel) return end
    if not UE.IsValid(N.List) then
        if N.Unbind then N.Unbind() N.Unbind = nil end
        Backpack.BindList(Bar)
    end
    local Geo = N.Host:GetCachedGeometry()
    local Size = UI.GetLocalSize(Geo)
    local Left = UE.IsValid(N.List) and UI.AbsoluteToLocal(Geo, UI.GetAbsolutePosition(N.List:GetCachedGeometry())).X
    if not Bar.PressInfo and (Size.X ~= N.W or Size.Y ~= N.H or (Left and Left > 0 and math.abs(Left-N.LeftWidth) > .5)) then
        Bar:Layout()
    end
    local Selection = N.Inner.SelectData
    local ID = Selection and Selection.ItemDefineID and Selection.ItemDefineID.TypeSpecificID
    if N.Selected ~= ID then
        N.Selected = ID
        Backpack.UpdateDetails(Bar)
        Backpack.Refresh(Bar)
    end
    local Drag = N.Inner.DraggingDefineID
    local DragID = Drag and Drag.TypeSpecificID
    if DragID ~= N.DragID then
        N.DragID = DragID
        for _, Target in ipairs(N.Targets) do Target:SetVisibility(DragID and V.Visible or V.Collapsed) end
    end
end

return Backpack
