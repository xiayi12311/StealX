---@class BP_SpawnOriginalTreasureArea_Base_C:AActor
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field AreaID int32
--Edit Below--
local BP_SpawnOriginalTreasureArea_Base = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

-- 原始宝物生成点位：按点位 AreaID 在宝物表里筛出同 AreaID 的行，按 DropWeight 加权随机抽取一种原始宝物，
-- 在点位位置生成对应的原始宝物（BP_OriginalTreasure_Base），并把宝物表的 TypeID 写进原始宝物的 TypeID。
-- 不在开局自动生成：只能由外部手动调用 SpawnOriginalTreasureByAreaID() 触发（GM 指令 SpawnOriginalTreasureArea，或玩法代码按需调用）。
-- 刷新语义：同一轮调用中先生成新的，再清掉本点位上一轮留下的原始宝物，反复调用不会越叠越多。
-- 放下规则：本点位生成的原始宝物，若在「AreaID 对应的区域」内被放下 → 传回原生成点；在区域外放下则留在原地。
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.NewPlayerGuide")

-- 宝物表路径（与 BP_OriginalTreasure_Base 共用同一张表）
BP_SpawnOriginalTreasureArea_Base.TreasureTablePath = 'Asset/Data/Table/YX_TreasureTable.YX_TreasureTable'

-- 原始宝物蓝图类路径（运行时生成用；改原始宝物蓝图位置时同步改这里）
BP_SpawnOriginalTreasureArea_Base.OriginalTreasureClassPath = 'Asset/Blueprint/YXBlueprint/OriginalTreasure/BP_OriginalTreasure_Base.BP_OriginalTreasure_Base_C'

-- 区域蓝图类路径：判断原始宝物的落点是否在「AreaID 对应的区域」内
BP_SpawnOriginalTreasureArea_Base.AreaClassPath = 'Asset/Blueprint/YXBlueprint/Area/BP_Area_Base.BP_Area_Base_C'

-- 生成位置相对点位原点的 Z 偏移：点位贴地摆放时保持 0；
-- 原始宝物模型原点不在底部（会陷地或悬空）时微调此值
BP_SpawnOriginalTreasureArea_Base.SpawnOffsetZ = 0

--- 原始宝物蓝图类（缓存一次，避免每次生成都 LoadClass）
--- 执行端：双端可用
---@return UClass|nil 加载失败返回 nil
function BP_SpawnOriginalTreasureArea_Base:GetOriginalTreasureClass()
    if self.OriginalTreasureClass ~= nil then
        return self.OriginalTreasureClass
    end

    self.OriginalTreasureClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.OriginalTreasureClassPath))
    if self.OriginalTreasureClass == nil then
        ugcprint("[BP_SpawnOriginalTreasureArea_Base] 加载原始宝物类失败: " .. self.OriginalTreasureClassPath)
    end

    return self.OriginalTreasureClass
end

-- ⭐ 刷新清理 ⭐
--- 清掉本点位上一轮生成的原始宝物，让「再生成一次」是刷新而不是叠加
--- 只销毁还在点位上的原始宝物（Free 状态）；已被玩家拾取 / 正在鉴定的原始宝物不销毁——
--- 原始宝物的状态就是唯一真相，删掉会让玩家手里的原始宝物凭空消失。这类原始宝物顺带放弃跟踪
--- 只跟踪本源自己生成的原始宝物，关卡里手摆的原始宝物不受影响
--- 执行端：仅服务端
---@return number 实际清理掉的原始宝物数量
function BP_SpawnOriginalTreasureArea_Base:ClearSpawnedOriginalTreasures()
    local OriginalTreasureList = self.SpawnedOriginalTreasures
    self.SpawnedOriginalTreasures = {}
    if OriginalTreasureList == nil then
        return 0
    end

    local Cleared = 0
    for _, OriginalTreasure in ipairs(OriginalTreasureList) do
        if UGCObjectUtility.IsObjectValid(OriginalTreasure) then
            if OriginalTreasure:IsFree() then
                UGCActorComponentUtility.DestroyActor(OriginalTreasure)
                Cleared = Cleared + 1
            else
                ugcprint("[BP_SpawnOriginalTreasureArea_Base] 上一轮的原始宝物已被拾取/鉴定中，保留不清理，AreaID=" .. tostring(self.AreaID))
            end
        end
    end

    return Cleared
end

-- ⭐ 生成（仅服务端）⭐
--- 按点位 AreaID 加权随机选取一种原始宝物，在点位位置生成一件原始宝物
--- 刷新语义：生成成功后清掉本点位上一轮留下的原始宝物（详见 ClearSpawnedOriginalTreasures）
--- 执行端：仅服务端
---@return BP_OriginalTreasure_Base|nil 生成的原始宝物，失败返回 nil
function BP_SpawnOriginalTreasureArea_Base:SpawnOriginalTreasureByAreaID()
    if not UGCGameSystem.IsServer() then
        return nil
    end

    local AreaID = tonumber(self.AreaID) or 0
    local Index = GameData.GetTreasureIndex(self.TreasureTablePath)
    if not Index then return nil end
    local Entry = GameData.PickTreasureEntry(Index.ByArea[AreaID])
    if not Entry then
        ugcprint("[BP_SpawnOriginalTreasureArea_Base] 无有效宝物或正刷新权重，AreaID=" .. tostring(AreaID))
        return nil
    end
    local TypeID, Row = Entry.TypeID, Entry.Row

    local OriginalTreasureClass = self:GetOriginalTreasureClass()
    if OriginalTreasureClass == nil then
        return nil
    end

    local Loc = UGCActorComponentUtility.GetActorLocation(self)
    local Rot = UGCActorComponentUtility.GetActorRotation(self)
    if Loc == nil then
        ugcprint("[BP_SpawnOriginalTreasureArea_Base] 取不到点位位置，跳过生成，AreaID=" .. tostring(self.AreaID))
        return nil
    end

    local SpawnLoc = Vector.New(Loc.X, Loc.Y, Loc.Z + (tonumber(self.SpawnOffsetZ) or 0))
    local SpawnRot = Rot or Rotator.New(0, 0, 0)
    local OriginalTreasure = UGCActorComponentUtility.SpawnActor(self, OriginalTreasureClass, SpawnLoc, SpawnRot, Vector.New(1, 1, 1), nil)
    if OriginalTreasure == nil then
        ugcprint("[BP_SpawnOriginalTreasureArea_Base] 生成原始宝物失败，AreaID=" .. tostring(self.AreaID))
        return nil
    end

    -- 刷新：新原始宝物已经生成成功，再清掉上一轮留下的原始宝物（旧列表里不含刚生成这个，不会误删）
    self:ClearSpawnedOriginalTreasures()
    self.SpawnedOriginalTreasures = { OriginalTreasure }

    -- 原始宝物的 BeginPlay 早于这里，生成时 TypeID 还是 0，需要再初始化一次配置
    OriginalTreasure:InitOriginalTreasureType(TypeID)

    -- 记录出生信息（仅服务端，不需要同步）：放下时若在对应区域内，原始宝物会传回这个位置
    OriginalTreasure.OriginalTreasureSpawnArea = self
    OriginalTreasure.OriginalTreasureSpawnLocation = SpawnLoc
    NewGuide.Notify("originalTreasure",OriginalTreasure)

    ugcprint("[BP_SpawnOriginalTreasureArea_Base] 生成原始宝物：AreaID=" .. tostring(self.AreaID)
        .. " TypeID=" .. tostring(TypeID) .. " Name=" .. tostring(Row.Name))

    return OriginalTreasure
end

-- ⭐ 落点结算（对外接口，仅服务端）⭐
--- 原始宝物被放下后由 BP_OriginalTreasure_Base:SettleDroppedOriginalTreasure() 调过来：
---   落点在「AreaID 与本点位相同」的区域盒内 → 传回原生成点，返回 true；
---   区域外 / 点位没配 AreaID / 找不到对应区域 → 不动，返回 false（原始宝物留在原地）
--- 执行端：仅服务端
---@param OriginalTreasure BP_OriginalTreasure_Base 被放下的原始宝物
---@return boolean 已传回生成点为 true
function BP_SpawnOriginalTreasureArea_Base:ResolveDroppedOriginalTreasure(OriginalTreasure)
    if not UGCGameSystem.IsServer() then
        return false
    end
    if OriginalTreasure == nil or not UGCObjectUtility.IsObjectValid(OriginalTreasure) then
        return false
    end

    local OriginalTreasureLoc = UGCActorComponentUtility.GetActorLocation(OriginalTreasure)
    if OriginalTreasureLoc == nil then
        return false
    end
    if not self:IsLocationInMyArea(OriginalTreasureLoc) then
        return false
    end

    -- 生成时记录的坐标优先；极端情况（字段丢失）退回点位当前位置
    local HomeLoc = OriginalTreasure.OriginalTreasureSpawnLocation or UGCActorComponentUtility.GetActorLocation(self)
    if HomeLoc == nil then
        return false
    end

    UGCActorComponentUtility.SetActorLocation(OriginalTreasure, HomeLoc)
    ugcprint("[BP_SpawnOriginalTreasureArea_Base] 原始宝物在对应区域内被放下，已传回生成点 AreaID=" .. tostring(self.AreaID))

    return true
end

--- 区域蓝图类（首次用到才加载；加载失败不缓存，下次重试）
--- 执行端：仅服务端
---@return UClass|nil 加载失败返回 nil
function BP_SpawnOriginalTreasureArea_Base:GetAreaClass()
    if self.AreaClass ~= nil then
        return self.AreaClass
    end

    self.AreaClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.AreaClassPath))
    if self.AreaClass == nil then
        ugcprint("[BP_SpawnOriginalTreasureArea_Base] 加载区域类失败: " .. self.AreaClassPath)
    end

    return self.AreaClass
end

--- 落点是否落在「AreaID 与本点位相同」的区域盒内
--- 命中过的区域 Actor 缓存下来，之后只做盒判定，不再全场景扫
--- 执行端：仅服务端
---@param Location Vector 待判定的世界坐标
---@return boolean 在对应区域盒内为 true
function BP_SpawnOriginalTreasureArea_Base:IsLocationInMyArea(Location)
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

return BP_SpawnOriginalTreasureArea_Base
