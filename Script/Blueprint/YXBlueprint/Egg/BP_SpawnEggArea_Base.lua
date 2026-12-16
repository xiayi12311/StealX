---@class BP_SpawnEggArea_Base_C:AActor
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field AreaID int32
--Edit Below--
-- 蛋生成点位：按点位 AreaID 在蛋表里筛出同 AreaID 的行，按 DropWeight 加权随机挑一个蛋种，
-- 在点位位置生成对应的宠物蛋（BP_Egg_Base），并把蛋表的 TypeID 写进蛋的 EggTypeID。
-- 不在开局自动生成：只能由外部手动调用 SpawnEggByAreaID() 触发（GM 指令 SpawnEggArea，或玩法代码按需调用）。
-- 刷新语义：同一轮调用中先生成新的，再清掉本点位上一轮留下的蛋，反复调用不会越叠越多。
-- 放下规则：本点位生成的蛋，若在「AreaID 对应的区域」内被放下 → 传回原生成点；在区域外放下则留在原地。
local BP_SpawnEggArea_Base = {}
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.NewPlayerGuide")

-- 蛋表路径（与 BP_Egg_Base 共用同一张表）
BP_SpawnEggArea_Base.EggTablePath = 'Asset/Data/Table/YX_EggTable.YX_EggTable'

-- 蛋蓝图类路径（运行时生成用；改蛋蓝图位置时同步改这里）
BP_SpawnEggArea_Base.EggClassPath = 'Asset/Blueprint/YXBlueprint/Egg/BP_Egg_Base.BP_Egg_Base_C'

-- 区域蓝图类路径：判断蛋的落点是否在「AreaID 对应的区域」内
BP_SpawnEggArea_Base.AreaClassPath = 'Asset/Blueprint/YXBlueprint/Area/BP_Area_Base.BP_Area_Base_C'

-- 生成位置相对点位原点的 Z 偏移：点位贴地摆放时保持 0；
-- 蛋模型原点不在底部（会陷地或悬空）时微调此值
BP_SpawnEggArea_Base.SpawnOffsetZ = 0

-- 蛋表的进程内缓存：一次批量生成里多个点位只读一次表
BP_SpawnEggArea_Base.EggTableCache = nil
BP_SpawnEggArea_Base.EggTableLoaded = false

-- ⭐ 表数据 ⭐
--- 蛋表（按行取用；注意字段 ID 在结构体里已改名为 TypeID，读的时候两种都兼容）
--- 表数据进程内只读，加载一次后缓存
--- 执行端：双端可用
---@return table|nil 蛋表数据，加载失败返回 nil
function BP_SpawnEggArea_Base:GetEggTable()
    if BP_SpawnEggArea_Base.EggTableLoaded then
        return BP_SpawnEggArea_Base.EggTableCache
    end

    BP_SpawnEggArea_Base.EggTableLoaded = true
    BP_SpawnEggArea_Base.EggTableCache = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(self.EggTablePath))
    if BP_SpawnEggArea_Base.EggTableCache == nil then
        ugcprint("[BP_SpawnEggArea_Base] 加载蛋表失败: " .. self.EggTablePath)
    end

    return BP_SpawnEggArea_Base.EggTableCache
end

--- 取该点位 AreaID 对应的候选行：AreaID 相等且 DropWeight > 0
--- 执行端：仅服务端（生成链路内部调用）
---@return table|nil 候选行列表，无匹配返回 nil
function BP_SpawnEggArea_Base:GetCandidateRows()
    local AreaID = tonumber(self.AreaID) or 0
    if AreaID <= 0 then
        ugcprint("[BP_SpawnEggArea_Base] AreaID 未配置（=0），跳过生成")
        return nil
    end

    local TableData = self:GetEggTable()
    if TableData == nil then
        return nil
    end

    local Candidates = {}
    local AreaMatched, TotalRows = 0, 0
    for _, Row in pairs(TableData) do
        TotalRows = TotalRows + 1
        if tonumber(Row.AreaID) == AreaID then
            AreaMatched = AreaMatched + 1
            if (tonumber(Row.DropWeight) or 0) > 0 then
                table.insert(Candidates, Row)
            end
        end
    end

    if #Candidates == 0 then
        -- 分开报：是表里根本没有这个 AreaID，还是行匹配上了但权重没填
        if AreaMatched == 0 then
            ugcprint("[BP_SpawnEggArea_Base] 蛋表(共 " .. TotalRows .. " 行)里没有 AreaID=" .. AreaID .. " 的行")
        else
            ugcprint("[BP_SpawnEggArea_Base] 蛋表里 AreaID=" .. AreaID .. " 有 " .. AreaMatched .. " 行，但 DropWeight 全为 0")
        end
        return nil
    end

    return Candidates
end

--- 在候选行里按 DropWeight 加权随机挑一行（权重越大越容易出）
--- 执行端：仅服务端
---@param Candidates table 候选行列表（由 GetCandidateRows 提供）
---@return table 选中的蛋表行
function BP_SpawnEggArea_Base:PickRowByWeight(Candidates)
    local Total = 0
    for _, Row in ipairs(Candidates) do
        Total = Total + (tonumber(Row.DropWeight) or 0)
    end

    -- 权重全为 0 时（理论上已被过滤掉）兜底取第一行，避免一个蛋都不生成
    if Total <= 0 then
        return Candidates[1]
    end

    local R = UGCMathUtility.RandomFloat() * Total
    local Acc = 0
    for _, Row in ipairs(Candidates) do
        Acc = Acc + (tonumber(Row.DropWeight) or 0)
        if R < Acc then
            return Row
        end
    end

    return Candidates[#Candidates]
end

--- 蛋蓝图类（缓存一次，避免每次生成都 LoadClass）
--- 执行端：双端可用
---@return UClass|nil 加载失败返回 nil
function BP_SpawnEggArea_Base:GetEggClass()
    if self.EggClass ~= nil then
        return self.EggClass
    end

    self.EggClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.EggClassPath))
    if self.EggClass == nil then
        ugcprint("[BP_SpawnEggArea_Base] 加载蛋类失败: " .. self.EggClassPath)
    end

    return self.EggClass
end

--- 行里的蛋种 ID：结构体字段已由 ID 改名为 TypeID，两个名字都读，谁有值用谁
--- 执行端：双端可用（静态函数）
---@param Row table 蛋表行
---@return number 蛋种 ID，读不到返回 0
function BP_SpawnEggArea_Base.GetRowTypeID(Row)
    return tonumber(Row.TypeID) or tonumber(Row.ID) or 0
end

-- ⭐ 刷新清理 ⭐
--- 清掉本点位上一轮生成的蛋，让「再生成一次」是刷新而不是叠加
--- 只销毁还在点位上的蛋（Free 状态）；已被玩家拾取 / 正在孵化的蛋不销毁——
--- 蛋的状态就是唯一真相，删掉会让玩家手里的蛋凭空消失。这类蛋顺带放弃跟踪
--- 只跟踪本源自己生成的蛋，关卡里手摆的蛋不受影响
--- 执行端：仅服务端
---@return number 实际清理掉的蛋数量
function BP_SpawnEggArea_Base:ClearSpawnedEggs()
    local EggList = self.SpawnedEggs
    self.SpawnedEggs = {}
    if EggList == nil then
        return 0
    end

    local Cleared = 0
    for _, Egg in ipairs(EggList) do
        if UGCObjectUtility.IsObjectValid(Egg) then
            if Egg:IsFree() then
                UGCActorComponentUtility.DestroyActor(Egg)
                Cleared = Cleared + 1
            else
                ugcprint("[BP_SpawnEggArea_Base] 上一轮的蛋已被拾取/孵化中，保留不清理，AreaID=" .. tostring(self.AreaID))
            end
        end
    end

    return Cleared
end

-- ⭐ 生成（仅服务端）⭐
--- 按点位 AreaID 加权随机选一个蛋种，在点位位置生成一个蛋
--- 刷新语义：生成成功后清掉本点位上一轮留下的蛋（详见 ClearSpawnedEggs）
--- 执行端：仅服务端
---@return BP_Egg_Base|nil 生成的蛋，失败返回 nil
function BP_SpawnEggArea_Base:SpawnEggByAreaID()
    if not UGCGameSystem.IsServer() then
        return nil
    end

    local Candidates = self:GetCandidateRows()
    if Candidates == nil then
        return nil
    end

    local Row = self:PickRowByWeight(Candidates)
    local TypeID = BP_SpawnEggArea_Base.GetRowTypeID(Row)
    if TypeID <= 0 then
        ugcprint("[BP_SpawnEggArea_Base] 蛋表行的 TypeID/ID 无效，跳过生成，AreaID=" .. tostring(self.AreaID))
        return nil
    end

    local EggClass = self:GetEggClass()
    if EggClass == nil then
        return nil
    end

    local Loc = UGCActorComponentUtility.GetActorLocation(self)
    local Rot = UGCActorComponentUtility.GetActorRotation(self)
    if Loc == nil then
        ugcprint("[BP_SpawnEggArea_Base] 取不到点位位置，跳过生成，AreaID=" .. tostring(self.AreaID))
        return nil
    end

    local SpawnLoc = Vector.New(Loc.X, Loc.Y, Loc.Z + (tonumber(self.SpawnOffsetZ) or 0))
    local SpawnRot = Rot or Rotator.New(0, 0, 0)
    local Egg = UGCActorComponentUtility.SpawnActor(self, EggClass, SpawnLoc, SpawnRot, Vector.New(1, 1, 1), nil)
    if Egg == nil then
        ugcprint("[BP_SpawnEggArea_Base] 生成蛋失败，AreaID=" .. tostring(self.AreaID))
        return nil
    end

    -- 刷新：新蛋已经生成成功，再清掉上一轮留下的蛋（旧列表里不含刚生成这个，不会误删）
    self:ClearSpawnedEggs()
    self.SpawnedEggs = { Egg }

    -- 蛋的 BeginPlay 早于这里，生成时 EggTypeID 还是 0，需要再初始化一次配置
    Egg:InitEggType(TypeID)

    -- 记录出生信息（仅服务端，不需要同步）：放下时若在对应区域内，蛋会传回这个位置
    Egg.EggSpawnArea = self
    Egg.EggSpawnLocation = SpawnLoc
    NewGuide.Notify("egg",Egg)

    ugcprint("[BP_SpawnEggArea_Base] 生成蛋：AreaID=" .. tostring(self.AreaID)
        .. " TypeID=" .. tostring(TypeID) .. " Name=" .. tostring(Row.Name))

    return Egg
end

-- ⭐ 落点结算（对外接口，仅服务端）⭐
--- 蛋被放下后由 BP_Egg_Base:SettleDroppedEgg() 调过来：
---   落点在「AreaID 与本点位相同」的区域盒内 → 传回原生成点，返回 true；
---   区域外 / 点位没配 AreaID / 找不到对应区域 → 不动，返回 false（蛋留在原地）
--- 执行端：仅服务端
---@param Egg BP_Egg_Base 被放下的蛋
---@return boolean 已传回生成点为 true
function BP_SpawnEggArea_Base:ResolveDroppedEgg(Egg)
    if not UGCGameSystem.IsServer() then
        return false
    end
    if Egg == nil or not UGCObjectUtility.IsObjectValid(Egg) then
        return false
    end

    local EggLoc = UGCActorComponentUtility.GetActorLocation(Egg)
    if EggLoc == nil then
        return false
    end
    if not self:IsLocationInMyArea(EggLoc) then
        return false
    end

    -- 生成时记录的坐标优先；极端情况（字段丢失）退回点位当前位置
    local HomeLoc = Egg.EggSpawnLocation or UGCActorComponentUtility.GetActorLocation(self)
    if HomeLoc == nil then
        return false
    end

    UGCActorComponentUtility.SetActorLocation(Egg, HomeLoc)
    ugcprint("[BP_SpawnEggArea_Base] 蛋在对应区域内被放下，已传回生成点 AreaID=" .. tostring(self.AreaID))

    return true
end

--- 区域蓝图类（首次用到才加载；加载失败不缓存，下次重试）
--- 执行端：仅服务端
---@return UClass|nil 加载失败返回 nil
function BP_SpawnEggArea_Base:GetAreaClass()
    if self.AreaClass ~= nil then
        return self.AreaClass
    end

    self.AreaClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.AreaClassPath))
    if self.AreaClass == nil then
        ugcprint("[BP_SpawnEggArea_Base] 加载区域类失败: " .. self.AreaClassPath)
    end

    return self.AreaClass
end

--- 落点是否落在「AreaID 与本点位相同」的区域盒内
--- 命中过的区域 Actor 缓存下来，之后只做盒判定，不再全场景扫
--- 执行端：仅服务端
---@param Location Vector 待判定的世界坐标
---@return boolean 在对应区域盒内为 true
function BP_SpawnEggArea_Base:IsLocationInMyArea(Location)
    local AreaID = tonumber(self.AreaID) or 0
    if AreaID <= 0 then
        return false
    end

    local Cached = self.AreaActor
    if Cached ~= nil and UGCObjectUtility.IsObjectValid(Cached) then
        return (tonumber(Cached:GetAreaID()) or 0) == AreaID and Cached:IsPointInside(Location)
    end

    local AreaClass = self:GetAreaClass()
    if AreaClass == nil then
        return false
    end

    local Areas = UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), AreaClass)
    if Areas == nil then
        return false
    end

    for _, Area in ipairs(Areas) do
        if UGCObjectUtility.IsObjectValid(Area) and (tonumber(Area:GetAreaID()) or 0) == AreaID then
            self.AreaActor = Area
            return Area:IsPointInside(Location)
        end
    end

    return false
end

return BP_SpawnEggArea_Base
