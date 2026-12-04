-- Res：资源表统一入口
-- 读取 YX_ResourceTable：行 = 资源类型（UI/Actor/Effect/Mesh/Texture/Sound/Material），
-- ClassMap 为 Key -> 软类，ObjectMap 为 Key -> 软对象；一个 Key 只属于其中一张 Map。
-- 用法：Res.Get(Key) / Res.GetAsync(Key, Callback, CallbackSelf)
Res = {}

-- 调试打印开关
Res.bDebug = false

-- Key -> { Path = string, IsClass = boolean, Row = string }
Res.KeyInfoMap = nil
-- Key -> 已加载的类 / 对象
Res.ObjectCache = {}
-- Key -> 等待加载完成的回调列表
Res.LoadingCallbacks = {}

local function DebugPrint(InString)
    if Res.bDebug then
        ugcprint("[Res] " .. InString)
    end
end

-- 资源表完整路径（首次使用时解析，避免模块加载期依赖游戏环境）
function Res.GetTablePath()
    if Res.TablePath == nil then
        Res.TablePath = UGCGameSystem.GetUGCResourcesFullPath('Asset/Data/Table/YX_ResourceTable.YX_ResourceTable')
    end
    return Res.TablePath
end

-- table 值 -> 完整路径：不判断软类/软对象是否为空，直接依次 pcall 尝试
local function GetPathFromValue(InValue)
    -- nil 必须挡在 SoftObjectPath 接口之前：传 nil 会触发引擎 Ensure
    -- （Cannot create SoftObjectPath with short package name 'NonePath'）
    if InValue == nil then
        return nil
    end
    if type(InValue) == "string" then
        return InValue
    end
    local bOk, Path = pcall(function() return UGCObjectUtility.GetObjectPathName(InValue) end)
    if bOk and Path ~= nil then
        return Path
    end
    bOk, Path = pcall(function() return UGCObjectUtility.GetPathBySoftObjectPath(InValue) end)
    if bOk and Path ~= nil then
        return Path
    end
    bOk, Path = pcall(function() return KismetSystemLibrary.BreakSoftObjectPath(InValue) end)
    if bOk then
        return Path
    end
    return nil
end

-- 遍历 Map 字段：Lua table 用 pairs；userdata（ULuaMapHelper）用 pairs 取键 + Get/Find 取值
local function ForEachMapEntry(InMap, Callback)
    if type(InMap) == "table" then
        for Key, Value in pairs(InMap) do
            Callback(Key, Value)
        end
        return
    end
    local bPairsOk = pcall(function()
        for Key in pairs(InMap) do
            local bGetOk, Value = pcall(function() return InMap:Get(Key) end)
            Callback(Key, bGetOk and Value or nil)
        end
    end)
    if bPairsOk then
        return
    end
    -- pairs 不可用：退化为按下标取值（拿不到 Key，交由调用方忽略）
    local bNumOk, Count = pcall(function() return InMap:Num() end)
    if bNumOk and type(Count) == "number" then
        for Index = 0, Count - 1 do
            local bGetOk, Value = pcall(function() return InMap:Get(Index) end)
            if bGetOk then
                Callback(nil, Value)
            end
        end
    end
end

-- 建立 Key -> 资源信息缓存，并做一次配置自检
-- bForce = true 时丢弃旧结果重新扫表（软引用只有资源加载后才可读，不能永久缓存空结果）
local function BuildKeyInfoMap(bForce)
    if Res.KeyInfoMap ~= nil and not bForce then
        return Res.KeyInfoMap
    end
    Res.KeyInfoMap = {}

    local TablePath = Res.GetTablePath()
    local TableData = UGCGameSystem.GetTableData(TablePath)
    if TableData == nil then
        ugcprint("[Res] 读取资源表失败: " .. tostring(TablePath))
        return Res.KeyInfoMap
    end

    local function AddMap(RowName, InMap, bIsClass)
        ForEachMapEntry(InMap, function(Key, Value)
            if Key == nil then
                return
            end
            local KeyStr = (type(Key) == "string") and Key or tostring(Key)
            if KeyStr == "" then
                -- 编辑器里没填 Key 的残留项：跳过，不作为可用资源
                ugcprint("[Res] 行配置非法: " .. RowName .. "（有资源未填 Key，已忽略）")
                return
            end
            -- 原始值探针：直接打印引擎给到的类型与内容（排查用）
            ugcprint("[Res] 原始值 " .. tostring(RowName) .. "." .. KeyStr .. " type=" .. type(Value) .. " value=" .. tostring(Value))
            local Path = GetPathFromValue(Value)
            if Res.KeyInfoMap[KeyStr] ~= nil then
                ugcprint("[Res] 行配置非法: " .. KeyStr .. "（Key 重复）")
            else
                Res.KeyInfoMap[KeyStr] = { Path = Path, IsClass = bIsClass, Row = RowName }
            end
        end)
    end

    for RowName, Row in pairs(TableData) do
        AddMap(RowName, Row.ClassMap, true)
        AddMap(RowName, Row.ObjectMap, false)
    end
    return Res.KeyInfoMap
end

-- 取 Key 对应的资源信息（不加载）：{ Path, IsClass, Row }
-- 未命中时不依赖缓存，当场重新扫表并重新尝试 GetPathFromValue
function Res.GetInfo(Key)
    if type(Key) ~= "string" or Key == "" then
        return nil
    end
    local Cached = Res.KeyInfoMap and Res.KeyInfoMap[Key]
    if Cached ~= nil then
        return Cached
    end
    local Info = BuildKeyInfoMap(true)[Key]
    if Info == nil then
        ugcprint("[Res] 找不到配置: " .. tostring(Key))
    end
    return Info
end

local function CallCallback(Callback, CallbackSelf, Asset)
    if Callback == nil then
        return
    end
    if CallbackSelf ~= nil then
        Callback(CallbackSelf, Asset)
    else
        Callback(Asset)
    end
end

-- 同步取资源：命中缓存直接返回；否则同步加载并缓存
function Res.Get(Key)
    local Info = Res.GetInfo(Key)
    if Info == nil then
        return nil
    end
    local Cached = Res.ObjectCache[Key]
    if Cached ~= nil and UGCObjectUtility.IsObjectValid(Cached) then
        return Cached
    end
    if Info.Path == nil then
        -- 路径为空（软引用未加载时表里就是 nil）：不拿 nil 去调加载接口，避免引擎 Ensure
        ugcprint("[Res] 路径为空，跳过加载: " .. tostring(Key))
        return nil
    end
    local bLoadOk, Asset = pcall(function()
        if Info.IsClass then
            return UGCObjectUtility.LoadClass(Info.Path)
        end
        return UGCObjectUtility.LoadObject(Info.Path)
    end)
    if not bLoadOk or not UGCObjectUtility.IsObjectValid(Asset) then
        ugcprint("[Res] 加载失败: " .. tostring(Key) .. " Path: " .. tostring(Info.Path))
        return nil
    end
    Res.ObjectCache[Key] = Asset
    DebugPrint("加载完成: " .. tostring(Key))
    return Asset
end

-- 异步取资源：加载完成后通过回调返回；同一 Key 的并发请求合并
function Res.GetAsync(Key, Callback, CallbackSelf)
    local Info = Res.GetInfo(Key)
    if Info == nil then
        -- 没有配置也要回调，避免调用方一直等（bLoading 卡死）
        CallCallback(Callback, CallbackSelf, nil)
        return
    end
    local Cached = Res.ObjectCache[Key]
    if Cached ~= nil and UGCObjectUtility.IsObjectValid(Cached) then
        CallCallback(Callback, CallbackSelf, Cached)
        return
    end
    if Info.Path == nil then
        -- 路径为空（软引用未加载时表里就是 nil）：不拿 nil 去调加载接口，避免引擎 Ensure
        ugcprint("[Res] 路径为空，跳过加载: " .. tostring(Key))
        CallCallback(Callback, CallbackSelf, nil)
        return
    end

    local WaitingList = Res.LoadingCallbacks[Key]
    if WaitingList ~= nil then
        table.insert(WaitingList, { Callback = Callback, CallbackSelf = CallbackSelf })
        return
    end
    WaitingList = { { Callback = Callback, CallbackSelf = CallbackSelf } }
    Res.LoadingCallbacks[Key] = WaitingList

    local function OnLoaded(Asset)
        local CallbackList = Res.LoadingCallbacks[Key]
        Res.LoadingCallbacks[Key] = nil
        if Asset ~= nil and UGCObjectUtility.IsObjectValid(Asset) then
            Res.ObjectCache[Key] = Asset
            DebugPrint("异步加载完成: " .. tostring(Key))
        else
            ugcprint("[Res] 异步加载失败: " .. tostring(Key) .. " Path: " .. tostring(Info.Path))
            Asset = nil
        end
        if CallbackList ~= nil then
            for _, Item in ipairs(CallbackList) do
                CallCallback(Item.Callback, Item.CallbackSelf, Asset)
            end
        end
    end

    local bAccepted = false
    local bRequestOk = pcall(function()
        if Info.IsClass then
            bAccepted = UGCObjectUtility.AsyncLoadClass(Info.Path, OnLoaded)
        else
            bAccepted = UGCObjectUtility.AsyncLoadObject(Info.Path, OnLoaded)
        end
    end)
    if not bRequestOk then
        bAccepted = false
    end
    if not bAccepted then
        Res.LoadingCallbacks[Key] = nil
        ugcprint("[Res] 异步加载请求失败: " .. tostring(Key) .. " Path: " .. tostring(Info.Path))
        for _, Item in ipairs(WaitingList) do
            CallCallback(Item.Callback, Item.CallbackSelf, nil)
        end
    end
end

-- 启动自检：提前建缓存并把配置问题打到日志
function Res.SelfCheck()
    BuildKeyInfoMap()
    local Count = 0
    for _ in pairs(Res.KeyInfoMap) do
        Count = Count + 1
    end
    ugcprint("[Res] 自检完成，可用资源 Key 数量: " .. Count)
end

return Res
