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
local Players, Handlers = {}, {}
local Attached = 0
Manager.OnPending = Delegate.New()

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

-- Handler(Key, ObjectID, Count, Sequence, Commit) 按玩家与序号去重，业务存档成功返回 true
function Manager.RegisterHandler(ID, Handler)
    if not UGCGameSystem.IsServer() then return false end
    if not IsPositiveInt(ID) or type(Handler) ~= "function" or Handlers[ID] then return false end
    Handlers[ID] = Handler
    for Key, P in pairs(Players) do
        if P.Ready and P.Record.Stage == "Consumed" and P.Record.ObjectID == ID then
            Manager.ProcessPending(Key)
        end
    end
    return true
end

-- 付费金币：按商品行自动注册交付处理器，核查只在服务端进行
-- Commit 把交付内容与结清记录写进同一次整档，返回 true 才算交付完成
local function CoinPackHandler(Key, ObjectID, Count, Sequence, Commit)
    local P = Players[Key]
    if not P or not UE.IsValid(P.State) or type(Commit) ~= "function" then return false end
    local Row, Amount = GameData.GetCoinPack()
    if not Row or Row.ItemID ~= ObjectID then return false end
    local Saved, Gain = P.State:CommitCoinPack(Amount, Count, Commit)
    if Saved and UE.IsValid(P.PC) and UE.IsValid(P.PC.YXWidgetMangerComponent) then
        P.PC.YXWidgetMangerComponent:ShowTipsUI_Server("金币已到账 +" .. Gain)
    end
    return Saved
end

local function EnsureCoinHandler()
    if not UGCGameSystem.IsServer() then return end
    local Row = GameData.GetCoinPack()
    if not Row or Handlers[Row.ItemID] then return end
    Manager.RegisterHandler(Row.ItemID, CoinPackHandler)
end

-- 扣减通知可能晚于消耗回调，未确认扣减的份数先从读到的库存里扣掉，避免读旧库存重复消耗
local function CheckCoinPack(Key)
    if not UGCGameSystem.IsServer() then return end
    local P = Players[Key]
    if not P or not P.Ready or P.Busy or P.Waiting or P.Checking or P.Record.Stage then return end
    EnsureCoinHandler()
    local Row = GameData.GetCoinPack()
    if not Row or Handlers[Row.ItemID] ~= CoinPackHandler then return end
    local Raw = Manager.GetObjectCount(Key, Row.ItemID)
    if Raw == nil then return end
    if Raw == 0 then P.PackDebt = 0 return end
    local Previous = P.PackDebt or 0
    local Available = Raw - Previous
    if Available <= 0 then return end
    P.Checking, P.PackDebt = true, Raw
    local Ok, Submitted = pcall(Manager.Use, Key, Row.ItemID, Available)
    P.Checking = false
    if not Ok or not Submitted then P.PackDebt = Previous end
    if not Ok then ugcprint("[Commerce] " .. tostring(Submitted)) end
end

local function OnPackPurchase(_, Success, Key)
    if not UGCGameSystem.IsServer() then return end
    if Success == true then CheckCoinPack(Key) end
end

local function OnInventoryChanged(_, Key)
    if not UGCGameSystem.IsServer() then return end
    if Key then
        CheckCoinPack(Key)
    else
        for PlayerKey in pairs(Players) do CheckCoinPack(PlayerKey) end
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
    local Handler = Handlers[R.ObjectID]
    if R.Stage ~= "Consumed" or not Handler then
        Pending(Key, R)
        return false
    end
    P.Busy = true
    -- Commit 让交付内容与结清记录落在同一次整档写入，避免两次独立写入之间断档
    local bCommitted = false
    local function Commit(Changes)
        if bCommitted or Players[Key] ~= P or P.Record ~= R or not P.Busy then return false end
        local Record = { Sequence = R.Sequence }
        local Data = { [ArchiveKey] = Record }
        for K, V in pairs(Changes or {}) do Data[K] = V end
        if not P.State:WriteBagChanges(Data) then return false end
        P.Record = Record
        bCommitted = true
        return true
    end
    local Ok, Done = pcall(Handler, Key, R.ObjectID, R.Count, R.Sequence, Commit)
    if not Ok then ugcprint("[Commerce] " .. tostring(Done)) end
    local Saved = false
    if Players[Key] == P then
        if bCommitted then
            Saved = true
        elseif Ok and Done == true then
            Saved = Save(P, { Sequence = R.Sequence })
        end
    end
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
        if Handlers[ID] == CoinPackHandler then
            P.PackDebt = math.max(0, (P.PackDebt or 0) - R.Count)
        end
        if not Save(P, { Sequence = R.Sequence }) then Pending(Key, R) end
    elseif Success == true and Save(P, {
        Sequence = R.Sequence, ObjectID = ID, Count = Count, Stage = "Consumed"
    }) then
        if Manager.ProcessPending(Key) and not P.Checking then CheckCoinPack(Key) end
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
    EnsureCoinHandler()
    Manager.ProcessPending(Key)
    CheckCoinPack(Key)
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
            Manager.OnBuyResult:Add(OnPackPurchase, Manager)
            Manager.OnObjectsChanged:Add(OnInventoryChanged, Manager)
            EnsureCoinHandler()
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
        Manager.OnBuyResult:Remove(OnPackPurchase, Manager)
        Manager.OnObjectsChanged:Remove(OnInventoryChanged, Manager)
        Manager.ClientReady = nil
    end
end

return Manager
