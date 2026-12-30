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
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.NewPlayerGuide")

-- 宝物表路径（与 BP_OriginalTreasure_Base 共用同一张表）
BP_SpawnOriginalTreasureArea_Base.TreasureTablePath = 'Asset/Data/Table/YX_TreasureTable.YX_TreasureTable'

-- 原始宝物蓝图类路径（运行时生成用；改原始宝物蓝图位置时同步改这里）
BP_SpawnOriginalTreasureArea_Base.OriginalTreasureClassPath = 'Asset/Blueprint/YXBlueprint/OriginalTreasure/BP_OriginalTreasure_Base.BP_OriginalTreasure_Base_C'

-- 生成位置相对点位原点的 Z 偏移：点位贴地摆放时保持 0；
-- 原始宝物模型原点不在底部（会陷地或悬空）时微调此值
BP_SpawnOriginalTreasureArea_Base.SpawnOffsetZ = 0

--- 原始宝物蓝图类（缓存一次，避免每次生成都 LoadClass）
--- 执行端：双端可用
---@return UClass|nil 已加载的蓝图类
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
---@return number 本次清理的件数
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
---@return BP_OriginalTreasure_Base_C|nil 生成的宝物，失败时返回 nil
function BP_SpawnOriginalTreasureArea_Base:SpawnOriginalTreasureByAreaID(Coffin, bCoffinOnly)
    if not UGCGameSystem.IsServer() then
        return nil
    end

    local AreaID = tonumber(self.AreaID) or 0
    local Index = GameData.GetTreasureIndex(self.TreasureTablePath)
    if not Index then return nil end
    local Entry = Coffin or GameData.PickTreasureEntry(Index.ByArea[AreaID])
    if not Entry then
        ugcprint("[BP_SpawnOriginalTreasureArea_Base] 无有效宝物或正刷新权重，AreaID=" .. tostring(AreaID))
        return nil
    end
    local TypeID, Row = Entry.TypeID, Entry.Row

    local OriginalTreasureClass = self:GetOriginalTreasureClass()
    if Coffin then
        OriginalTreasureClass = GameData.GetCoffinClass()
        if not OriginalTreasureClass and not bCoffinOnly then return self:SpawnOriginalTreasureByAreaID() end
    end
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
    if Coffin and (not UE.IsValid(OriginalTreasure) or not OriginalTreasure:InitOriginalTreasureType(TypeID)) then
        if UE.IsValid(OriginalTreasure) then UGCActorComponentUtility.DestroyActor(OriginalTreasure) end
        ugcprint("[BP_SpawnOriginalTreasureArea_Base] 棺材生成或初始化失败 CoffinID=" .. tostring(-TypeID))
        if bCoffinOnly then return nil end
        return self:SpawnOriginalTreasureByAreaID()
    end
    if OriginalTreasure == nil then
        ugcprint("[BP_SpawnOriginalTreasureArea_Base] 生成原始宝物失败，AreaID=" .. tostring(self.AreaID))
        return nil
    end

    -- 刷新：新原始宝物已经生成成功，再清掉上一轮留下的原始宝物（旧列表里不含刚生成这个，不会误删）
    self:ClearSpawnedOriginalTreasures()
    self.SpawnedOriginalTreasures = { OriginalTreasure }

    -- 原始宝物的 BeginPlay 早于这里，生成时 TypeID 还是 0，需要再初始化一次配置
    if not Coffin then OriginalTreasure:InitOriginalTreasureType(TypeID) end

    -- 记录出生信息（仅服务端，不需要同步）：放下时若在对应区域内，原始宝物会传回这个位置
    OriginalTreasure.OriginalTreasureSpawnArea = self
    OriginalTreasure.OriginalTreasureSpawnLocation = SpawnLoc
    NewGuide.Notify("originalTreasure",OriginalTreasure)

    ugcprint("[BP_SpawnOriginalTreasureArea_Base] 生成原始宝物：AreaID=" .. tostring(self.AreaID)
        .. " TypeID=" .. tostring(TypeID) .. " Name=" .. tostring(Row.Name))

    return OriginalTreasure
end

-- ⭐ 落点结算（对外接口，仅服务端）⭐
--- 根据掉落区域或门卫归还标志处理宝物。
---@param Item BP_OriginalTreasure_Base_C 待回收的原始宝物
---@param bGuardianRecovery boolean|nil 是否由门卫回收触发
---@return boolean 是否完成落点处理
function BP_SpawnOriginalTreasureArea_Base:ResolveDroppedOriginalTreasure(Item, bGuardianRecovery)
    if not UGCGameSystem.IsServer() then return false end
    local Area = self.AreaActor
    if not UE.IsValid(Area) or not UE.IsValid(Item) then return false end
    local Location = UGCActorComponentUtility.GetActorLocation(Item)
    local Field = Location and Area:GetFieldAreaAt(Location)
    if bGuardianRecovery and Field and Field:GetAreaID() >= Area:GetAreaID() then
        Area:QueueGuardianTreasure(Item)
        return true
    end
    Area:RemoveGuardianTask(Item.GuardianTask)
    Area:OnOriginalTreasureHoldCheck()
    -- 死亡、离线沿用原有区内归位规则，不继续占队。
    if not bGuardianRecovery and Location and Area:IsPointInside(Location) then
        UGCActorComponentUtility.SetActorLocation(Item, Item.OriginalTreasureSpawnLocation or self:K2_GetActorLocation())
        return true
    end
    return false
end

return BP_SpawnOriginalTreasureArea_Base
