---@class YX_DisplayTableComponent_C:ActorComponent
--Edit Below--
local YX_DisplayTableComponent = {}

function YX_DisplayTableComponent:GetDisplayTableList()
    local State = UGCGameSystem.GetGameState()
    return UE.IsValid(State) and State.DisplayStands or {}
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

-- 两种预摆展台都按世界轴判定。运行时移动或缩放后调用此方法更新。
function YX_DisplayTableComponent:RefreshDisplayBounds(Stand)
    Stand.DisplayBounds = nil
    local Box = Stand.Box
    if not UE.IsValid(Box) then return end
    local Center = Box.K2_GetComponentLocation and Box:K2_GetComponentLocation()
        or UGCActorComponentUtility.GetActorLocation(Stand)
    local Extent = Box:GetScaledBoxExtent()
    if not Center or not Extent then return end
    Stand.DisplayBounds = {
        MinX = Center.X - Extent.X, MaxX = Center.X + Extent.X,
        MinY = Center.Y - Extent.Y, MaxY = Center.Y + Extent.Y,
        MinZ = Center.Z - Extent.Z, MaxZ = Center.Z + Extent.Z,
    }
    return Stand.DisplayBounds
end

function YX_DisplayTableComponent:IsPawnInsideBox(Stand, PawnLoc)
    if not PawnLoc then return false end
    local Bounds = Stand.DisplayBounds or self:RefreshDisplayBounds(Stand)
    if not Bounds then return false end
    return PawnLoc.X >= Bounds.MinX and PawnLoc.X <= Bounds.MaxX
        and PawnLoc.Y >= Bounds.MinY and PawnLoc.Y <= Bounds.MaxY
        and PawnLoc.Z >= Bounds.MinZ and PawnLoc.Z <= Bounds.MaxZ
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
