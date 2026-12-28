UGCGameData = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")
local RunningMachinesByLevel = {}

-- ID 是行编号，训练收益和外观统一按 Level 取同一行。
function UGCGameData.GetRunningMachineConfig(Level)
    if not next(RunningMachinesByLevel) then
        local Path = "Asset/Data/Table/YX_RunningMachineTable.YX_RunningMachineTable"
        local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(Path))
        if not Rows then return nil end
        for _, Row in pairs(Rows) do
            local Rank = tonumber(Row.Level)
            if Rank and Rank >= 1 and Rank % 1 == 0 then
                RunningMachinesByLevel[Rank] = Row
            end
        end
    end
    return RunningMachinesByLevel[Level or StealXConfig.RunningMachine.InitialLevel]
end

-- 同一份宝物表同时供生成点按区域抽取、原始宝物按类型读取。只缓存成功加载的配置。
local TreasureIndexes = {}

-- 鉴定进度按常速秒计。只折算当前夜晚剩余的时间，天亮后自动按常速推进。
local NightAppraisalRate = StealXConfig.OriginalTreasure.NightAppraisalRate

function UGCGameData.AppraisalDuration(Work, NightSeconds)
    local FastSeconds = math.min(Work / NightAppraisalRate, NightSeconds)
    return Work - FastSeconds * (NightAppraisalRate - 1)
end

-- 用实际截止时间反推剩余常速秒数，供读档和标牌共用。
function UGCGameData.AppraisalWork(FinishAt, NightEnd, Now)
    local Seconds = math.max(0, FinishAt - Now)
    local FastSeconds = math.min(Seconds, math.max(0, (NightEnd or 0) - Now))
    return Seconds + FastSeconds * (NightAppraisalRate - 1)
end

function UGCGameData.AppraisalNightSeconds()
    if not UGCGameSystem.IsServer() then return 0 end
    local State = UGCGameSystem.GetGameState()
    local Cycle = UE.IsValid(State) and State.YX_DayNightComponent
    if UE.IsValid(Cycle) and Cycle:GetPhase() == "Night" then return Cycle:GetRemainSeconds() end
    return 0
end

local SizePools = {}
local Traits
UGCGameData.RainbowTraitID = 3
UGCGameData.SpinTraitID = 4
UGCGameData.MaterialTransitionTablePath = "Asset/Data/Table/YX_MaterialTransitionTable.YX_MaterialTransitionTable"

local TraitOrder = {}
local TraitLimit = StealXConfig.Treasure.TraitLimit
local TraitSets = { [0] = { Prefix = "", Ratio = 1, Rows = {} } }

-- MaterialID 用于配表和 GM，Key 写入存档，不能随表的行顺序变化。
function UGCGameData.LoadTreasureTraits()
    if Traits then return Traits end
    local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(UGCGameData.MaterialTransitionTablePath))
    if not Rows then
        ugcprint("[UGCGameData] 材质词条表加载失败 " .. UGCGameData.MaterialTransitionTablePath)
        return
    end
    local ByID, Keys = {}, {}
    for _, Row in pairs(Rows) do
        local ID, Key = tonumber(Row.MaterialID), tonumber(Row.Key)
        local N = Key
        while N and N >= 2 and N % 2 == 0 do N = N / 2 end
        if ID and ID > 0 and not ByID[ID] and Key and Key >= 2 and N == 1 and not Keys[Key] then
            Keys[Key] = true
            ByID[ID] = Row
            TraitOrder[#TraitOrder + 1] = ID
        else
            ugcprint("[UGCGameData] 材质词条无效或重复 MaterialID=" .. tostring(ID) .. " Key=" .. tostring(Key))
        end
    end
    table.sort(TraitOrder)
    Traits = ByID
    return Traits
end

function UGCGameData.GetTreasureTrait(ID)
    if not ID or ID == 0 then return end
    local ByID = UGCGameData.LoadTreasureTraits()
    return ByID and ByID[ID]
end

-- TableDataStruct 可能省略字段末尾的 _1。仅基础色必填，其他贴图留空时沿用材质模板。
function UGCGameData.GetTraitTextures(Row)
    if UGCGameSystem.IsServer() then return end
    if not Row then return end
    local BaseColor = Row.BaseColor_1 or Row.BaseColor
    if not UE.IsValid(BaseColor) then return end
    local Normal = Row.Normal_1 or Row.Normal
    local RMA = Row.RMA_1 or Row.RMA
    return BaseColor, Normal, RMA
end

-- 使用随表加载的材质对象。未加载的软引用在 TableDataStruct 中会读成 nil。
function UGCGameData.GetDirectMaterial(Row)
    if UGCGameSystem.IsServer() then return end
    local Material = Row and Row.Material
    if UE.IsValid(Material) then return Material end
end

-- 直接材质与溶解共用天然词条的优先级，MaterialID 大者优先。
function UGCGameData.GetTraitMaterial(Mask)
    if UGCGameSystem.IsServer() then return end
    if not Mask or Mask == 0 or not UGCGameData.LoadTreasureTraits() then return 0 end
    for Index = #TraitOrder, 1, -1 do
        local ID = TraitOrder[Index]
        local Row = Traits[ID]
        if math.floor(Mask / Row.Key) % 2 == 1 then
            local Direct = UGCGameData.GetDirectMaterial(Row)
            if Direct or UGCGameData.GetTraitTextures(Row) then return ID, Direct end
        end
    end
    return 0
end

-- 只在新生成原始宝物时抽取。超额时随机淘汰，避免表中排在前面的词条优先。
function UGCGameData.RollTreasureTraits()
    if not UGCGameSystem.IsServer() then return end
    if not UGCGameData.LoadTreasureTraits() then return 0 end
    local Keys = {}
    for _, ID in ipairs(TraitOrder) do
        local Row = UGCGameData.GetTreasureTrait(ID)
        local Probability = tonumber(Row.Probability) or 0
        if Probability > 0 and UGCMathUtility.RandomFloat() < Probability then
            Keys[#Keys + 1] = Row.Key
        end
    end
    while #Keys > TraitLimit do
        table.remove(Keys, math.min(#Keys, 1 + math.floor(UGCMathUtility.RandomFloat() * #Keys)))
    end
    local Mask = 0
    for _, Key in ipairs(Keys) do Mask = Mask + Key end
    return Mask
end

-- 同一组合共用名称和收益。旋转和彩虹独立于溶解叠加层。
function UGCGameData.GetTreasureTraits(Mask)
    Mask = Mask or 0
    if TraitSets[Mask] then return TraitSets[Mask] end
    if not UGCGameData.LoadTreasureTraits() then return end
    local Names, Sum, Ratio = {}, 0, 0
    local Set = { Rows = {} }
    for _, ID in ipairs(TraitOrder) do
        local Row = UGCGameData.GetTreasureTrait(ID)
        if Row and math.floor(Mask / Row.Key) % 2 == 1 then
            Sum = Sum + Row.Key
            Names[#Names + 1] = tostring(Row.MaterialName)
            Ratio = Ratio + tonumber(Row.IncomeRatio)
            Set.Rows[#Set.Rows + 1] = Row
            if ID == UGCGameData.SpinTraitID then
                Set.bSpin = true
            elseif ID == UGCGameData.RainbowTraitID then
                Set.bRainbow = true
            end
        end
    end
    if Sum ~= Mask or #Names > TraitLimit then return end
    Set.Prefix = table.concat(Names, "·") .. "·"
    Set.Ratio = Ratio
    TraitSets[Mask] = Set
    return Set
end

-- 后天变异单独编码，最低位也可使用。天然 Variant 的读写不经过这里。
local MutationTablePath = "Asset/Data/Table/YX_MutationTable.YX_MutationTable"
local MutationIndex
local MutationSets = { [0] = { Rows = {}, Prefix = "", Ratio = 1 } }
local MutationLimit = StealXConfig.Treasure.MutationLimit

function UGCGameData.GetMutationIndex()
    if MutationIndex then return MutationIndex end
    local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(MutationTablePath))
    if not Rows then return end
    local Index = { ByID = {}, ByItem = {}, Ordered = {} }
    local Keys = {}
    for _, Row in pairs(Rows) do
        local ID, Key, ItemID = Row.MutationID, Row.Key, Row.ItemID
        local N = Key
        while N and N > 1 and N % 2 == 0 do N = N / 2 end
        if not ID or ID <= 0 or not ItemID or ItemID <= 0 or N ~= 1 or Keys[Key]
            or Index.ByID[ID] or Index.ByItem[ItemID] or Row.Probability < 0 or Row.Probability > 1
            or Row.IncomeRatio <= 0 then
            ugcprint("[UGCGameData] 变异配置冲突或无效 ID=" .. tostring(ID) .. " Key=" .. tostring(Key))
            return
        end
        Keys[Key], Index.ByID[ID], Index.ByItem[ItemID] = true, Row, Row
        Index.Ordered[#Index.Ordered + 1] = Row
    end
    if #Index.Ordered == 0 then return end
    table.sort(Index.Ordered, function(A, B)
        if A.Priority == B.Priority then return A.MutationID < B.MutationID end
        return A.Priority > B.Priority
    end)
    MutationIndex = Index
    return Index
end

function UGCGameData.GetMutations(Mask)
    Mask = Mask or 0
    if MutationSets[Mask] then return MutationSets[Mask] end
    if type(Mask) ~= "number" or Mask < 0 or Mask % 1 ~= 0 then return end
    local Index = UGCGameData.GetMutationIndex()
    if not Index then return end
    local Result = { Rows = {}, Ratio = 0 }
    local Names, Sum = {}, 0
    for _, Row in ipairs(Index.Ordered) do
        if math.floor(Mask / Row.Key) % 2 == 1 then
            Sum = Sum + Row.Key
            Result.Rows[#Result.Rows + 1] = Row
            Result.Ratio = Result.Ratio + Row.IncomeRatio
            Names[#Names + 1] = tostring(Row.MutationName)
        end
    end
    if Sum ~= Mask or #Names > MutationLimit then return end
    Result.Prefix = table.concat(Names, "·") .. "·"
    MutationSets[Mask] = Result
    return Result
end

function UGCGameData.NextMutationMask(Mask, Row)
    local Current = UGCGameData.GetMutations(Mask)
    if not Current or not Row then return nil, "变异数据无效" end
    if math.floor(Mask / Row.Key) % 2 == 1 then return nil, "已拥有该变异" end
    if #Current.Rows >= MutationLimit then return nil, "最多拥有" .. tostring(MutationLimit) .. "个后天变异" end
    return Mask + Row.Key
end

function UGCGameData.TreasureDisplayName(Config, Data)
    local Set = UGCGameData.GetTreasureTraits(Data.TraitMask)
    local Mutations = UGCGameData.GetMutations(Data.MutationMask)
    return (Mutations and Mutations.Prefix or "") .. (Set and Set.Prefix or "") .. tostring(Config.Name)
end

function UGCGameData.TreasureIncome(Config, Scale, Mask, MutationMask)
    local Set = UGCGameData.GetTreasureTraits(Mask)
    local Mutations = UGCGameData.GetMutations(MutationMask)
    if not Set or not Mutations then return "0" end
    local Rates = StealXConfig.Treasure
    local Size = Scale <= Rates.IncomeSizeBreak and Scale ^ Rates.IncomeSizeExponent
        or Rates.LargeIncomeBase * (Scale / Rates.IncomeSizeBreak) ^ Rates.LargeIncomeExponent
    local Base = BigNumber.ParseConfig(Config.CoinsPerSecond)
    -- 无效或越界时保留鉴定结果的收益字段，界面显示占位，展台不启动结算。
    return BigNumber.MultiplyCeil(Base, Size * Set.Ratio * Mutations.Ratio) or ""
end

local CoinUnits = { ScientificAt = 48 }
for I, Suffix in ipairs({"万", "亿", "兆", "京", "垓", "秭", "穰", "沟", "涧", "正", "载"}) do
    table.insert(CoinUnits, 1, {Power = I * 4, Suffix = Suffix})
end

function UGCGameData.FormatCoins(Value)
    return BigNumber.Compact(Value, nil, CoinUnits)
end

UGCGameData.FormatTreasureIncome = UGCGameData.FormatCoins

function UGCGameData.TreasureVariant(Item)
    return Item.Hidden + (Item.TraitMask or 0)
end

function UGCGameData.DecodeTreasureVariant(Value)
    Value = tonumber(Value)
    if not Value or Value < 0 or Value % 1 ~= 0 then return end
    local Hidden = Value % 2
    local Mask = Value - Hidden
    if not UGCGameData.GetTreasureTraits(Mask) then return end
    return Hidden, Mask
end

local TreasureAssets = {}
UGCGameData.TreasureTablePath = "Asset/Data/Table/YX_TreasureTable.YX_TreasureTable"
UGCGameData.TreasureSizeTablePath = "Asset/Data/Table/YX_TreasureSizeTable.YX_TreasureSizeTable"
-- 两个背包各自的格子数，服务端入包校验和客户端预创建统一读取。
UGCGameData.TreasureBagCapacity = StealXConfig.Treasure.TreasureBagCapacity
UGCGameData.OriginalTreasureBagCapacity = StealXConfig.Treasure.OriginalTreasureBagCapacity

-- 兼容编辑器复制引用、完整路径及工程相对路径。
function UGCGameData.TreasureAssetPath(Path)
    if Path == nil then
        return nil
    end

    -- 去掉首尾空白（复制粘贴经常带空格）
    local P = string.gsub(tostring(Path), "^%s*(.-)%s*$", "%1")

    -- 复制引用文本：取引号里的路径本体，丢掉外面的表达式外壳或类名前缀
    local Quoted = string.match(P, "['\"]([^'\"]+)['\"]")
    if Quoted ~= nil then
        P = string.gsub(Quoted, "^%s*(.-)%s*$", "%1")
    end

    if P == "" or P == "None" then
        return nil
    end

    if string.sub(P, 1, 1) ~= "/" then
        P = UGCGameSystem.GetUGCResourcesFullPath(P)
    end

    return P
end

-- 兼容数据表返回的 Lua 数组和引擎 TArray，读取可选项时不越界。
function UGCGameData.TreasureArrayItem(Values, Index)
    if not Values then return nil end
    if Values.Num and Values.Get then
        if Index > Values:Num() then return nil end
        return Values:Get(Index)
    end
    return Values[Index]
end

function UGCGameData.HasHiddenTreasure(Config)
    local Paths = Config and Config.TexturePath
    return UGCGameData.TreasureAssetPath(UGCGameData.TreasureArrayItem(Paths, 3)) ~= nil
end

-- 材质与图标共用同一套下标。
function UGCGameData.TreasureAppearanceIndex(Config, bOriginalTreasure, Hidden)
    if bOriginalTreasure then return 1 end
    if tonumber(Hidden) == 1 and UGCGameData.HasHiddenTreasure(Config) then return 3 end
    return 2
end

function UGCGameData.LoadTreasureAsset(Path)
    if not Path then return end
    local Asset = TreasureAssets[Path]
    if not UE.IsValid(Asset) then
        Asset = UGCObjectUtility.LoadObject(Path)
        if not UGCObjectUtility.IsObjectValid(Asset) then
            ugcprint("[UGCGameData] 宝物资源加载失败 Path=" .. Path)
            return
        end
        TreasureAssets[Path] = Asset
    end
    return Asset
end

-- 原始宝物用第 1 个模型。鉴定后普通款和隐藏款共用第 2 个模型，未配置则沿用第 1 个。
function UGCGameData.GetTreasureMeshPath(Config, bOriginalTreasure)
    local Paths = Config.MeshPath
    if not bOriginalTreasure then
        local Finished = UGCGameData.TreasureAssetPath(UGCGameData.TreasureArrayItem(Paths, 2))
        if Finished then return Finished end
    end
    return UGCGameData.TreasureAssetPath(UGCGameData.TreasureArrayItem(Paths, 1))
end

function UGCGameData.ApplyTreasureAppearance(Component, Config, bOriginalTreasure, Hidden)
    if not Component or not Config then return end
    local Path = UGCGameData.GetTreasureMeshPath(Config, bOriginalTreasure)
    local Mesh = UGCGameData.LoadTreasureAsset(Path)
    if not Mesh then return end
    local Index = UGCGameData.TreasureAppearanceIndex(Config, bOriginalTreasure, Hidden)
    local MaterialPath = UGCGameData.TreasureAssetPath(UGCGameData.TreasureArrayItem(Config.TexturePath, Index))
    -- 首项与网格相同时使用网格自带材质，清除换抱前的覆盖。
    local Material
    if MaterialPath and MaterialPath ~= Path then
        Material = UGCGameData.LoadTreasureAsset(MaterialPath)
    end
    Component:SetStaticMesh(Mesh)
    Component:SetMaterial(0, Material)
    return Mesh
end

-- 展台蓝图的 TableID 为 int32。0 留给未陈列或未编号的宝物。
function UGCGameData.GetDisplayTableID(Stand)
    local ID = tonumber(Stand.TableID)
    if ID and ID > 0 and ID % 1 == 0 then return ID end
    return 0
end

-- 未编号展台没有可存档的 ID，本局以宝物实际摆放状态为准。
function UGCGameData.OccupiesTreasureBagSlot(Item)
    if not UGCGameSystem.IsServer() then return false end
    if not Item or Item.TableID ~= 0 then return false end
    return not UE.IsValid(Item.Actor) or not Item.Actor:IsPlaced()
end

local AreaIndex
UGCGameData.AreaTablePath = "Asset/Data/Table/YX_AreaTable.YX_AreaTable"

-- 负重曲线统一用比例，策划表的百分数只在建立索引时换算一次。
local LoadCurve = StealXConfig.OriginalTreasure
local MinSlow, DefaultMaxSlow = LoadCurve.MinSlow, LoadCurve.DefaultMaxSlow
local SmallSize, BendSize, MaxSize = LoadCurve.SmallSize, LoadCurve.BendSize, LoadCurve.MaxSize
local BendProgress, SlowExponent = LoadCurve.BendProgress, LoadCurve.SlowExponent
local LogSpan = math.log(MaxSize / BendSize)

-- 区域显示和宝物负重共用区域 ID 索引。旧表尚无减速列，缺列、空值和越界值均用默认上限。
function UGCGameData.GetAreaIndex()
    if AreaIndex then return AreaIndex end
    local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(UGCGameData.AreaTablePath))
    if not Rows then return end
    local Index = { ByID = {}, MaxSlow = {}, Guardians = {} }
    for _, Row in pairs(Rows) do
        local ID = tonumber(Row.ID)
        if ID then
            Index.ByID[ID] = Row
            if ID > 0 then
                local bRead, Field = pcall(function() return Row.MaxTreasureSlowPercent end)
                local Percent = bRead and tonumber(Field)
                if Percent and Percent >= MinSlow * 100 and Percent <= 100 then
                    Index.MaxSlow[ID] = Percent / 100
                end
            end
        end
    end
    if next(Index.ByID) then AreaIndex = Index end
    return AreaIndex
end

local GuardianDefaults = {
    GuardianSpeedScale = 1, GuardianChaseSwitchDistance = math.huge,
    GuardianWakeDelay = 0, GuardianKnockbackScale = 1,
    GuardianExtremeSpeedRatio = 2, GuardianPickupSpeedRatio = 1,
    GuardianCarrySpeedRatio = 0.75, GuardianReturnSpeedRatio = 0.75,
}

function UGCGameData.GetGuardianConfig(AreaID)
    local Index = UGCGameData.GetAreaIndex()
    if not Index or not Index.ByID[AreaID] then return GuardianDefaults end
    if Index.Guardians[AreaID] then return Index.Guardians[AreaID] end
    local Config = setmetatable({}, { __index = GuardianDefaults })
    local Ok, Values = pcall(function() return Index.ByID[AreaID].GuardianConfig end)
    if Ok and Values then
        for Key, Raw in pairs(Values) do
            local Value = tonumber(Raw)
            if GuardianDefaults[Key] and Value and (Value > 0 or Key == "GuardianWakeDelay" and Value == 0) then
                Config[Key] = Value
            end
        end
    end
    Index.Guardians[AreaID] = Config
    return Config
end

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

function UGCGameData.GetVisitorConfig(TypeID)
    TypeID = tonumber(TypeID)
    if not TypeID or TypeID <= 0 then return end
    local Index = UGCGameData.GetTreasureIndex(UGCGameData.TreasureTablePath)
    local Row = Index and Index.ByType[TypeID]
    return Row and YX_StealXConfig.VisitorByQuality[tonumber(Row.Quality)]
end

-- 体型表只决定掉落时的随机缩放，不参与持宝减速。
function UGCGameData.GetTreasureSizePool(Path)
    if not UGCGameSystem.IsServer() then return end
    if SizePools[Path] then return SizePools[Path] end
    local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(Path))
    local Pool, Total = {}, 0
    for _, Row in pairs(Rows or {}) do
        local Weight = tonumber(Row.Weight) or 0
        local Min = tonumber(Row.MinSize) or 0
        local Max = tonumber(Row.MaxSize) or 0
        if Weight > 0 and Min > 0 and Max > 0 then
            Total = Total + Weight
            Pool[#Pool + 1] = {
                Limit = Total,
                Min = math.min(Min, Max),
                Max = math.max(Min, Max),
            }
        end
    end
    if #Pool > 0 then SizePools[Path] = Pool end
    return Pool
end

-- 只在持有或换抱时计算。按宝物来源区域取上限，跨区不改变已持有宝物的负重。
function UGCGameData.GetTreasureSpeedMultiplier(AreaID, Scale)
    if not UGCGameSystem.IsServer() then return end
    local Size = tonumber(Scale) or SmallSize
    if not (Size > SmallSize) then return 1 - MinSlow end

    local Index = UGCGameData.GetAreaIndex()
    local MaxSlow = Index and Index.MaxSlow[tonumber(AreaID)] or DefaultMaxSlow
    if Size >= MaxSize then return 1 - MaxSlow end

    local Progress
    if Size <= BendSize then
        Progress = BendProgress * (Size - SmallSize) / (BendSize - SmallSize)
    else
        Progress = BendProgress + (1 - BendProgress) * math.log(Size / BendSize) / LogSpan
    end
    local Slow = MinSlow + (MaxSlow - MinSlow) * Progress ^ SlowExponent
    return 1 - Slow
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

-- 野外生成与 GM 发放共用同一次款式、尺寸档和档内缩放抽取。
function UGCGameData.RollTreasureAttributes(Config, SizePath)
    if not UGCGameSystem.IsServer() then return end
    local Hidden = UGCGameData.HasHiddenTreasure(Config) and UGCMathUtility.RandomFloat() < StealXConfig.Treasure.HiddenChance and 1 or 0
    local Path = SizePath or UGCGameData.TreasureSizeTablePath
    local Range = UGCGameData.PickTreasureEntry(UGCGameData.GetTreasureSizePool(Path))
    if not Range then
        ugcprint("[UGCGameData] 尺寸表无有效档位，使用缩放 1，表路径=" .. Path)
        return 1, Hidden
    end
    return Range.Min + (Range.Max - Range.Min) * UGCMathUtility.RandomFloat(), Hidden
end

function UGCGameData.GetTreasureSalePrice(Config, bOriginal)
    local Income = Config and BigNumber.ParseConfig(Config.CoinsPerSecond)
    local Rates = StealXConfig.Treasure
    local Price = BigNumber.MultiplyCeil(Income, bOriginal and Rates.OriginalSaleFactor or Rates.SaleFactor)
    if Price and Price ~= "0" then return Price end
end

return UGCGameData
