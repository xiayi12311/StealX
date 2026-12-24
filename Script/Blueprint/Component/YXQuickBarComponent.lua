---@class YXQuickBarComponent_C:UActorComponent
---@field SlotCount int32
---@field bRemoveDisplayedTreasure bool
--Edit Below--
local YXQuickBarComponent = {}
local Item = UGCGameSystem.UGCRequire("Script.Common.QuickBarItem")
local Bag = UGCBackpackSystemV2

-- 仅供本组件使用。快捷栏始终使用定长数组，空位不影响后续引用。
function YXQuickBarComponent:Capacity()
    local Config = Item.Config()
    return math.max(3, Config and Config.LastLocked or 0, math.min(40, math.floor(self.SlotCount or 10)))
end

function YXQuickBarComponent:ReceiveBeginPlay()
    YXQuickBarComponent.SuperClass.ReceiveBeginPlay(self)
    self.Queue = {}
    self:BindInventory()
    if UGCGameSystem.IsServer() then self:RefreshInventory() end
end

function YXQuickBarComponent:BindInventory()
    local PC = self:GetOwner()
    if not UE.IsValid(PC) then return end
    local Inventory = Bag.GetBackpackComponentV2(PC)
    if not UE.IsValid(Inventory) or self.Inventory == Inventory then return end
    self:UnbindInventory()
    self.Inventory = Inventory
    for _, Name in ipairs({"ItemAddDelegateV2","ItemRemoveDelegateV2","ItemUpdateDelegateV2"}) do
        if Inventory[Name] then Inventory[Name]:Add(self.OnInventoryChanged, self) end
    end
end

-- 仅供本组件使用。背包组件可能晚于控制器创建。
function YXQuickBarComponent:UnbindInventory()
    if UE.IsValid(self.Inventory) then
        for _, Name in ipairs({"ItemAddDelegateV2","ItemRemoveDelegateV2","ItemUpdateDelegateV2"}) do
            if self.Inventory[Name] then self.Inventory[Name]:Remove(self.OnInventoryChanged, self) end
        end
    end
    self.Inventory = nil
end

function YXQuickBarComponent:ReceiveEndPlay()
    self:UnbindInventory()
    self.View, self.Queue = nil, nil
    YXQuickBarComponent.SuperClass.ReceiveEndPlay(self)
end

function YXQuickBarComponent:OnInventoryChanged()
    if self.bInventoryDirty then return end
    self.bInventoryDirty = true
    UGCTimerUtility.CreateLuaTimer(0.1, function()
        if not UE.IsValid(self) or not self.Queue then return end
        self.bInventoryDirty = false
        if UGCGameSystem.IsServer() then
            self:RefreshInventory()
        elseif UE.IsValid(self.View) then
            self.View:RefreshItems()
        end
    end, false)
end

-- 固定格先保留同类选择。旧档的宝物尽量原位保留，被挤出的引用按原顺序补空。
function YXQuickBarComponent:RefreshInventory()
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetOwner()
    if not UE.IsValid(PC) or not PC.bQuickInventoryReady then return end
    self:BindInventory()
    local State = PC:GetTreasureBagState()
    if not State or not State.QuickLayout or not State.OriginalTreasureBag then return end
    local Allowed, Required, Defaults, Granted = Item.Inventory(PC, State.QuickLayout, State.QuickGranted)
    if not Allowed then return end
    local Layout, Displaced, Selected = {}, {}, {}
    local Capacity = self:Capacity()
    local Locked = Item.Config().Locked
    for I = 1, Capacity do Layout[I] = Locked[I] or Item.Empty end
    for I, Ref in ipairs(State.QuickLayout) do
        local Target = Item.LockedSlot(Ref)
        if Target then
            if Allowed[Ref] and (I == Target or not Selected[Target]) then
                Layout[Target], Selected[Target] = Ref, true
            end
        else
            local bKeep = Allowed[Ref]
            if Item.IsTreasure(Ref) then
                local Entry = Item.Entry(State, Ref)
                bKeep = Entry and not self:ShouldRemove(Ref, Entry)
            end
            if bKeep then
                if Locked[I] or I > Capacity then
                    Displaced[#Displaced + 1] = Ref
                else
                    Layout[I] = Ref
                end
            end
        end
    end
    Item.FillRequired(Layout, Displaced)
    local Pending = Item.FillRequired(Layout, Required)
    Item.FillRequired(Layout, Defaults)
    if not State:SaveQuickLayout(Layout, State.bQuickFolded, Granted) then return end
    self.Pending = Pending
    self:Publish(State)
end

-- 仅供本组件使用。未编号展台的 TableID 也是 0，需要同时看场景实例。
function YXQuickBarComponent:ShouldRemove(Ref, Entry)
    if not UGCGameSystem.IsServer() then return false end
    return self.bRemoveDisplayedTreasure ~= false and Item.Kind(Ref) == "F"
        and ((Entry.TableID or 0) ~= 0 or (UE.IsValid(Entry.Actor) and Entry.Actor:IsPlaced()))
end

-- 仅供服务端调用。客户端不接触词条等私有数据，也不占用已鉴定背包的分页请求。
function YXQuickBarComponent:Publish(State)
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetOwner()
    if not UE.IsValid(PC) or not PC.bQuickInventoryReady or #State.QuickLayout ~= self:Capacity() then return end
    local Fields = {}
    for I, Ref in ipairs(State.QuickLayout) do Fields[I] = Item.Describe(State, Ref) end
    local Fold = State.bQuickFolded == nil and 2 or (State.bQuickFolded and 1 or 0)
    PC.QuickBarSnapshot = table.concat({State.QuickRevision, Fold, self.Pending or Item.Empty,
        self.LastAck or 0, self.Result or 0, table.concat(Fields, ",")}, "|")
end

-- 背包和正式快捷栏已经一起落盘。编辑中的副本在提交时才消费队列。
function YXQuickBarComponent:OnBagRemoved(State, Kind, Slot)
    if not UGCGameSystem.IsServer() then return end
    if self.bEditing and self.Queue then
        if #self.Queue >= 128 then table.remove(self.Queue, 1) end
        self.Queue[#self.Queue + 1] = {Kind = Kind, Slot = Slot}
    end
    self:RefreshInventory()
end

-- 仅供本组件使用。物品一律按实际持有的 ID 校验，宝物按背包修订号重放删除队列。
function YXQuickBarComponent:ResolveDraft(State, Payload, Required, Tools)
    if not UGCGameSystem.IsServer() or not self.bEditing then return end
    local Layout, Seen = {}, {}
    for Part in string.gmatch(Payload, "[^,]+") do
        local Ref, Rev = string.match(Part, "^([OF][1-9]%d*)@(%d+)$")
        if Ref then
            Rev = tonumber(Rev)
            Ref = Item.Rebase(Ref, Rev, State.QuickRevision, self.Queue)
            if not Ref then return end
            if Ref ~= Item.Empty then
                local Entry = Item.Entry(State, Ref)
                if not Entry then return end
                if Item.Kind(Ref) == "F" then
                    local PC = self:GetOwner()
                    if not PC.YX_TreasureComponent:GetBagItemStatus(Entry, UGCGameSystem.GetPlayerKeyByPlayerController(PC)) then
                        local bBound = false
                        for _, Current in ipairs(State.QuickLayout) do
                            if Ref == Current then bBound = true end
                        end
                        if self:ShouldRemove(Ref, Entry) then
                            Ref = Item.Empty
                        elseif not bBound then
                            return
                        end
                    end
                end
            end
        elseif Part == Item.Empty or Tools[Part] then
            Ref = Part
        else
            return
        end
        if not Item.Accepts(#Layout + 1, Ref) then return end
        local Key = Ref
        local Previous = Seen[Key]
        if Previous then
            -- 背包删格后重新选中同一件宝物，保留旧引用在草稿中的位置，不挪动其他格。
            if not Rev or Previous.Revision == Rev then return end
            if Previous.Revision < Rev then
                Ref = Item.Empty
            else
                Layout[Previous.Position] = Item.Empty
            end
        end
        if Ref ~= Item.Empty then Seen[Key] = {Position = #Layout + 1, Revision = Rev} end
        Layout[#Layout + 1] = Ref
    end
    if #Layout ~= self:Capacity() then return end
    for _, Ref in ipairs(Required) do
        if Item.Find(State.QuickLayout, Ref) and not Seen[Ref] then return end
    end
    return Layout
end

-- 仅供本组件使用。普通背包只传选中的宝物，在服务端的当前排列中找空位。
function YXQuickBarComponent:AppendTreasure(State, Payload)
    if not UGCGameSystem.IsServer() or self.Pending or self.bEditing then return end
    local Ref, Revision = string.match(Payload, "^([OF][1-9]%d*)@(%d+)$")
    if not Ref or tonumber(Revision) ~= State.QuickRevision then return end
    local Entry = Item.Entry(State, Ref)
    if not Entry then return end
    if Item.Kind(Ref) == "F" then
        local PC = self:GetOwner()
        if not PC.YX_TreasureComponent:GetBagItemStatus(Entry, UGCGameSystem.GetPlayerKeyByPlayerController(PC)) then return end
    end
    local Free = Item.FreeSlot(State.QuickLayout)
    if not Free then return end
    local Layout = {}
    for I, Old in ipairs(State.QuickLayout) do
        if Ref == Old then return end
        Layout[I] = Old
    end
    Layout[Free] = Ref
    return Layout
end

function YXQuickBarComponent:HandleRequest(Action, Serial, Payload)
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetOwner()
    if not PC.bQuickInventoryReady or type(Serial) ~= "number" or Serial < 0 or Serial > 2147483647
        or Serial % 1 ~= 0 or type(Payload) ~= "string" or #Payload > 1280 then return end
    local State = PC:GetTreasureBagState()
    if not State or not State.QuickLayout or #State.QuickLayout ~= self:Capacity() then return end
    if Action == "use" then
        local Ref = State.QuickLayout[tonumber(Payload)]
        if Ref and Serial == State.QuickRevision and not self.Pending then Item.Carry(PC, State, Ref) end
        return
    end
    if Action == "begin" then
        self.bEditing = true
        return
    end
    if Action == "cancel" then
        self.bEditing, self.Queue = false, {}
        return
    end
    if Serial <= (self.LastAck or 0) then return end
    local Layout, Fold = State.QuickLayout, State.bQuickFolded
    local Allowed, Required = Item.Inventory(PC, Layout, State.QuickGranted)
    if not Allowed then return end
    if Action == "edit" then
        Layout = self:ResolveDraft(State, Payload, Required, Allowed)
    elseif Action == "pin" then
        Layout = self:AppendTreasure(State, Payload)
    elseif Action == "fold" and (Payload == "1" or Payload == "0") then
        Fold = Payload == "1"
    elseif Action == "replace" and self.Pending then
        local Pos, Revision, OldRef = string.match(Payload, "^(%d+):(%d+):([OFI]%d+)$")
        Pos = tonumber(Pos)
        local Old = OldRef and Item.Row(OldRef)
        if tonumber(Revision) == State.QuickRevision and Pos and not Item.IsLocked(Pos) and Layout[Pos] == OldRef
            and (not Old or not Old.bRequired) and Allowed[self.Pending] and not Item.Find(Layout, self.Pending) then
            local Copy = {}
            for I, Ref in ipairs(Layout) do Copy[I] = Ref end
            Layout = Copy
            Layout[Pos] = self.Pending
        else
            Layout = nil
        end
    else
        return
    end
    self.LastAck, self.Result = Serial, 0
    if Layout then
        local Pending = Item.FillRequired(Layout, Required)
        if State:SaveQuickLayout(Layout, Fold) then
            self.Pending, self.Result = Pending, 1
        end
    end
    if Action == "edit" or Action == "replace" then self.bEditing, self.Queue = false, {} end
    self:Publish(State)
end

-- 客户端只提交意图。状态、必备物品和保存结果由所属控制器回传。
function YXQuickBarComponent:Send(Action, Payload, Serial)
    if UGCGameSystem.IsServer() then return end
    local PC = self:GetOwner()
    UnrealNetwork.CallUnrealRPC(PC, PC, "RPC_QuickBar", Action, Serial or 0, Payload or "")
end

function YXQuickBarComponent:UseSlot(Pos, View, Revision)
    if UGCGameSystem.IsServer() then return end
    self.SwitchTo = nil
    if Item.IsTreasure(View.Ref) then
        self:Send("use", tostring(Pos), Revision)
    elseif View.Ref ~= Item.Empty then
        Item.Use(self:GetOwner(), View.Ref, self)
    end
end

function YXQuickBarComponent:AddTreasure(bOriginal, Data)
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(self.View) or not Data or not Data.BagSlot then return false end
    local Ref = Item.Treasure(bOriginal, Data.BagSlot)
    return self.View:AddTreasure(Item.TreasureView(Ref, Data.TypeID, Data.Hidden, true), Data.QuickRevision)
end

-- 背包详情和拖放共用。只提交物品标识，服务端按背包和格子类型验证。
function YXQuickBarComponent:EquipItem(Data, Position)
    if UGCGameSystem.IsServer() then return false end
    if not Data or not UE.IsValid(self.View) then return false end
    local ID = Data.ItemID or (Data.ItemDefineID and Data.ItemDefineID.TypeSpecificID)
    local Ref = Item.Tool(ID)
    if not Ref or (Bag.GetItemCountV2(self:GetOwner(), ID) or 0) < 1 then
        self.View:Tip("该物品无法放入道具栏")
        return false
    end
    return self.View:EquipTool(Ref, Position)
end

return YXQuickBarComponent
