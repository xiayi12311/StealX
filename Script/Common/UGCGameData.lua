UGCGameData = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")

UGCGameData.TreasurePageTimeout = 3  -- 连续多久没有收到新分页后允许重新请求（秒），背包和商店共用。

UGCGameData.TreasureRegistryRetry = 0.2  -- 原始宝物、成品和展台等待对局管理对象就绪的重试间隔（秒）。

-- 棺材表使用正编号。仅在原始背包、鉴定记录和外观同步中用负号区分两类编号。
function UGCGameData.IsCoffin(TypeID)
    return type(TypeID) == "number" and TypeID < 0 and TypeID % 1 == 0
end

local CoffinIndex
function UGCGameData.GetCoffinIndex()
    if CoffinIndex then return CoffinIndex end
    local Path = "Asset/Data/Table/YX_CoffinTable.YX_CoffinTable"
    local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(Path))
    if not Rows then return end
    local Index = { ByType = {}, ByArea = {} }
    for _, Row in pairs(Rows) do
        local ID = tonumber(Row.CoffinID) or 0
        local Area = tonumber(Row.AreaID) or 0
        if ID > 0 and Area > 0 and not Index.ByType[-ID] then
            Index.ByType[-ID] = Row
            local Weight = tonumber(Row.DropWeight) or 0
            if Weight > 0 and (tonumber(Row.AppraisalTime) or -1) >= 0 then
                local Pool = Index.ByArea[Area] or {}
                Index.ByArea[Area] = Pool
                local Total = #Pool > 0 and Pool[#Pool].Limit or 0
                Pool[#Pool + 1] = { Limit = Total + Weight, TypeID = -ID, Row = Row }
            end
        else
            ugcprint("[UGCGameData] 棺材编号重复或区域无效 CoffinID=" .. ID .. " AreaID=" .. Area)
        end
    end
    if next(Index.ByType) then CoffinIndex = Index end
    return Index
end

function UGCGameData.GetCoffinConfig(TypeID)
    local Index = UGCGameData.IsCoffin(TypeID) and UGCGameData.GetCoffinIndex()
    return Index and Index.ByType[TypeID]
end

---服务端。区域正常刷新与 GM 共用，整组点位只判定一次。
function UGCGameData.RefreshTreasurePoints(AreaID, Points)
    if not UGCGameSystem.IsServer() or #Points == 0 then return 0 end
    local Coffin, Selected
    if UGCMathUtility.RandomFloat() < StealXConfig.Coffin.SpawnChance then
        local Index = UGCGameData.GetCoffinIndex()
        Coffin = UGCGameData.PickTreasureEntry(Index and Index.ByArea[AreaID])
        if Coffin then
            Selected = math.min(#Points, 1 + math.floor(UGCMathUtility.RandomFloat() * #Points))
        end
    end
    local Spawned = 0
    for I, Point in ipairs(Points) do
        if Point:SpawnOriginalTreasureByAreaID(I == Selected and Coffin or nil) then
            Spawned = Spawned + 1
        end
    end
    return Spawned
end

---服务端。只采用本区域的保底编号，允许保底专属宝物的普通刷新权重为零。
function UGCGameData.GetCoffinRarePool(Config, Index)
    if not UGCGameSystem.IsServer() then return end
    local Area = Config.AreaID
    local Rare, Seen = {}, {}
    for I = 1, 4 do
        local ID = UGCGameData.TreasureArrayItem(Config.RareTreasureIDs, I)
        local Row = Index.ByType[ID]
        if Row and Row.AreaID == Area and not Seen[ID] then
            Seen[ID] = true
            Rare[#Rare + 1] = { Limit = #Rare + 1, TypeID = ID, Row = Row }
        end
    end
    return Rare
end

local CoffinClass
function UGCGameData.GetCoffinClass()
    if not UGCGameSystem.IsServer() then return end
    local Path = "Asset/Blueprint/YXBlueprint/OriginalTreasure/BP_Coffin_Base.BP_Coffin_Base_C"
    CoffinClass = CoffinClass or UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(Path))
    return CoffinClass
end

local TerritoryRows

--- 按 Level 索引，行名和 ID 不参与等级判断。加载失败时保留下次重试机会。
---@return YX_TerritoryStruct|nil
function UGCGameData.GetTerritoryConfig(Level)
    if not TerritoryRows then
        local Path = "Asset/Data/Table/YX_TerritoryTable.YX_TerritoryTable"
        local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(Path))
        if not Rows then return nil end
        local Index = {}
        for _, Row in pairs(Rows) do
            local Rank = tonumber(Row.Level)
            if not Rank or Rank < 1 or Rank % 1 ~= 0 or Index[Rank] then
                ugcprint("[UGCGameData] 领地等级无效或重复 Level=" .. tostring(Row.Level))
                return nil
            end
            Index[Rank] = Row
        end
        if not Index[1] then return nil end
        TerritoryRows = Index
    end
    return TerritoryRows[Level]
end

function UGCGameData.GetTerritoryUpgrade(Level)
    local Row = UGCGameData.GetTerritoryConfig(Level)
    if not Row then return nil, nil, "领地等级无效" end
    local Next = UGCGameData.GetTerritoryConfig(Level + 1)
    if not Next then return nil, nil, "领地已满级" end
    if not Next.LayoutClass or Next.LayoutClass == "" then return nil, nil, "下一级领地布局尚未开放" end
    local Cost = BigNumber.ParseConfig(Row.UpgradeCost)
    if not Cost or Cost == "0" then return nil, nil, "领地升级费用无效" end
    return Level + 1, Cost
end

local RunningMachinesByLevel = {}

-- ID 是行编号，训练收益和外观统一按 Level 取同一行。
--- 按等级查找跑步机配置。
--- 执行端：双端可用
---@param Level number|nil 跑步机等级，省略时使用初始等级
---@return table|nil 对应等级的配置行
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

-- 立牌和服务端共用当前等级行的升级价；表中费用是字符串。
function UGCGameData.GetRunningMachineUpgrade(Level)
    local Row = UGCGameData.GetRunningMachineConfig(Level)
    if not Row or type(Level) ~= "number" then return nil, nil, "等级配置异常" end
    if not UGCGameData.GetRunningMachineConfig(Level + 1) then return nil, nil, "已满级" end
    local Cost = BigNumber.ParseConfig(Row.UpgradeCoinCost)
    if not Cost then
        return nil, nil, "升级价格异常"
    end
    return Level + 1, Cost
end

-- 同一份宝物表同时供生成点按区域抽取、原始宝物按类型读取。只缓存成功加载的配置。
local TreasureIndexes = {}

-- 鉴定进度按常速秒计。只折算当前夜晚剩余的时间，天亮后自动按常速推进。
local NightAppraisalRate = StealXConfig.OriginalTreasure.NightAppraisalRate

--- 换算含夜间加速的实际鉴定时长。
--- 执行端：双端可用
---@param Work number 按常速计算的鉴定工作量（秒）
---@param NightSeconds number 可享受夜间加速的时间（秒）
---@return number 实际耗时（秒）
function UGCGameData.AppraisalDuration(Work, NightSeconds)
    local FastSeconds = math.min(Work / NightAppraisalRate, NightSeconds)
    return Work - FastSeconds * (NightAppraisalRate - 1)
end

-- 用实际截止时间反推剩余常速秒数，供读档和标牌共用。
--- 将剩余时间折算为常速鉴定工作量。
--- 执行端：双端可用
---@param FinishAt number 预计完成时间戳（秒）
---@param NightEnd number 夜间结束时间戳（秒）
---@param Now number 当前时间（秒）
---@return number 按常速计算的剩余秒数
function UGCGameData.AppraisalWork(FinishAt, NightEnd, Now)
    local Seconds = math.max(0, FinishAt - Now)
    local FastSeconds = math.min(Seconds, math.max(0, (NightEnd or 0) - Now))
    return Seconds + FastSeconds * (NightAppraisalRate - 1)
end

--- 查询当前夜间剩余时间。
--- 执行端：仅服务端
---@return number 剩余秒数，白天为 0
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
--- 加载并缓存天然词条。
--- 执行端：双端可用
---@return table|nil 词条配置集合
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

--- 按编号查找天然词条。
--- 执行端：双端可用
---@param ID number 天然词条编号
---@return table|nil 词条配置行
function UGCGameData.GetTreasureTrait(ID)
    if not ID or ID == 0 then return end
    local ByID = UGCGameData.LoadTreasureTraits()
    return ByID and ByID[ID]
end

-- 使用随表加载的材质对象。未加载的软引用在 TableDataStruct 中会读成 nil。
--- 获取词条指定的材质。
--- 执行端：仅客户端
---@param Row table 对应的数据表配置行
---@return UMaterialInterface|nil 直接引用的材质
function UGCGameData.GetDirectMaterial(Row)
    if UGCGameSystem.IsServer() then return end
    local Material = Row and Row.Material
    if UE.IsValid(Material) then return Material end
end

-- 直接材质与溶解共用天然词条的优先级，MaterialID 大者优先。
--- 解析词条使用的材质。
--- 执行端：仅客户端
---@param Mask number 天然词条位掩码
---@return number|nil 材质编号，0 表示默认
function UGCGameData.GetTraitMaterial(Mask)
    if UGCGameSystem.IsServer() then return end
    if not Mask or Mask == 0 or not UGCGameData.LoadTreasureTraits() then return 0 end
    for Index = #TraitOrder, 1, -1 do
        local ID = TraitOrder[Index]
        local Row = Traits[ID]
        if math.floor(Mask / Row.Key) % 2 == 1 then
            if UGCGameData.GetDirectMaterial(Row) or UE.IsValid(Row.DisTex) then
                return ID
            end
        end
    end
    return 0
end

-- 只在新生成原始宝物时抽取。超额时随机淘汰，避免表中排在前面的词条优先。
--- 随机生成天然词条组合。
--- 执行端：仅服务端
---@return number|nil 天然词条位掩码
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
--- 读取或合并天然词条效果。
--- 执行端：双端可用
---@param Mask number 天然词条位掩码
---@return table|nil 组合后的词条数据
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

--- 建立后天变异索引。
--- 执行端：双端可用
---@return table|nil 变异配置索引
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

--- 合并后天变异效果。
--- 执行端：双端可用
---@param Mask number 后天变异位掩码
---@return table|nil 组合后的变异数据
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

--- 计算新增变异后的组合。
--- 执行端：双端可用
---@param Mask number 后天变异位掩码
---@param Row table 对应的数据表配置行
---@return number|nil 更新后的位掩码
---@return string|nil 拒绝变异的原因
function UGCGameData.NextMutationMask(Mask, Row)
    local Current = UGCGameData.GetMutations(Mask)
    if not Current or not Row then return nil, "变异数据无效" end
    if math.floor(Mask / Row.Key) % 2 == 1 then return nil, "已拥有该变异" end
    if #Current.Rows >= MutationLimit then return nil, "最多拥有" .. tostring(MutationLimit) .. "个后天变异" end
    return Mask + Row.Key
end

--- 拼接宝物展示名称。
--- 执行端：双端可用
---@param Config table 宝物配置行
---@param Data table 宝物数据条目
---@return string 含词条和变异前缀的名称
function UGCGameData.TreasureDisplayName(Config, Data)
    local Set = UGCGameData.GetTreasureTraits(Data.TraitMask)
    local Mutations = UGCGameData.GetMutations(Data.MutationMask)
    return (Mutations and Mutations.Prefix or "") .. (Set and Set.Prefix or "") .. tostring(Config.Name)
end

--- 计算宝物每秒收益。
--- 执行端：双端可用
---@param Config table 宝物配置行
---@param Scale number 宝物尺寸倍率
---@param Mask number 天然词条位掩码
---@param MutationMask number 后天变异位掩码
---@return string 向上取整的收益（金币/秒）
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

--- 编码隐藏款和天然词条。
--- 执行端：双端可用
---@param Item table 宝物数据条目
---@return number 宝物变体编码
function UGCGameData.TreasureVariant(Item)
    return Item.Hidden + (Item.TraitMask or 0)
end

--- 拆解宝物变体编码。
--- 执行端：双端可用
---@param Value number 宝物变体编码
---@return number|nil 隐藏款标志
---@return number|nil 天然词条位掩码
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
--- 整理宝物资源路径。
--- 执行端：双端可用
---@param Path string|userdata 资源路径或资源引用
---@return string|nil 有效的资源路径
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
--- 按下标读取资源数组。
--- 执行端：双端可用
---@param Values table|userdata 资源数组
---@param Index number 数组下标，从 1 开始
---@return any 指定位置的元素，无效时为 nil
function UGCGameData.TreasureArrayItem(Values, Index)
    if not Values then return nil end
    if Values.Num and Values.Get then
        if Index > Values:Num() then return nil end
        return Values:Get(Index)
    end
    return Values[Index]
end

--- 判断是否配置隐藏款资源。
--- 执行端：双端可用
---@param Config table 宝物配置行
---@return boolean 是否配置隐藏款资源
function UGCGameData.HasHiddenTreasure(Config)
    local Paths = Config and Config.TexturePath
    return UGCGameData.TreasureAssetPath(UGCGameData.TreasureArrayItem(Paths, 3)) ~= nil
end

-- 材质与图标共用同一套下标。
--- 确定宝物外观下标。
--- 执行端：双端可用
---@param Config table 宝物配置行
---@param bOriginalTreasure boolean 是否为原始宝物
---@param Hidden number 隐藏款标志，1 表示隐藏款
---@return number 原始、成品或隐藏款的资源序号
function UGCGameData.TreasureAppearanceIndex(Config, bOriginalTreasure, Hidden)
    if bOriginalTreasure then return 1 end
    if tonumber(Hidden) == 1 and UGCGameData.HasHiddenTreasure(Config) then return 3 end
    return 2
end

--- 加载宝物资源。
--- 执行端：双端可用
---@param Path string|userdata 资源路径或资源引用
---@return UObject|nil 加载到的资源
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
--- 查找宝物模型路径。
--- 执行端：双端可用
---@param Config table 宝物配置行
---@param bOriginalTreasure boolean 是否为原始宝物
---@return string|nil 模型资源路径
function UGCGameData.GetTreasureMeshPath(Config, bOriginalTreasure)
    local Paths = Config.MeshPath
    if not bOriginalTreasure then
        local Finished = UGCGameData.TreasureAssetPath(UGCGameData.TreasureArrayItem(Paths, 2))
        if Finished then return Finished end
    end
    return UGCGameData.TreasureAssetPath(UGCGameData.TreasureArrayItem(Paths, 1))
end

--- 应用宝物模型和外观。
--- 执行端：双端可用
---@param Component UStaticMeshComponent 应用外观的网格组件
---@param Config table 宝物配置行
---@param bOriginalTreasure boolean 是否为原始宝物
---@param Hidden number 隐藏款标志，1 表示隐藏款
---@return UStaticMesh|nil 应用的模型资源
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
--- 读取展台编号。
--- 执行端：双端可用
---@param Stand AActor 领地展台实例
---@return number 展台编号，无效时为 0
function UGCGameData.GetDisplayTableID(Stand)
    local ID = tonumber(Stand.TableID)
    if ID and ID > 0 and ID % 1 == 0 then return ID end
    return Stand.TerritorySlotID or 0
end

-- 动态布局的子 Actor 在两端名称不同。布局内用等级和展台编号区分，布局之间由附着父对象隔离。
function UGCGameData.GetDisplayName(Stand)
    if Stand.DisplayAnchor then
        if not UE.IsValid(Stand.DisplayAnchor) then return nil end
        return "Lv" .. Stand.DisplayAnchor.Level .. "/Table" .. UGCGameData.GetDisplayTableID(Stand)
    end
    return UGCObjectUtility.GetObjectName(Stand)
end

-- 未编号展台没有可存档的 ID，本局以宝物实际摆放状态为准。
--- 判断成品是否占用背包槽位。
--- 执行端：仅服务端
---@param Item table 宝物数据条目
---@return boolean 成品是否占用背包槽位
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
--- 获取区域配置索引。
---@return table|nil 区域索引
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

--- 查询区域门卫配置。
---@param AreaID number 宝物生成区域编号
---@return table 区域配置或默认配置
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

--- 按表路径获取宝物索引。
--- 执行端：双端可用
---@param Path string 资源路径
---@return table|nil 宝物配置索引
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

--- 查找宝物品质对应的访客配置。
---@param TypeID number 宝物类型编号
---@return table|nil 访客配置行
function UGCGameData.GetVisitorConfig(TypeID)
    TypeID = tonumber(TypeID)
    if not TypeID or TypeID <= 0 then return end
    local Index = UGCGameData.GetTreasureIndex(UGCGameData.TreasureTablePath)
    local Row = Index and Index.ByType[TypeID]
    return Row and StealXConfig.VisitorByQuality[tonumber(Row.Quality)]
end

-- 体型表只决定掉落时的随机缩放，不参与持宝减速。
--- 获取宝物尺寸抽取池。
--- 执行端：仅服务端
---@param Path string 资源路径
---@return table|nil 尺寸权重池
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
--- 计算抱持宝物的移动倍率。
---@param AreaID number 宝物生成区域编号
---@param Scale number 宝物尺寸倍率
---@return number|nil 相对正常移速的倍率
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
--- 执行端：仅服务端
---@param Pool table 宝物加权抽取池
---@return table|nil 抽中的配置条目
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
--- 随机生成宝物尺寸和款式。
--- 执行端：仅服务端
---@param Config table 宝物配置行
---@param SizePath string|nil 尺寸配置表路径，省略时使用默认表
---@return number|nil 模型缩放倍数
---@return number|nil 隐藏款标志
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

--- 计算宝物售价。
--- 执行端：双端可用
---@param Config table 宝物配置行
---@param bOriginal boolean 是否为原始宝物
---@return string|nil 出售所得金币数
function UGCGameData.GetTreasureSalePrice(Config, bOriginal)
    local Income = Config and BigNumber.ParseConfig(Config.CoinsPerSecond)
    local Rates = StealXConfig.Treasure
    local Price = BigNumber.MultiplyCeil(Income, bOriginal and Rates.OriginalSaleFactor or Rates.SaleFactor)
    if Price and Price ~= "0" then return Price end
end

---未鉴定棺材按区域原始宝物售价的中位数两倍结算，奇数时两个中位下标相同。
local CoffinPrices = {}
function UGCGameData.GetBagSalePrice(TypeID, bOriginal)
    local Index = UGCGameData.GetTreasureIndex(UGCGameData.TreasureTablePath)
    if not Index then return end
    if not UGCGameData.IsCoffin(TypeID) then
        return UGCGameData.GetTreasureSalePrice(Index.ByType[TypeID], bOriginal)
    end
    local Config = bOriginal and UGCGameData.GetCoffinConfig(TypeID)
    if not Config then return end
    local Area = Config.AreaID
    if CoffinPrices[Area] then return CoffinPrices[Area] end
    local Prices = {}
    for _, Row in pairs(Index.ByType) do
        if Row.AreaID == Area then
            local Price = UGCGameData.GetTreasureSalePrice(Row, true)
            if Price then Prices[#Prices + 1] = Price end
        end
    end
    if #Prices == 0 then return end
    table.sort(Prices, function(A, B) return BigNumber.Compare(A, B) < 0 end)
    CoffinPrices[Area] = BigNumber.Add(Prices[math.floor((#Prices + 1) / 2)], Prices[math.floor((#Prices + 2) / 2)])
    return CoffinPrices[Area]
end

function UGCGameData.GetBagIcon(TypeID, Config, bOriginal, Hidden)
    if UGCGameSystem.IsServer() or not Config then return end
    if UGCGameData.IsCoffin(TypeID) then return Config.Texture end
    local Appearance = UGCGameData.TreasureAppearanceIndex(Config, bOriginal, Hidden)
    return UGCGameData.TreasureArrayItem(Config.Image, Appearance)
end

local CommerceProducts
local CommerceObjects
local CommerceIconPaths = {}
local CommerceIcons = {}
local ShopCatalogWithAll
local TestProductID = 9000000
local TestItemID = 1001
UGCGameData.CommerceTablePath = "Asset/Data/Table/UGCShop.UGCShop"
UGCGameData.CommerceObjectTablePath = "Asset/Data/Table/UGCObject.UGCObject"

function UGCGameData.GetCommerceProducts()
    if CommerceProducts then return CommerceProducts end
    local Path = UGCGameData.CommerceTablePath
    local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(Path))
    if not Rows then return nil end
    local Products = {}
    for _, Row in pairs(Rows) do
        local ID = Row.ProductId
        if not ID or Products[ID] then
            ugcprint("[Commerce] Invalid ProductId " .. tostring(ID))
            return nil
        end
        Products[ID] = Row
    end
    CommerceProducts = Products
    return Products
end

function UGCGameData.GetCommerceObjects()
    if CommerceObjects then return CommerceObjects end
    local Path = UGCGameData.CommerceObjectTablePath
    local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(Path))
    if not Rows then return nil end
    local Objects = {}
    for _, Row in pairs(Rows) do
        local ID = tonumber(Row.ItemID)
        if not ID or Objects[ID] then
            ugcprint("[Commerce] Invalid ItemID " .. tostring(Row.ItemID))
        else
            Objects[ID] = Row
        end
    end
    CommerceObjects = Objects
    return Objects
end

--- 读取商品凭证图标路径，按 ItemID 缓存结果。
--- 执行端：双端可用
function UGCGameData.GetCommerceIconPath(ItemID)
    local ID = tonumber(ItemID)
    if not ID then return nil end
    local Cached = CommerceIconPaths[ID]
    if Cached then return Cached end
    local Objects = UGCGameData.GetCommerceObjects()
    if not Objects then return nil end
    local Row = Objects[ID]
    local Icon = Row and Row.ItemSmallIcon
    local Path
    if Icon ~= nil then
        local Ok, Raw = pcall(UGCObjectUtility.GetPathBySoftObjectPath, Icon)
        if Ok then
            Path = UGCGameData.TreasureAssetPath(Raw)
        else
            ugcprint("[Commerce] 商品图标路径解析失败 ItemID=" .. tostring(ID))
        end
    end
    if Path then CommerceIconPaths[ID] = Path end
    return Path
end

--- 加载商品凭证图标，按路径缓存有效资源。
--- 执行端：双端可用
function UGCGameData.LoadCommerceIcon(ItemID)
    local Path = UGCGameData.GetCommerceIconPath(ItemID)
    if not Path then return nil end
    local Cached = CommerceIcons[Path]
    if Cached and UE.IsValid(Cached) then return Cached end
    local Asset = UGCObjectUtility.LoadObject(Path)
    if not UGCObjectUtility.IsObjectValid(Asset) then
        ugcprint("[Commerce] 商品图标加载失败 Path=" .. Path)
        return nil
    end
    CommerceIcons[Path] = Asset
    return Asset
end

-- Amount 是单份凭证面额（十进制字符串），旧 1002..1015 保持原档面额。
local VoucherRules = {
    { ItemID = 1002, Category = "Coin", Amount = "24000" },
    { ItemID = 1003, Category = "Speed", Amount = "150000" },
    { ItemID = 1004, Category = "Speed", Amount = "1000000" },
    { ItemID = 1005, Category = "Speed", Amount = "10000000" },
    { ItemID = 1006, Category = "Speed", Amount = "50000000" },
    { ItemID = 1007, Category = "Speed", Amount = "500000000" },
    { ItemID = 1008, Category = "Speed", Amount = "1000000000" },
    { ItemID = 1009, Category = "Strength", Amount = "400000" },
    { ItemID = 1010, Category = "Strength", Amount = "4000000" },
    { ItemID = 1011, Category = "Strength", Amount = "400000000" },
    { ItemID = 1012, Category = "Coin", Amount = "200000" },
    { ItemID = 1013, Category = "Coin", Amount = "800000" },
    { ItemID = 1014, Category = "Coin", Amount = "4000000" },
    { ItemID = 1015, Category = "Coin", Amount = "8000000" },
    { ItemID = 1016, Category = "Coin", Amount = "8000" },
    { ItemID = 1017, Category = "Speed", Amount = "50000" },
    { ItemID = 1018, Category = "Strength", Amount = "400000" },
}
local VoucherRuleByItemID

--- 返回全部凭证兑换规则（含旧凭证），按 ItemID 升序。
--- 执行端：双端可用
---@return table 规则数组
function UGCGameData.GetShopVouchers()
    return VoucherRules
end

--- 按凭证物品 ID 查找交付规则，未注册交付时返回 nil。
--- 执行端：双端可用
function UGCGameData.GetShopVoucher(ItemID)
    if not VoucherRuleByItemID then
        VoucherRuleByItemID = {}
        for _, Rule in ipairs(VoucherRules) do
            VoucherRuleByItemID[Rule.ItemID] = Rule
        end
    end
    return VoucherRuleByItemID[tonumber(ItemID)]
end

local function IsShopProductVisible(Row)
    if tonumber(Row.ProductId) == TestProductID or tonumber(Row.ItemID) == TestItemID then return false end
    return Row.AvailableForSale == EAvailableForSale.PermanentSale
        and Row.CurrencyType == ECurrencyType.OasisCoin
        and Row.StoreId == EStoreId.InGame
end

local function CompareShopPacks(A, B)
    local PA, PB = tonumber(A.Row.SortPriority) or 0, tonumber(B.Row.SortPriority) or 0
    if PA ~= PB then return PA < PB end
    return (tonumber(A.Row.ProductId) or 0) < (tonumber(B.Row.ProductId) or 0)
end

--- 整理全部在售分类与商品，与凭证白名单无关；有商品的分类按 TabID 升序。
--- 执行端：双端可用
function UGCGameData.GetShopCatalog()
    if ShopCatalogWithAll and (#ShopCatalogWithAll == 0 or ShopCatalogWithAll[1].TabID == "All") then
        return ShopCatalogWithAll
    end
    local Products = UGCGameData.GetCommerceProducts()
    if not Products then return {} end
    local Groups = {}
    local AllPacks = {}
    for _, Row in pairs(Products) do
        if IsShopProductVisible(Row) then
            local TabID = tonumber(Row.TabID)
            if TabID and TabID % 1 == 0 then
                local Packs = Groups[TabID]
                if not Packs then
                    Packs = {}
                    Groups[TabID] = Packs
                end
                local Pack = { Row = Row }
                Packs[#Packs + 1] = Pack
                AllPacks[#AllPacks + 1] = Pack
            else
                ugcprint("[Commerce] 商品缺少有效 TabID ProductId=" .. tostring(Row.ProductId))
            end
        end
    end
    local TabIDs = {}
    for TabID in pairs(Groups) do TabIDs[#TabIDs + 1] = TabID end
    table.sort(TabIDs)
    local Tabs = {}
    local Names = StealXConfig.ShopTabs
    if #AllPacks > 0 then
        table.sort(AllPacks, CompareShopPacks)
        Tabs[1] = { TabID = "All", Name = "全部", Packs = AllPacks }
    end
    for _, TabID in ipairs(TabIDs) do
        local Packs = Groups[TabID]
        table.sort(Packs, CompareShopPacks)
        local Name = Names and Names[TabID]
        if type(Name) ~= "string" or Name == "" then Name = "分类" .. tostring(TabID) end
        Tabs[#Tabs + 1] = { TabID = TabID, Name = Name, Packs = Packs }
    end
    ShopCatalogWithAll = Tabs
    return Tabs
end

--- 按 TabID 返回分类下的商品，按 SortPriority 再 ProductId 升序。
--- 执行端：双端可用
function UGCGameData.GetShopPacksByTab(TabID)
    local ID = TabID == "All" and "All" or tonumber(TabID)
    for _, Tab in ipairs(UGCGameData.GetShopCatalog()) do
        if Tab.TabID == ID then return Tab.Packs end
    end
    return {}
end

function UGCGameData.GetCommerceTestProduct()
    if not UGCGameSystem.IsUGCPIE() then return nil end
    local Products = UGCGameData.GetCommerceProducts()
    local Row = Products and Products[TestProductID]
    if Row and tonumber(Row.ItemID) == TestItemID then return Row end
end

return UGCGameData
