local Delegate = require("common.Delegate")

local Manager = {}

Manager.OnDataReady = Delegate.New()
Manager.OnProductsChanged = Delegate.New()
Manager.OnBuyResult = Delegate.New()
Manager.OnObjectsChanged = Delegate.New()
Manager.OnUseResult = Delegate.New()
Manager.OnCompensate = Delegate.New()
Manager.OnCompensateBatch = Delegate.New()
Manager.OnBetweenGames = Delegate.New()

local bBound = false
local Listeners = {}

local function IsPositiveInt(Value)
    return type(Value) == "number" and Value > 0 and Value % 1 == 0
end

local function PrintInvalid(Action, ProductID, Count)
    ugcprint("[YXCommerce] " .. Action .. " 参数非法 ProductID=" .. tostring(ProductID) .. " Count=" .. tostring(Count))
end

-- 官方委托把绑定对象作为首个参数传入，丢弃后原样透传其余参数
local function PassThrough(Event)
    return function(_, ...)
        Event:Broadcast(...)
    end
end

function Manager.GetBalance()
    if UGCGameSystem.IsServer() then return end
    return UGCCommoditySystem.GetTicket()
end

function Manager.GetPrice(ProductID)
    if not IsPositiveInt(ProductID) then
        PrintInvalid("GetPrice", ProductID, nil)
        return
    end
    return UGCCommoditySystem.GetSellingPriceAfterDiscount(ProductID)
end

function Manager.Buy(ProductID, Count, Icon, Desc)
    if UGCGameSystem.IsServer() then return end
    if Count == nil then Count = 1 end
    if not IsPositiveInt(ProductID) or not IsPositiveInt(Count) then
        PrintInvalid("Buy", ProductID, Count)
        return
    end
    return UGCCommoditySystem.BuyUGCCommodity2(ProductID, Icon or "", Desc or "", Count)
end

function Manager.BuyPrivilege(ProductID, Count, Icon, Desc)
    if UGCGameSystem.IsServer() then return end
    if not IsPositiveInt(ProductID) or not IsPositiveInt(Count) then
        PrintInvalid("BuyPrivilege", ProductID, Count)
        return
    end
    return UGCCommoditySystem.BuyUGCPrivilegeCommodity2(ProductID, Icon or "", Desc or "", Count)
end

function Manager.Bind()
    if bBound then return end
    if not UGCCommoditySystem then
        ugcprint("[YXCommerce] UGCCommoditySystem 不可用，未绑定")
        return
    end
    Listeners = {
        { Source = UGCCommoditySystem.UGCProductsChangedDelegate, Callback = PassThrough(Manager.OnProductsChanged) },
        { Source = UGCCommoditySystem.BuyUGCCommodityResultDelegate, Callback = PassThrough(Manager.OnBuyResult) },
        { Source = UGCCommoditySystem.UGCCommodityPlayerDataChangedDelegate, Callback = PassThrough(Manager.OnObjectsChanged) },
        { Source = UGCCommoditySystem.UseUGCCommodityResultDelegate, Callback = PassThrough(Manager.OnUseResult) },
        { Source = UGCCommoditySystem.CompensateUGCCommodityDelegate, Callback = PassThrough(Manager.OnCompensate) },
        { Source = UGCCommoditySystem.CompensateUGCCommodityBatchDelegate, Callback = PassThrough(Manager.OnCompensateBatch) },
        { Source = UGCCommoditySystem.BuyUGCCommodityResultBetweenGamesDelegate, Callback = PassThrough(Manager.OnBetweenGames) },
    }
    for _, Listener in ipairs(Listeners) do
        if Listener.Source then
            Listener.Source:Add(Listener.Callback, Manager)
        else
            ugcprint("[YXCommerce] 官方委托缺失，事件未监听")
        end
    end
    bBound = true
end

-- 幂等解绑；只移除本模块注册的监听，不影响其他绑定
function Manager.Unbind()
    if not bBound then return end
    for _, Listener in ipairs(Listeners) do
        if Listener.Source then
            Listener.Source:Remove(Listener.Callback, Manager)
        end
    end
    Listeners = {}
    bBound = false
end

local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local ArchiveKey = "CommerceTransaction"
local Players, Handlers, AutoOrder = {}, {}, {}
local VoucherNames = { Coin = "金币", Speed = "速度", Strength = "力量" }
local Attached = 0
Manager.OnPending = Delegate.New()

-- 官方无隐藏道具使用成功提示的选项，只能折叠该面板成功页；购买、失败和其他入口需恢复
local BuyTipsClass = "UGC_BuyTips_UIBP_C"
local UseSuccessText = "使用道具成功"
-- shortcut: 首次异步加载超过 0.1 秒可能漏掉，官方开放创建事件后改用事件。
local ObserveDelay = 0.1
local ObserveTimer, HiddenPanels = nil, {}

local function RestoreSuccessPanel()
    if UGCGameSystem.IsServer() then return end
    for _, Entry in ipairs(HiddenPanels) do
        if UE.IsValid(Entry.Panel) and Entry.Panel:GetVisibility() == ESlateVisibility.Collapsed then
            Entry.Panel:SetVisibility(Entry.Visibility)
        end
    end
    HiddenPanels = {}
end

local function HideUseSuccess()
    if UGCGameSystem.IsServer() then return end
    local Class = UGCObjectUtility.FindClass(BuyTipsClass)
    if not Class then return end
    for _, Widget in pairs(UGCObjectUtility.GetObjectsOfClass(Class, false) or {}) do
        if UE.IsValid(Widget) and Widget:IsInViewport() then
            local Text = Widget.TextBlock_succeed
            if UE.IsValid(Text) and Text:GetText() == UseSuccessText then
                local Panel = Text:GetParent()
                if UE.IsValid(Panel) then
                    local Visibility = Panel:GetVisibility()
                    if Visibility ~= ESlateVisibility.Collapsed then
                        HiddenPanels[#HiddenPanels + 1] = { Panel = Panel, Visibility = Visibility }
                        Panel:SetVisibility(ESlateVisibility.Collapsed)
                    end
                end
            end
        end
    end
end

local function StopObserve()
    if ObserveTimer then
        UGCTimerUtility.RemoveLuaTimer(ObserveTimer)
        ObserveTimer = nil
    end
end

local function ScheduleObserve()
    StopObserve()
    ObserveTimer = UGCTimerUtility.CreateLuaTimer(ObserveDelay, function()
        ObserveTimer = nil
        HideUseSuccess()
    end, false)
end

local function OnLocalUseResult(_, Success, Key, ID)
    if UGCGameSystem.IsServer() then return end
    local LocalKey = UGCGameSystem.GetLocalPlayerKey()
    if not IsPositiveInt(LocalKey) or tonumber(Key) ~= LocalKey then return end
    if Success == true and ID ~= nil and GameData.GetShopVoucher(ID) then
        HideUseSuccess()
        ScheduleObserve()
    else
        StopObserve()
        RestoreSuccessPanel()
    end
end

local function OnLocalBuyResult(_, Success, Key)
    if UGCGameSystem.IsServer() then return end
    local LocalKey = UGCGameSystem.GetLocalPlayerKey()
    if not IsPositiveInt(LocalKey) or tonumber(Key) ~= LocalKey then return end
    StopObserve()
    RestoreSuccessPanel()
end

function Manager.GetProducts()
    return GameData.GetCommerceProducts()
end

function Manager.GetProduct(ID)
    local Products = Manager.GetProducts()
    return Products and Products[ID]
end

function Manager.GetPurchaseLimits()
    if UGCGameSystem.IsServer() then return end
    return UGCCommoditySystem.GetUGCProductList()
end

function Manager.GetObjects(Key)
    if UGCGameSystem.IsServer() then
        if Key and Players[Key] then return UGCCommoditySystem.GetUGCCommodityList(Key) end
    elseif UGCCommoditySystem and (not Key or Key == UGCGameSystem.GetLocalPlayerKey()) then
        return UGCCommoditySystem.GetUGCCommodityList()
    end
end

function Manager.GetObjectCount(Key, ID)
    local Items = Manager.GetObjects(Key)
    if not Items then return nil end
    for _, Item in ipairs(Items) do
        if Item.CommodityID == ID then return Item.Count end
    end
    return 0
end

function Manager.HasObject(Key, ID)
    return (Manager.GetObjectCount(Key, ID) or 0) > 0
end

function Manager.IsReady(Key)
    if not UGCGameSystem.IsServer() then return Manager.GetObjects(Key) ~= nil end
    return Players[Key] ~= nil and Players[Key].Ready == true
end

-- 凭证：按 ItemID 只注册一次交付处理器，用实际消耗份数与单份面额结算
-- Commit 把交付内容与结清记录写进同一次整档，返回 true 才算交付完成
local function MakeVoucherHandler(Rule)
    return function(Key, Count, Sequence, Commit)
        local P = Players[Key]
        if not P or not UE.IsValid(P.State) or type(Commit) ~= "function" then return false end
        local Saved, Gain = P.State:CommitShopPack(Rule.Category, Rule.Amount, Count, Commit)
        if Saved and UE.IsValid(P.PC) and UE.IsValid(P.PC.YXWidgetMangerComponent) then
            P.PC.YXWidgetMangerComponent:ShowTipsUI_Server(VoucherNames[Rule.Category] .. "已到账 +" .. tostring(Gain))
        end
        return Saved
    end
end

-- 扣减通知可能晚于消耗回调，未确认扣减的份数先从读到的库存里扣掉，避免读旧库存重复消耗
-- 串行核查：一次只提交一笔消耗，结清后由回调继续按注册顺序处理下一项
local function CheckAuto(Key)
    if not UGCGameSystem.IsServer() then return end
    local P = Players[Key]
    if not P or not P.Ready or P.Busy or P.Waiting or P.Checking or P.Record.Stage then return end
    local Items = Manager.GetObjects(Key)
    if not Items then return end
    local Counts = {}
    for _, Item in ipairs(Items) do
        local ID = Item.CommodityID
        local Entry = Handlers[ID]
        if Entry and Entry.Mode == "Auto" and Counts[ID] == nil then
            Counts[ID] = tonumber(Item.Count) or 0
        end
    end
    P.AutoDebt = P.AutoDebt or {}
    for _, ID in ipairs(AutoOrder) do
        -- 上一笔已提交或已进入交付，等回调结清后再继续
        if P.Busy or P.Waiting or P.Record.Stage then return end
        local Raw = Counts[ID] or 0
        if Raw == 0 then
            P.AutoDebt[ID] = 0
        else
            local Previous = P.AutoDebt[ID] or 0
            local Available = Raw - Previous
            if Available > 0 then
                P.Checking, P.AutoDebt[ID] = true, Raw
                local Ok, Submitted = pcall(Manager.Use, Key, ID, Available)
                P.Checking = false
                if not Ok or not Submitted then P.AutoDebt[ID] = Previous end
                if not Ok then ugcprint("[Commerce] " .. tostring(Submitted)) end
            end
        end
    end
end

-- Handler(Key, Count, Sequence, Commit) 仅 Commit 成功才结清，Mode 必填 Auto 或 Manual
function Manager.RegisterHandler(ItemID, Handler, Mode)
    if not UGCGameSystem.IsServer() then return false end
    if Mode ~= "Auto" and Mode ~= "Manual" then return false end
    if not IsPositiveInt(ItemID) or type(Handler) ~= "function" or Handlers[ItemID] then return false end
    Handlers[ItemID] = { Handler = Handler, Mode = Mode }
    if Mode == "Auto" then AutoOrder[#AutoOrder + 1] = ItemID end
    for Key, P in pairs(Players) do
        if P.Ready then
            if P.Record.Stage == "Consumed" and P.Record.ObjectID == ItemID then
                Manager.ProcessPending(Key)
            end
            if Mode == "Auto" then CheckAuto(Key) end
        end
    end
    return true
end

local function OnVoucherPurchase(_, Success, Key)
    if not UGCGameSystem.IsServer() then return end
    if Success == true then CheckAuto(Key) end
end

local function OnInventoryChanged(_, Key)
    if not UGCGameSystem.IsServer() then return end
    if Key then
        CheckAuto(Key)
    else
        for PlayerKey in pairs(Players) do CheckAuto(PlayerKey) end
    end
end

local function Save(P, Record)
    if not UE.IsValid(P.State) or not P.State:SaveDataByKey(ArchiveKey, Record) then return false end
    P.Record = Record
    return true
end

local function Pending(Key, R)
    ugcprint("[Commerce] Pending " .. tostring(Key) .. " " .. tostring(R.Sequence))
    Manager.OnPending:Broadcast(Key, R.ObjectID, R.Count, R.Sequence, R.Stage)
end

-- 仅重试已确认消耗的交付，结果未知时不重扣
function Manager.ProcessPending(Key)
    if not UGCGameSystem.IsServer() then return false end
    local P = Players[Key]
    if not P or not P.Ready or P.Busy then return false end
    local R = P.Record
    if not R.Stage then return true end
    if P.Waiting or not UE.IsValid(P.State) or UGCGameSystem.GetPlayerStateByPlayerKey(Key) ~= P.State then
        return false
    end
    local Entry = Handlers[R.ObjectID]
    if R.Stage ~= "Consumed" or not Entry then
        Pending(Key, R)
        return false
    end
    local Auto, Handler = Entry.Mode == "Auto", Entry.Handler
    P.Busy = true
    -- Commit 让交付内容与结清记录落在同一次整档写入，避免两次独立写入之间断档
    local bCommitted = false
    local function Commit(Changes)
        if bCommitted or Players[Key] ~= P or P.Record ~= R or not P.Busy then return false end
        if Changes ~= nil and type(Changes) ~= "table" then return false end
        if Auto and next(Changes or {}) == nil then return false end
        local Record = { Sequence = R.Sequence }
        local Data = { [ArchiveKey] = Record }
        for K, V in pairs(Changes or {}) do
            if K == ArchiveKey then return false end
            Data[K] = V
        end
        if not P.State:WriteBagChanges(Data) then return false end
        P.Record = Record
        bCommitted = true
        return true
    end
    local Ok, Error = pcall(Handler, Key, R.Count, R.Sequence, Commit)
    if not Ok then ugcprint("[Commerce] " .. tostring(Error)) end
    local Saved = Players[Key] == P and bCommitted
    P.Busy = false
    if not Saved then Pending(Key, R) end
    return Saved
end

local function Used(_, Success, Key, ID, Count, UID)
    if not UGCGameSystem.IsServer() then return end
    local P = Players[Key]
    if not P or not P.Waiting or not UE.IsValid(P.State) then return end
    local R = P.Record
    if R.ObjectID ~= ID or R.Count ~= Count or P.State:GetArchiveUID() ~= tonumber(UID) then return end
    P.Waiting = false
    if Success == false then
        local Entry = Handlers[ID]
        if Entry and Entry.Mode == "Auto" then
            P.AutoDebt = P.AutoDebt or {}
            P.AutoDebt[ID] = math.max(0, (P.AutoDebt[ID] or 0) - R.Count)
        end
        if not Save(P, { Sequence = R.Sequence }) then Pending(Key, R) end
    elseif Success == true and Save(P, {
        Sequence = R.Sequence, ObjectID = ID, Count = Count, Stage = "Consumed"
    }) then
        if Manager.ProcessPending(Key) and not P.Checking then CheckAuto(Key) end
    else
        Pending(Key, R)
    end
end

function Manager.Use(Key, ID, Count)
    if not UGCGameSystem.IsServer() then return false end
    local P = Players[Key]
    if not bBound or not UGCCommoditySystem.UseUGCCommodityResultDelegate
        or not P or not P.Ready or P.Record.Stage or not Handlers[ID] or not IsPositiveInt(Count)
        or not UE.IsValid(P.PC) or not UE.IsValid(P.State)
        or UGCGameSystem.GetPlayerControllerByPlayerKey(Key) ~= P.PC
        or UGCGameSystem.GetPlayerStateByPlayerKey(Key) ~= P.State
        or (Manager.GetObjectCount(Key, ID) or 0) < Count then return false end
    local R = { Sequence = P.Record.Sequence + 1, Stage = "Using", ObjectID = ID, Count = Count }
    if not Save(P, R) then return false end
    P.Waiting = true
    local Ok, Error = pcall(UGCCommoditySystem.UseUGCCommodity2, P.PC, ID, nil, nil, Count, false)
    if not Ok then
        ugcprint("[Commerce] " .. tostring(Error))
        if P.Waiting then Pending(Key, R) end
        return false
    end
    return true
end

local function TryReady(Key, State)
    local P = Players[Key]
    if not P or P.Ready or not UE.IsValid(State) or not State.bArchiveInited
        or not State:GetArchiveUID() or UGCGameSystem.GetPlayerStateByPlayerKey(Key) ~= State then return end
    local R = State:GetDataByKey(ArchiveKey, { Sequence = 0 })
    if type(R) ~= "table" or not (R.Sequence == 0 or IsPositiveInt(R.Sequence))
        or (R.Stage ~= nil and (not IsPositiveInt(R.ObjectID) or not IsPositiveInt(R.Count)
            or (R.Stage ~= "Using" and R.Stage ~= "Consumed"))) then
        ugcprint("[Commerce] Invalid archive " .. tostring(Key))
        return
    end
    P.State, P.Record, P.Ready = State, R, true
    Manager.ProcessPending(Key)
    CheckAuto(Key)
    Manager.OnDataReady:Broadcast(Key)
end

function Manager.ArchiveReady(State)
    if not UGCGameSystem.IsServer() then return end
    TryReady(UGCGameSystem.GetPlayerKeyByPlayerState(State), State)
end

function Manager.ObjectsReady(PC)
    if not UGCGameSystem.IsServer() then return end
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    if not IsPositiveInt(Key) or not PC.bCommerceAttached
        or UGCGameSystem.GetPlayerControllerByPlayerKey(Key) ~= PC then return end
    PC.CommerceKey = Key
    if not Players[Key] or Players[Key].PC ~= PC then Players[Key] = { PC = PC } end
    TryReady(Key, UGCGameSystem.GetPlayerStateByPlayerKey(Key))
end

local function ClientReady()
    if UGCGameSystem.IsServer() then return end
    local Key = UGCGameSystem.GetLocalPlayerKey()
    if IsPositiveInt(Key) and Manager.IsReady(Key) and not Manager.ClientReady then
        Manager.ClientReady = true
        Manager.OnDataReady:Broadcast(Key)
    end
end

function Manager.Attach(PC)
    if PC.bCommerceAttached then return end
    PC.bCommerceAttached = true
    Attached = Attached + 1
    if Attached == 1 then
        Manager.OnUseResult:Add(Used, Manager)
        Manager.OnObjectsChanged:Add(ClientReady, Manager)
        Manager.Bind()
        ClientReady()
        if UGCGameSystem.IsServer() then
            Manager.OnBuyResult:Add(OnVoucherPurchase, Manager)
            Manager.OnObjectsChanged:Add(OnInventoryChanged, Manager)
        else
            Manager.OnUseResult:Add(OnLocalUseResult, Manager)
            Manager.OnBuyResult:Add(OnLocalBuyResult, Manager)
        end
    end
end

function Manager.Detach(PC)
    if not PC.bCommerceAttached then return end
    PC.bCommerceAttached = false
    local Key = PC.CommerceKey
    if Players[Key] and Players[Key].PC == PC then Players[Key] = nil end
    PC.CommerceKey = nil
    Attached = Attached - 1
    if Attached == 0 then
        Manager.Unbind()
        Manager.OnUseResult:Remove(Used, Manager)
        Manager.OnObjectsChanged:Remove(ClientReady, Manager)
        Manager.OnBuyResult:Remove(OnVoucherPurchase, Manager)
        Manager.OnObjectsChanged:Remove(OnInventoryChanged, Manager)
        Manager.OnUseResult:Remove(OnLocalUseResult, Manager)
        Manager.OnBuyResult:Remove(OnLocalBuyResult, Manager)
        StopObserve()
        RestoreSuccessPanel()
        Manager.ClientReady = nil
    end
end

-- 内置凭证含历史档位，需在模块返回前先占住 ItemID，外部注册不可覆盖
if UGCGameSystem.IsServer() then
    for _, Rule in ipairs(GameData.GetShopVouchers()) do
        if not Manager.RegisterHandler(Rule.ItemID, MakeVoucherHandler(Rule), "Auto") then
            ugcprint("[Commerce] 内置凭证注册失败 ItemID=" .. tostring(Rule and Rule.ItemID))
        end
    end
end

return Manager
