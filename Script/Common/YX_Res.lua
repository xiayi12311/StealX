-- YX_Res：资源表统一入口（全局 API，使用处无需 require）
-- 由 UGCGameState 启动时 UGCRequire 加载一次后常驻全局，全项目直接调用 YX_Res.Get / YX_Res.GetAsync
-- 读取 YX_ResourceTable：行 = 资源类型（UI/Actor/Effect/Mesh/Texture/Sound/Material）
-- 行字段 Resource：TMap<资源Key, YX_ResourceRow>
-- YX_ResourceRow：SoftClass = TMap<类路径, 软类>，SoftObject = TMap<对象路径, 软对象>，Remark
-- 路径存放在内层 Map 的 Key 上（值可能是未加载的 nil，Key 始终可读）。
-- 用法：YX_Res.Get(Key) / YX_Res.GetAsync(Key, Callback, CallbackSelf)
YX_Res = {}

-- 调试打印开关
YX_Res.bDebug = false

-- Key -> { Path = string, IsClass = boolean, Row = string }
YX_Res.KeyInfoMap = nil
-- Key -> 已加载的类 / 对象
YX_Res.ObjectCache = {}
-- Key -> 等待加载完成的回调列表
YX_Res.LoadingCallbacks = {}

---@param InString string
local function DebugPrint(InString)
    if YX_Res.bDebug then
        ugcprint("[Res] " .. InString)
    end
end

-- 资源表完整路径（首次使用时解析，避免模块加载期依赖游戏环境）
function YX_Res.GetTablePath()
    if YX_Res.TablePath == nil then
        YX_Res.TablePath = UGCGameSystem.GetUGCResourcesFullPath('Asset/Data/Table/YX_ResourceTable.YX_ResourceTable')
    end
    return YX_Res.TablePath
end

-- 遍历 Map：Lua table 与 ULuaMapHelper 都用 pairs（两种形态都支持）
---@param InMap any
---@param Callback fun(Key: any, Value: any)
local function ForEachMapEntry(InMap, Callback)
    if InMap == nil then
        return
    end
    if type(InMap) == "table" then
        for Key, Value in pairs(InMap) do
            Callback(Key, Value)
        end
        return
    end
    pcall(function()
        for Key, Value in pairs(InMap) do
            Callback(Key, Value)
        end
    end)
end

-- 取 Map 的第一个 Key
---@param InMap any
local function GetFirstMapKey(InMap)
    local FoundKey = nil
    ForEachMapEntry(InMap, function(Key)
        if FoundKey == nil and Key ~= nil then
            FoundKey = Key
        end
    end)
    return FoundKey
end

-- 去掉首尾空白
---@param InString string
local function TrimString(InString)
    return (string.gsub(InString, "^%s*(.-)%s*$", "%1"))
end

-- 从配置文本中取出纯资源路径，兼容常见的“复制引用”形态：
--   UGCGameSystem.GetUGCResourcesFullPath('Asset/X/X.X_C')  -> Asset/X/X.X_C
--   UE.LoadClass("Asset/X/X.X_C")                          -> Asset/X/X.X_C
--   Blueprint'/Game/X/X.X_C' / Class"/StealX/X.X_C"        -> /Game/X/X.X_C / /StealX/X.X_C
--   'Asset/X/X.X_C'                                        -> Asset/X/X.X_C（去掉引号）
-- 文本不带引号时按原文本处理
---@param InString string
local function ExtractPathText(InString)
    if type(InString) ~= "string" then
        return nil
    end
    local Text = TrimString(InString)
    local Quoted = string.match(Text, "['\"]([^'\"]+)['\"]")
    if Quoted ~= nil then
        Text = TrimString(Quoted)
    end
    if Text == "" then
        return nil
    end
    return Text
end

-- 路径规范化：先提取纯路径，绝对路径原样返回，相对路径补项目前缀
---@param InPath string
local function NormalizePath(InPath)
    local Text = ExtractPathText(InPath)
    if Text == nil then
        return nil
    end
    if string.sub(Text, 1, 1) == "/" then
        return Text
    end
    return UGCGameSystem.GetUGCResourcesFullPath(Text)
end

-- 从 YX_ResourceRow 取资源和类型：优先 SoftClass，其次 SoftObject
-- 返回：路径, 是否类, 非法原因（nil 表示合法）
---@param InRowValue any
local function GetKeyInfoFromRowValue(InRowValue)
    if InRowValue == nil then
        return nil, false, "配置为空"
    end
    local ClassKey = GetFirstMapKey(InRowValue.SoftClass)
    local ObjectKey = GetFirstMapKey(InRowValue.SoftObject)
    if ClassKey ~= nil and ObjectKey ~= nil then
        return NormalizePath(ClassKey), true, "SoftClass 与 SoftObject 同时配置"
    end
    if ClassKey ~= nil then
        local Path = NormalizePath(ClassKey)
        if Path == nil then
            return nil, true, "SoftClass 路径无法解析: " .. tostring(ClassKey)
        end
        return Path, true, nil
    end
    if ObjectKey ~= nil then
        local Path = NormalizePath(ObjectKey)
        if Path == nil then
            return nil, false, "SoftObject 路径无法解析: " .. tostring(ObjectKey)
        end
        return Path, false, nil
    end
    return nil, false, "SoftClass 与 SoftObject 都为空"
end

-- 建立 Key -> 资源信息缓存，并做一次配置自检
-- bForce = true 时丢弃旧结果重新扫表
---@param bForce boolean
local function BuildKeyInfoMap(bForce)
    if YX_Res.KeyInfoMap ~= nil and not bForce then
        return YX_Res.KeyInfoMap
    end
    YX_Res.KeyInfoMap = {}

    local TablePath = YX_Res.GetTablePath()
    local TableData = UGCGameSystem.GetTableData(TablePath)
    if TableData == nil then
        ugcprint("[Res] 读取资源表失败: " .. tostring(TablePath))
        return YX_Res.KeyInfoMap
    end

    for RowName, RowData in pairs(TableData) do
        ForEachMapEntry(RowData.Resource, function(Key, RowValue)
            if Key == nil then
                return
            end
            local KeyStr = tostring(Key)
            if KeyStr == "" then
                -- 资源 Key 未填：跳过
                ugcprint("[Res] 行 " .. tostring(RowName) .. " 有资源未填 Key，已忽略")
                return
            end
            local Path, IsClass, IllegalReason = GetKeyInfoFromRowValue(RowValue)
            if IllegalReason ~= nil then
                ugcprint("[Res] 行配置非法: " .. KeyStr .. "（" .. IllegalReason .. "，行 " .. tostring(RowName) .. "）")
            end
            if Path == nil then
                if IllegalReason == nil then
                    ugcprint("[Res] 行 " .. tostring(RowName) .. " 的资源 " .. KeyStr .. " 没有配置路径")
                end
                return
            end
            if YX_Res.KeyInfoMap[KeyStr] ~= nil then
                ugcprint("[Res] Key 重复: " .. KeyStr)
            else
                YX_Res.KeyInfoMap[KeyStr] = { Path = Path, IsClass = IsClass, Row = tostring(RowName) }
                DebugPrint("资源: " .. KeyStr .. " -> " .. Path .. " IsClass=" .. tostring(IsClass) .. " Row=" .. tostring(RowName))
            end
        end)
    end
    return YX_Res.KeyInfoMap
end

-- 取 Key 对应的资源信息（不加载）：{ Path, IsClass, Row }
---@param Key string
function YX_Res.GetInfo(Key)
    if type(Key) ~= "string" or Key == "" then
        return nil
    end
    local Cached = YX_Res.KeyInfoMap and YX_Res.KeyInfoMap[Key]
    if Cached ~= nil then
        return Cached
    end
    local Info = BuildKeyInfoMap(true)[Key]
    if Info == nil then
        ugcprint("[Res] 找不到配置: " .. tostring(Key))
    end
    return Info
end

---@param Callback fun(Asset: UObject/UClass)
---@param CallbackSelf any
---@param Asset UObject/UClass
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
---@param Key string
function YX_Res.Get(Key)
    local Info = YX_Res.GetInfo(Key)
    if Info == nil then
        return nil
    end
    local Cached = YX_Res.ObjectCache[Key]
    if Cached ~= nil and UGCObjectUtility.IsObjectValid(Cached) then
        return Cached
    end
    local Asset = nil
    if Info.IsClass then
        Asset = UGCObjectUtility.LoadClass(Info.Path)
    else
        Asset = UGCObjectUtility.LoadObject(Info.Path)
    end
    if Asset == nil or not UGCObjectUtility.IsObjectValid(Asset) then
        ugcprint("[Res] 加载失败: " .. tostring(Key) .. " Path: " .. tostring(Info.Path))
        return nil
    end
    YX_Res.ObjectCache[Key] = Asset
    DebugPrint("加载完成: " .. tostring(Key))
    return Asset
end

-- 异步取资源：加载完成后通过回调返回；同一 Key 的并发请求合并
---@param Key string
---@param Callback fun(Asset: UObject/UClass)
---@param CallbackSelf any
function YX_Res.GetAsync(Key, Callback, CallbackSelf)
    local Info = YX_Res.GetInfo(Key)
    if Info == nil then
        CallCallback(Callback, CallbackSelf, nil)
        return
    end
    local Cached = YX_Res.ObjectCache[Key]
    if Cached ~= nil and UGCObjectUtility.IsObjectValid(Cached) then
        CallCallback(Callback, CallbackSelf, Cached)
        return
    end

    local WaitingList = YX_Res.LoadingCallbacks[Key]
    if WaitingList ~= nil then
        table.insert(WaitingList, { Callback = Callback, CallbackSelf = CallbackSelf })
        return
    end
    WaitingList = { { Callback = Callback, CallbackSelf = CallbackSelf } }
    YX_Res.LoadingCallbacks[Key] = WaitingList

    ---@param Asset UObject/UClass
    local function OnLoaded(Asset)
        local CallbackList = YX_Res.LoadingCallbacks[Key]
        YX_Res.LoadingCallbacks[Key] = nil
        if Asset ~= nil and UGCObjectUtility.IsObjectValid(Asset) then
            YX_Res.ObjectCache[Key] = Asset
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
    if Info.IsClass then
        bAccepted = UGCObjectUtility.AsyncLoadClass(Info.Path, OnLoaded)
    else
        bAccepted = UGCObjectUtility.AsyncLoadObject(Info.Path, OnLoaded)
    end
    if not bAccepted then
        YX_Res.LoadingCallbacks[Key] = nil
        ugcprint("[Res] 异步加载请求失败: " .. tostring(Key) .. " Path: " .. tostring(Info.Path))
        for _, Item in ipairs(WaitingList) do
            CallCallback(Item.Callback, Item.CallbackSelf, nil)
        end
    end
end

-- 启动自检：提前建缓存并把配置问题打到日志
function YX_Res.SelfCheck()
    BuildKeyInfoMap(true)
    local Count = 0
    for _ in pairs(YX_Res.KeyInfoMap) do
        Count = Count + 1
    end
    ugcprint("[Res] 自检完成，可用资源 Key 数量: " .. Count)
end

return YX_Res
