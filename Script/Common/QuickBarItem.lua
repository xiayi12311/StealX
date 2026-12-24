-- 物品引用只在本模块解释。快捷栏位置、背包格号和背包 UI 排序彼此独立。
local QuickBarItem = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local Bag = UGCBackpackSystemV2
local Weapons = UGCWeaponManagerSystem
local Empty = "-"
local Config
local Actions = {Shovel="铲子", Dumbbell="哑铃", Trap="陷阱", Use="道具"}
QuickBarItem.Empty = Empty

-- 恢复同字段 DataTable 时只需指定资源路径。留空时完全使用内置配置。
local ItemTablePath = nil
local DefaultTools = {
    {ItemID=8310001, ActionType="Shovel", LockedSlot=1, SortPriority=1, bDefaultEquip=true},
    {ItemID=8310003, ActionType="Dumbbell", LockedSlot=2, SortPriority=500, bDefaultEquip=true},
    {ItemID=8310004, ActionType="Trap", LockedSlot=3, SortPriority=501, bDefaultEquip=true, bKeepWhenEmpty=true},
}

-- 只缓存配置。同类道具共用一个锁定格，默认项优先，其次按排序和 ID 选择。
function QuickBarItem.Config()
    if Config then return Config end
    local Rows = DefaultTools
    if ItemTablePath then
        Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(ItemTablePath))
        if not Rows then return end
    end
    local Index = {ByRef={}, Ordered={}, Locked={}, ByType={}, LastLocked=0}
    for _, Row in pairs(Rows) do
        local ID = Row.ItemID
        if not ID or ID < 1 or not Actions[Row.ActionType] then return end
        local Ref = "I" .. ID
        if Index.ByRef[Ref] then return end
        Index.ByRef[Ref] = Row
        Index.Ordered[#Index.Ordered+1] = Ref
    end
    if #Index.Ordered == 0 then return end
    table.sort(Index.Ordered, function(A, B)
        local X, Y = Index.ByRef[A], Index.ByRef[B]
        local AOrder, BOrder = X.SortPriority or 1000, Y.SortPriority or 1000
        if AOrder == BOrder then return X.ItemID < Y.ItemID end
        return AOrder < BOrder
    end)
    for _, Ref in ipairs(Index.Ordered) do
        local Row = Index.ByRef[Ref]
        local Pos, Kind = Row.LockedSlot or 0, Row.ActionType
        if type(Pos) ~= "number" or Pos % 1 ~= 0 or Pos < 0 or Pos > 40 then return end
        if Pos > 0 then
            if Index.ByType[Kind] and Index.ByType[Kind] ~= Pos then return end
            local Old = Index.ByRef[Index.Locked[Pos]]
            if Old and Old.ActionType ~= Kind then return end
            if not Old or (Row.bDefaultEquip and not Old.bDefaultEquip) then Index.Locked[Pos] = Ref end
            Index.ByType[Kind] = Pos
            Index.LastLocked = math.max(Index.LastLocked, Pos)
        end
    end
    Config = Index
    return Index
end

function QuickBarItem.Tool(ID)
    local Index = QuickBarItem.Config()
    local Ref = "I" .. tostring(ID)
    if Index and Index.ByRef[Ref] then return Ref, Index.ByRef[Ref] end
end

function QuickBarItem.Row(Ref)
    local Index = QuickBarItem.Config()
    return Index and Index.ByRef[Ref]
end

function QuickBarItem.IsLocked(Position)
    local Index = QuickBarItem.Config()
    return Index ~= nil and Index.Locked[Position] ~= nil
end

function QuickBarItem.LockedSlot(Ref)
    local Row = QuickBarItem.Row(Ref)
    if Row then return QuickBarItem.Config().ByType[Row.ActionType] end
end

-- 客户端与服务端共用。自由格不能容纳锁定类型，空位和宝物不能占锁定格。
function QuickBarItem.Accepts(Position, Ref)
    local Slot = QuickBarItem.LockedSlot(Ref)
    if Slot then return Position == Slot end
    return not QuickBarItem.IsLocked(Position)
end

function QuickBarItem.Treasure(bOriginal, Slot)
    return (bOriginal and "O" or "F") .. tostring(Slot)
end

function QuickBarItem.Kind(Ref)
    return string.sub(Ref, 1, 1)
end

function QuickBarItem.IsTreasure(Ref)
    local Kind = QuickBarItem.Kind(Ref)
    return Kind == "O" or Kind == "F"
end

-- 仅供本模块使用。
function QuickBarItem.Index(Ref)
    return tonumber(string.sub(Ref, 2))
end

function QuickBarItem.Find(Layout, Ref)
    for I, Value in ipairs(Layout) do
        if Value == Ref then return I end
    end
end

function QuickBarItem.FreeSlot(Layout)
    for I, Ref in ipairs(Layout) do
        if Ref == Empty and not QuickBarItem.IsLocked(I) then return I end
    end
end

-- 锁定类型只从背包替换对应格，不交换、不找空位。自由格保留原来的移动规则。
function QuickBarItem.Destination(Layout, Ref, Position)
    local From = QuickBarItem.Find(Layout, Ref)
    local Locked = QuickBarItem.LockedSlot(Ref)
    if Locked then
        if Position and Position ~= Locked then return nil, "请放入对应类型的固定格" end
        if From then return nil, "已在道具栏" end
        if not Layout[Locked] then return nil, "无效位置" end
        return Locked
    end
    if QuickBarItem.IsLocked(Position) or QuickBarItem.IsLocked(From) then return nil, "固定格只能替换同类道具" end
    if not Position then
        if From then return nil, "已在道具栏" end
        Position = QuickBarItem.FreeSlot(Layout)
        if not Position then return nil, "道具栏已满" end
    end
    if not Layout[Position] then return nil, "无效位置" end
    local Old = QuickBarItem.Row(Layout[Position])
    if not From and Old and Old.bRequired then return nil, "不能替换必备道具" end
    return Position, From
end

function QuickBarItem.Sorted(Layout)
    local List, Priorities = {}, {}
    for I, Ref in ipairs(Layout) do
        if Ref ~= Empty and not QuickBarItem.IsLocked(I) then
            local Row = QuickBarItem.Row(Ref)
            local Order = Row and Row.SortPriority or 1000
            local Pos = #List + 1
            while Pos > 1 and Priorities[Pos-1] > Order do
                Priorities[Pos], List[Pos] = Priorities[Pos-1], List[Pos-1]
                Pos = Pos - 1
            end
            Priorities[Pos], List[Pos] = Order, Ref
        end
    end
    local Result, Next = {}, 1
    for I, Ref in ipairs(Layout) do
        if QuickBarItem.IsLocked(I) then
            Result[I] = Ref
        else
            Result[I], Next = List[Next] or Empty, Next + 1
        end
    end
    return Result
end

-- 用相同规则修正正式排列和旧版本草稿。背包删除保序，快捷栏留空不挪动。
function QuickBarItem.AfterRemoval(Ref, Kind, Slot)
    if QuickBarItem.Kind(Ref) ~= Kind then return Ref end
    local N = QuickBarItem.Index(Ref)
    if N == Slot then return Empty end
    if N > Slot then return Kind .. (N - 1) end
    return Ref
end

function QuickBarItem.RemoveLayout(Layout, Kind, Slot)
    local Result, bChanged = {}, false
    for I, Ref in ipairs(Layout) do
        Result[I] = QuickBarItem.AfterRemoval(Ref, Kind, Slot)
        if Result[I] ~= Ref then bChanged = true end
    end
    if bChanged then return Result end
end

function QuickBarItem.Pack(Layout, bFolded, Granted)
    return {Version=2, Items=table.concat(Layout, ","), Folded=bFolded == nil and 2 or (bFolded and 1 or 0),
        Granted=Granted or ""}
end

function QuickBarItem.Unpack(Saved)
    local List, Seen = {}, {}
    if type(Saved) ~= "table" or (Saved.Version ~= 1 and Saved.Version ~= 2) or type(Saved.Items) ~= "string" then
        return List, nil, ""
    end
    local Legacy = {D="I8310003", T="I8310004"}
    for Token in string.gmatch(Saved.Items, "[^,]+") do
        local Ref = Token
        if Saved.Version == 1 then Ref = Legacy[Token] or string.gsub(Token, "^W", "I") end
        local bValid = string.match(Ref, "^[OFI][1-9]%d*$") ~= nil
        List[#List + 1] = bValid and not Seen[Ref] and Ref or Empty
        Seen[Ref] = true
    end
    local Granted = type(Saved.Granted) == "string" and Saved.Granted or ""
    if Saved.Folded == 2 then return List, nil, Granted end
    return List, Saved.Folded == 1, Granted
end

-- 进入编辑后只记删除操作。每个后加的引用使用自己被选中时的版本。
function QuickBarItem.Rebase(Ref, From, Current, Queue)
    if not QuickBarItem.IsTreasure(Ref) then return Ref end
    if not From or From > Current or From < Current - #Queue then return nil end
    for I = #Queue - (Current - From) + 1, #Queue do
        Ref = QuickBarItem.AfterRemoval(Ref, Queue[I].Kind, Queue[I].Slot)
    end
    return Ref
end

function QuickBarItem.Entry(State, Ref)
    if not UGCGameSystem.IsServer() then return end
    local Items = State.TreasureBag
    if QuickBarItem.Kind(Ref) == "O" then Items = State.OriginalTreasureBag end
    return Items and Items[QuickBarItem.Index(Ref)]
end

-- 仅供服务端。首次取得和必须保留独立处理，移除自选道具后不因背包刷新而重新补回。
function QuickBarItem.Inventory(PC, Layout, Granted)
    if not UGCGameSystem.IsServer() then return end
    local Index = QuickBarItem.Config()
    if not Index then return end
    local Allowed, Required, Defaults, Known, Seen = {}, {}, {}, {}, {}
    for Ref in string.gmatch(Granted or "", "I%d+") do Seen[Ref] = true end
    for _, Ref in ipairs(Index.Ordered) do
        local Row = Index.ByRef[Ref]
        local bOwned = (Bag.GetItemCountV2(PC, Row.ItemID) or 0) > 0
        local Locked = Index.ByType[Row.ActionType]
        local bKeep = Row.bKeepWhenEmpty and QuickBarItem.Find(Layout, Ref) ~= nil
        if Locked then
            -- 零数量允许保留当前格，不能以此切换到未持有的另一个物品。
            if bOwned or Layout[Locked] == Ref then Allowed[Ref] = true end
            if bOwned then Seen[Ref] = true end
        elseif bOwned or bKeep then
            Allowed[Ref] = true
            if Row.bRequired then
                Required[#Required+1] = Ref
            elseif Row.bDefaultEquip and bOwned and not Seen[Ref] then
                Defaults[#Defaults+1] = Ref
            end
            Seen[Ref] = true
        end
        if Seen[Ref] then Known[#Known+1] = Ref end
    end
    return Allowed, Required, Defaults, table.concat(Known, ",")
end

function QuickBarItem.FillRequired(Layout, Required)
    for _, Ref in ipairs(Required) do
        if not QuickBarItem.Find(Layout, Ref) then
            local I = QuickBarItem.FreeSlot(Layout)
            if not I then return Ref end
            Layout[I] = Ref
        end
    end
end

-- 仅同步格子显示所需数据，原始宝物不公开隐藏款和词条。
function QuickBarItem.Describe(State, Ref)
    if not UGCGameSystem.IsServer() then return end
    if not QuickBarItem.IsTreasure(Ref) then return Ref end
    local Item = QuickBarItem.Entry(State, Ref)
    if not Item then return Empty end
    local bOriginal = QuickBarItem.Kind(Ref) == "O"
    local bEnabled = bOriginal or GameData.OccupiesTreasureBagSlot(Item)
    return string.format("%s:%d:%d:%d", Ref, Item.TypeID, not bOriginal and Item.Hidden or 0, bEnabled and 1 or 0)
end

function QuickBarItem.TreasureView(Ref, TypeID, Hidden, bEnabled)
    if UGCGameSystem.IsServer() then return end
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    local Config = Index and Index.ByType[TypeID]
    local Icon
    if Config then
        local N = GameData.TreasureAppearanceIndex(Config, QuickBarItem.Kind(Ref) == "O", Hidden)
        Icon = GameData.TreasureArrayItem(Config.Image, N)
    end
    return {Ref = Ref, Icon = Icon, bRemovable = true, bEnabled = bEnabled, Label = "宝物"}
end

function QuickBarItem.ReadView(Text)
    if UGCGameSystem.IsServer() then return end
    local Ref, TypeID, Hidden, Available = string.match(Text, "^([^:]+):(%d+):(%d+):(%d+)$")
    if Ref then return QuickBarItem.TreasureView(Ref, tonumber(TypeID), tonumber(Hidden), Available == "1") end
    local Row = QuickBarItem.Row(Text)
    return {Ref=Text, bRemovable=Row and not Row.bRequired and not QuickBarItem.LockedSlot(Text)}
end

function QuickBarItem.MeleeID(Pawn)
    if UGCGameSystem.IsServer() or not UE.IsValid(Pawn) then return end
    local Weapon = Weapons.GetWeaponBySlot(Pawn, ESurviveWeaponPropSlot.SWPS_MeleeWeapon)
    if UE.IsValid(Weapon) then return Weapons.GetWeaponItemID(Weapon) end
end

function QuickBarItem.Present(PC, View, bEdit)
    if UGCGameSystem.IsServer() then return end
    local Ref = View.Ref
    local Kind = QuickBarItem.Kind(Ref)
    if Ref == Empty then return {Label = bEdit and "＋" or "", bEnabled = bEdit} end
    if QuickBarItem.IsTreasure(Ref) then
        local Held = PC.HeldBagTreasure and PC.HeldBagTreasure.Slot
        if Kind == "O" then Held = PC.HeldOriginalTreasureSlot end
        return {Icon = View.Icon, Label = View.Label, bSelected = Held == QuickBarItem.Index(Ref),
            bEnabled = View.bEnabled, bRemovable = true}
    end
    local Row = QuickBarItem.Row(Ref)
    if not Row then return {Label="?", bEnabled=false} end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    local Count = Bag.GetItemCountV2(PC, Row.ItemID) or 0
    local Result = {ID=Row.ItemID, bEnabled=Count > 0 and UE.IsValid(Pawn), Label=Actions[Row.ActionType],
        bRemovable=not Row.bRequired and not QuickBarItem.LockedSlot(Ref)}
    if Row.ActionType == "Shovel" then
        Result.bSelected = UE.IsValid(Pawn) and Weapons.GetCurrentWeaponSlot(Pawn) == ESurviveWeaponPropSlot.SWPS_MeleeWeapon
            and QuickBarItem.MeleeID(Pawn) == Row.ItemID
    elseif Row.ActionType == "Dumbbell" then
        local Training = UE.IsValid(Pawn) and Pawn.YXDumbbellTrainingComponent
        local Mode = Training and UE.IsValid(Training) and Training:GetInteractionMode()
        Result.bSelected = Mode == "bar_active"
        Result.bEnabled = Result.bEnabled and Mode ~= "bar_stopping"
    else
        Result.Count = Count
    end
    return Result
end

function QuickBarItem.Use(PC, Ref, Component)
    if UGCGameSystem.IsServer() then return end
    local Row = QuickBarItem.Row(Ref)
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if not Row or not UE.IsValid(Pawn) or PC:IsTrapped() then return end
    Component.SwitchTo = nil
    if Row.ActionType == "Dumbbell" and UE.IsValid(Pawn.YXDumbbellTrainingComponent)
        and Pawn.YXDumbbellTrainingComponent:GetInteractionMode() then
        Pawn.YXDumbbellTrainingComponent:RequestStow(PC)
        return
    end
    local IDs = Bag.GetItemDefineIDsByIDV2(PC, Row.ItemID)
    local Instance = GameData.TreasureArrayItem(IDs, 1)
    if not Instance then return end
    if Row.ActionType == "Shovel" then
        local Slot = ESurviveWeaponPropSlot.SWPS_MeleeWeapon
        if QuickBarItem.MeleeID(Pawn) ~= Row.ItemID then
            Component.SwitchTo = {ID=Row.ItemID, Pawn=Pawn, Expires=UGCGameSystem.GetTimeSeconds(PC)+3}
            Bag.EquipItemToAnySlotV2(PC, Instance)
            return
        end
        if Weapons.GetCurrentWeaponSlot(Pawn) == Slot then Slot = ESurviveWeaponPropSlot.SWPS_None end
        Weapons.SwitchWeaponBySlot(Pawn, Slot, true)
    else
        Bag.UseItemV2(PC, Instance)
    end
end

function QuickBarItem.Carry(PC, State, Ref)
    if not UGCGameSystem.IsServer() then return end
    if not QuickBarItem.IsTreasure(Ref) then return end
    local Entry = QuickBarItem.Entry(State, Ref)
    if not Entry then return end
    local N = QuickBarItem.Index(Ref)
    if QuickBarItem.Kind(Ref) == "O" then
        PC:C2S_CarryOriginalTreasure(N, Entry.TypeID, Entry.Scale, PC.HeldOriginalTreasureSlot == N)
    else
        PC:C2S_CarryTreasure(N, Entry.TypeID, Entry.Scale, GameData.TreasureVariant(Entry),
            PC.HeldBagTreasure.Slot == N, Entry.MutationMask or 0)
    end
end

return QuickBarItem
