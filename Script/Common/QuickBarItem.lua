-- 物品引用只在本模块解释。快捷栏位置、背包格号和背包 UI 排序彼此独立。
local QuickBarItem = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local Bag = UGCBackpackSystemV2
local Weapons = UGCWeaponManagerSystem
local Shovels = {8310001}
local Props = { D = 8310003, T = 8310004 }
local Empty = "-"
QuickBarItem.Empty = Empty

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

function QuickBarItem.Find(Layout, Kind)
    for I, Ref in ipairs(Layout) do
        if QuickBarItem.Kind(Ref) == Kind then return I end
    end
end

function QuickBarItem.Sorted(Layout)
    local List = {}
    for _, Kind in ipairs({"W", "D", "T"}) do
        local I = QuickBarItem.Find(Layout, Kind)
        if I then List[#List + 1] = Layout[I] end
    end
    for _, Ref in ipairs(Layout) do
        if QuickBarItem.IsTreasure(Ref) then List[#List + 1] = Ref end
    end
    for I = #List + 1, #Layout do List[I] = Empty end
    return List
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

function QuickBarItem.Pack(Layout, bFolded)
    return { Version = 1, Items = table.concat(Layout, ","), Folded = bFolded == nil and 2 or (bFolded and 1 or 0) }
end

function QuickBarItem.Unpack(Saved)
    local List = {}
    if type(Saved) ~= "table" or Saved.Version ~= 1 or type(Saved.Items) ~= "string" then
        return List, nil
    end
    local Seen = {}
    for Ref in string.gmatch(Saved.Items, "[^,]+") do
        local Key = QuickBarItem.IsTreasure(Ref) and Ref or QuickBarItem.Kind(Ref)
        local bValid = Props[Ref] or string.match(Ref, "^[OFW][1-9]%d*$")
        List[#List + 1] = bValid and not Seen[Key] and Ref or Empty
        Seen[Key] = true
    end
    if Saved.Folded == 2 then return List, nil end
    return List, Saved.Folded == 1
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

function QuickBarItem.OwnedShovels(PC)
    local List = {}
    for _, ID in ipairs(Shovels) do
        if (Bag.GetItemCountV2(PC, ID) or 0) > 0 then List[#List + 1] = "W" .. ID end
    end
    return List
end

-- 必备功能按类别只占一格。陷阱全部部署后仍保留入口。以后若要自动加入宝物，在入包通知上单独增加可选策略。
function QuickBarItem.Required(PC, Layout)
    if not UGCGameSystem.IsServer() then return end
    local Required = {}
    local Owned = QuickBarItem.OwnedShovels(PC)
    if Owned[1] then Required[#Required + 1] = Owned[1] end
    for _, Ref in ipairs({"D","T"}) do
        if QuickBarItem.Find(Layout, Ref) or (Bag.GetItemCountV2(PC, Props[Ref]) or 0) > 0 then
            Required[#Required + 1] = Ref
        end
    end
    return Required, Owned
end

function QuickBarItem.FillRequired(Layout, Required)
    for _, Ref in ipairs(Required) do
        if not QuickBarItem.Find(Layout, QuickBarItem.Kind(Ref)) then
            local I = QuickBarItem.Find(Layout, Empty)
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
    return { Ref = Text }
end

function QuickBarItem.Present(PC, View, bEdit, bChoice)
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
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    local ID = Props[Ref] or QuickBarItem.Index(Ref)
    local Count = Bag.GetItemCountV2(PC, ID) or 0
    local Result = {ID = ID, bEnabled = Count > 0 and UE.IsValid(Pawn)}
    if Kind == "W" then
        Result.Label, Result.bHasOptions = "铲子", bChoice
        Result.bSelected = UE.IsValid(Pawn) and Weapons.GetCurrentWeaponSlot(Pawn) == ESurviveWeaponPropSlot.SWPS_MeleeWeapon
    elseif Kind == "D" then
        local Training = UE.IsValid(Pawn) and Pawn.YXDumbbellTrainingComponent
        local Mode = Training and UE.IsValid(Training) and Training:GetInteractionMode()
        Result.Label, Result.bSelected = "哑铃", Mode == "bar_active"
        Result.bEnabled = Result.bEnabled and Mode ~= "bar_stopping"
    else
        Result.Label, Result.Count = "陷阱", Count
    end
    return Result
end

function QuickBarItem.Use(PC, Ref)
    if UGCGameSystem.IsServer() then return end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if not UE.IsValid(Pawn) or PC:IsTrapped() then return end
    if Ref == "D" and UE.IsValid(Pawn.YXDumbbellTrainingComponent) and Pawn.YXDumbbellTrainingComponent:GetInteractionMode() then
        Pawn.YXDumbbellTrainingComponent:RequestStow(PC)
        return
    end
    local ID = Props[Ref] or QuickBarItem.Index(Ref)
    local IDs = Bag.GetItemDefineIDsByIDV2(PC, ID)
    local Instance = GameData.TreasureArrayItem(IDs, 1)
    if not Instance then return end
    if QuickBarItem.Kind(Ref) == "W" then
        local Slot = ESurviveWeaponPropSlot.SWPS_MeleeWeapon
        local Weapon = Weapons.GetWeaponBySlot(Pawn, Slot)
        if not UE.IsValid(Weapon) or (#Shovels > 1 and Weapons.GetWeaponItemID(Weapon) ~= ID) then
            Bag.EquipItemToAnySlotV2(PC, Instance)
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
