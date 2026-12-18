---@class YX_DisplayTableComponent_C:ActorComponent
--Edit Below--
local YX_DisplayTableComponent = {}

YX_DisplayTableComponent.DisplayTableCacheInterval = 0.2
-- 展台蓝图类路径列表（改展台蓝图位置时同步改这里）：正式展台与测试展台（DisplayTest）都算展台
YX_DisplayTableComponent.DisplayTableClassPaths = {
    'Asset/Blueprint/YXBlueprint/DisplayTable/BP_DisplayTable_Base.BP_DisplayTable_Base_C',
    'Asset/Blueprint/YXBlueprint/DisplayTable/DisplayTest.DisplayTest_C',
}

--- 按路径取类（缓存一次）
--- 执行端：双端可用
---@param ClassPath string 蓝图类路径
---@return UClass|nil 加载失败返回 nil
function YX_DisplayTableComponent:GetClassByPath(ClassPath)
    if self.PathClassCache == nil then
        self.PathClassCache = {}
    end

    local Cached = self.PathClassCache[ClassPath]
    if Cached ~= nil then
        return Cached
    end

    local Class = UGCObjectUtility.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(ClassPath))
    if Class == nil then
        ugcprint("[YX_DisplayTableComponent] 加载类失败: " .. tostring(ClassPath))
        return nil
    end

    self.PathClassCache[ClassPath] = Class
    return Class
end

--- 取场景内全部展台（带 0.2s 缓存）
--- 执行端：双端可用
---@return table|nil 展台列表
function YX_DisplayTableComponent:GetDisplayTableList()
    local Now = UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())
    if Now ~= nil and self.DisplayTableListCache ~= nil
        and (Now - (tonumber(self.DisplayTableListCacheTime) or -1000)) < (tonumber(self.DisplayTableCacheInterval) or 0.2) then
        return self.DisplayTableListCache
    end

    local List = {}
    for _, ClassPath in ipairs(self.DisplayTableClassPaths) do
        local Class = self:GetClassByPath(ClassPath)
        if Class ~= nil then
            local Actors = UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), Class)
            if Actors ~= nil then
                for _, Actor in ipairs(Actors) do
                    List[#List + 1] = Actor
                end
            end
        end
    end

    self.DisplayTableListCache = List
    self.DisplayTableListCacheTime = Now
    return List
end

function YX_DisplayTableComponent:GetDisplayedTreasure(Table)
    if UGCGameSystem.IsServer() then
        local Treasure = Table.DisplayedTreasure
        if Treasure and UGCObjectUtility.IsObjectValid(Treasure) and Treasure:IsPlaced() then
            return Treasure
        end
        return nil
    end

    -- 只检查本展台的直接子对象，允许附着关系与状态在不同帧到达。
    for _, Child in ipairs(UGCActorComponentUtility.GetAttachedActors(Table, false)) do
        if UGCObjectUtility.IsObjectValid(Child) and Child.IsPlaced and Child:IsPlaced() then
            return Child
        end
    end
    return nil
end

-- 只取可见台面的世界包围盒，排除交互 Box。无有效尺寸时保留手持状态。
function YX_DisplayTableComponent:GetDisplayLocation(Table)
    local Mesh = Table:GetDisplayMesh()
    if not Mesh or not UGCObjectUtility.IsObjectValid(Mesh) then return nil end
    local Center, Extent = Mesh:GetBoundsOirgin(), Mesh:GetBoundsBoxExtent()
    if not Center or not Extent or Extent.X <= 0 or Extent.Y <= 0 then return nil end
    return Vector.New(Center.X, Center.Y, Center.Z + Extent.Z + (tonumber(Table.DisplayOffsetZ) or 0))
end

--- 角色是否站在本展台的 Box 内（手工做盒判定：盒体可能旋转过，这里按未旋转近似，和跑步机同一套做法）
--- 执行端：双端可用
---@param PawnLoc Vector 当次查询的角色位置
---@return boolean 在盒内为 true
function YX_DisplayTableComponent:IsPawnInsideBox(Table, PawnLoc)
    local Box = Table.Box
    if Box == nil or PawnLoc == nil then return false end

    local BoxLoc = nil
    if Box.K2_GetComponentLocation ~= nil then
        BoxLoc = Box:K2_GetComponentLocation()
    end
    if BoxLoc == nil then
        -- 拿不到组件世界坐标时，按「盒体居中在展台原点」近似（多数展台就是这么摆的）
        BoxLoc = UGCActorComponentUtility.GetActorLocation(Table)
    end
    if BoxLoc == nil then
        return false
    end

    local Extent = Box:GetScaledBoxExtent()
    if Extent == nil then
        return false
    end

    local DX = math.abs(PawnLoc.X - BoxLoc.X)
    local DY = math.abs(PawnLoc.Y - BoxLoc.Y)
    local DZ = math.abs(PawnLoc.Z - BoxLoc.Z)

    return DX <= Extent.X and DY <= Extent.Y and DZ <= Extent.Z
end

-- 服务端取已认领的基地，客户端按同步的归属查找。未分配或归属尚未同步时不允许摆放。
function YX_DisplayTableComponent:GetPlacementTerritory()
    local PC = self:GetOwner()
    if not UE.IsValid(PC) or not UE.IsValid(PC.YXTerritoryComponent) then return end
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    if not Key or Key <= 0 then return end
    local Territory
    if UGCGameSystem.IsServer() then
        Territory = PC.YXTerritoryComponent:GetMyTerritory()
    else
        Territory = PC.YXTerritoryComponent:FindTerritoryByOwnerKey(Key)
    end
    if UE.IsValid(Territory) and Territory:IsOwnedByKey(Key) then return Territory end
end

--- 本玩家脚下（Box 内）最近的展台，摆放时只选自己基地内的空展台。
--- 执行端：双端可用
---@return AActor|nil 站着的展台，没站在展台里返回 nil
function YX_DisplayTableComponent:FindNearbyDisplayTable(bForPlacement)
    local PC = self:GetOwner()
    local Pawn = PC and UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if Pawn == nil then
        return nil
    end

    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc == nil then
        return nil
    end

    local List
    if bForPlacement then
        local Territory = self:GetPlacementTerritory()
        if not Territory then return nil end
        List = Territory:GetConfiguredDisplayTables()
    else
        -- 从展台取回仍按原有交互范围查找。
        List = self:GetDisplayTableList()
    end

    local Nearest, NearestDist
    for _, Table in ipairs(List) do
        local bCandidate = UGCObjectUtility.IsObjectValid(Table) and self:IsPawnInsideBox(Table, PawnLoc)
        if bCandidate and (not bForPlacement or not self:GetDisplayedTreasure(Table)) then
            local Dist = 0
            local TableLoc = UGCActorComponentUtility.GetActorLocation(Table)
            if TableLoc ~= nil then
                local DX = TableLoc.X - PawnLoc.X
                local DY = TableLoc.Y - PawnLoc.Y
                local DZ = TableLoc.Z - PawnLoc.Z
                Dist = DX * DX + DY * DY + DZ * DZ
            end

            if Nearest == nil or Dist < NearestDist then
                Nearest, NearestDist = Table, Dist
            end
        end
    end

    return Nearest
end

return YX_DisplayTableComponent
