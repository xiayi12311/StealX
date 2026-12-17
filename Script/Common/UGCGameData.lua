UGCGameData = {}
local CrowdLineups

function UGCGameData.GetCrowdLineup(CrowdID)
    if not UGCGameSystem.IsServer() then return end
    if not CrowdID or CrowdID <= 0 then return end
    if not CrowdLineups then
        local Rows = UGCGameSystem.GetTableData("Data/Table/YX_CrowdTable")
        if not Rows then
            ugcprint("[UGCGameData] Failed to load YX_CrowdTable")
            return
        end
        CrowdLineups = {}
        for RowName, Row in pairs(Rows) do
            local ID = tonumber(RowName)
            if ID and Row.Lineup then
                local Lineup = {}
                for Index, Key in pairs(Row.Lineup) do
                    Lineup[Index] = Key
                end
                CrowdLineups[ID] = Lineup
            end
        end
    end
    local Lineup = CrowdLineups[CrowdID]
    if not Lineup or not next(Lineup) then
        ugcprint("[UGCGameData] Missing lineup CrowdID=" .. tostring(CrowdID))
        return
    end
    return Lineup
end

-- 同一份宝物表同时供生成点按区域抽取、原始宝物按类型读取。只缓存成功加载的配置。
local TreasureIndexes = {}
local SizePools = {}

function UGCGameData.GetTreasureIndex(Path)
    if TreasureIndexes[Path] then return TreasureIndexes[Path] end

    local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(Path))
    if not Rows then
        ugcprint("[UGCGameData] 加载宝物表失败 " .. Path)
        return
    end

    -- 背包客户端只查类型，区域掉落池只在服务端构建。
    local bIsServer = UGCGameSystem.IsServer()
    local Index = { ByType = {}, ByArea = {} }
    for _, Row in pairs(Rows) do
        local TypeID = tonumber(Row.TypeID) or tonumber(Row.ID) or 0
        local AreaID = tonumber(Row.AreaID) or 0
        local Weight = tonumber(Row.DropWeight) or 0
        if TypeID > 0 then
            Index.ByType[TypeID] = Index.ByType[TypeID] or Row
            if bIsServer and AreaID > 0 and Weight > 0 then
                local Pool = Index.ByArea[AreaID] or {}
                Index.ByArea[AreaID] = Pool
                local Total = #Pool > 0 and Pool[#Pool].Limit or 0
                Pool[#Pool + 1] = { Limit = Total + Weight, TypeID = TypeID, Row = Row }
            end
        end
    end
    if next(Index.ByType) then TreasureIndexes[Path] = Index end
    return Index
end

function UGCGameData.GetTreasureSizePool(Path)
    if not UGCGameSystem.IsServer() then return end
    if SizePools[Path] then return SizePools[Path] end

    local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(Path))
    local Pool, Total = {}, 0
    for _, Row in pairs(Rows or {}) do
        local Weight = tonumber(Row.Weight) or 0
        local MinSize = tonumber(Row.MinSize) or 0
        local MaxSize = tonumber(Row.MaxSize) or 0
        if Weight > 0 and MinSize > 0 and MaxSize > 0 then
            Total = Total + Weight
            Pool[#Pool + 1] = {
                Limit = Total,
                Min = math.min(MinSize, MaxSize),
                Max = math.max(MinSize, MaxSize),
            }
        end
    end
    if #Pool > 0 then SizePools[Path] = Pool end
    return Pool
end

--- 按累计权重查找第一个上限大于随机值的档位，随机值取到上界时选最后一档。
function UGCGameData.PickTreasureEntry(Pool)
    if not UGCGameSystem.IsServer() then return end
    if not Pool or #Pool == 0 then return end
    local Low, High = 1, #Pool
    local Roll = UGCMathUtility.RandomFloat() * Pool[High].Limit
    while Low < High do
        local Mid = math.floor((Low + High) / 2)
        if Roll < Pool[Mid].Limit then
            High = Mid
        else
            Low = Mid + 1
        end
    end
    return Pool[Low]
end

return UGCGameData
