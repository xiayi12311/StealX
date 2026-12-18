---@class YX_TreasureComponent_C:ActorComponent
--Edit Below--
---@type YX_TreasureComponent_C
local YX_TreasureComponent = {}

-- 宝物蓝图类路径（改宝物蓝图位置时同步改这里）
YX_TreasureComponent.TreasureClassPath = 'Asset/Blueprint/YXBlueprint/Treasure/BP_Treasure_Base.BP_Treasure_Base_C'
YX_TreasureComponent.TreasureCacheInterval = 0.2

--- 取场景内全部宝物（带 0.2s 缓存：交互 UI 每 0.1s 查一次）
--- 执行端：双端可用
---@return table|nil 宝物列表
function YX_TreasureComponent:GetTreasureList()
    local Now = UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())
    if Now ~= nil and self.TreasureListCache ~= nil
        and (Now - (tonumber(self.TreasureListCacheTime) or -1000)) < (tonumber(self.TreasureCacheInterval) or 0.2) then
        return self.TreasureListCache
    end

    local Class = self.TreasureClass
    if not Class then
        Class = UGCObjectUtility.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.TreasureClassPath))
        self.TreasureClass = Class
    end
    if Class == nil then
        return nil
    end

    local List = UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), Class)
    self.TreasureListCache = List
    self.TreasureListCacheTime = Now
    return List
end

--- 本玩家正抱着的宝物
--- 执行端：双端可用
---@return AActor|nil 抱着的宝物，没有返回 nil
function YX_TreasureComponent:FindMyHeldTreasure()
    local PC = self:GetOwner()
    local MyKey = PC and UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    if MyKey == nil or MyKey <= 0 then
        return nil
    end

    local List = self:GetTreasureList()
    if List == nil then
        return nil
    end

    for _, Treasure in ipairs(List) do
        if UGCObjectUtility.IsObjectValid(Treasure) and Treasure:IsHeldByKey(MyKey) then
            return Treasure
        end
    end

    return nil
end


-- 有手持宝物时即便不能展示也不继续显示原始宝物交互。空手且无展品时交回原始宝物组件判断。
function YX_TreasureComponent:GetDisplayInteraction()
    local PC = self:GetOwner()
    local Displays = PC and PC.YX_DisplayTableComponent
    if not Displays then return nil end
    local Table = Displays:FindNearbyDisplayTable()
    local Current = Table and Displays:GetDisplayedTreasure(Table)
    if self:FindMyHeldTreasure() then
        if Table and not Current then return "Display" end
        return "None"
    end
    if Current then return "TakeFromTable" end
    return nil
end

-- 保留原始宝物和宝物操作共用的服务端冷却。
local function BeginAction(Component)
    if not UGCGameSystem.IsServer() then return nil end
    local PC = Component:GetOwner()
    if not PC or not PC.YX_DisplayTableComponent or not PC.YXOriginalTreasureComponent then return nil end
    if not PC.YXOriginalTreasureComponent:PassActionInterval() then return nil end
    return PC.YX_DisplayTableComponent
end

function YX_TreasureComponent:TryDisplayTreasure()
    if not UGCGameSystem.IsServer() then return end
    local Displays = BeginAction(self)
    if not Displays then return end
    local Treasure = self:FindMyHeldTreasure()
    if not Treasure then return end
    local Table = Displays:FindNearbyDisplayTable()
    if not Table or Displays:GetDisplayedTreasure(Table) then return end
    local Top = Displays:GetDisplayLocation(Table)
    if Treasure:PlaceOnTable(Table, Top) then
        ugcprint("[YX_TreasureComponent] 已把宝物摆到展台")
    end
end

function YX_TreasureComponent:TryTakeFromTable()
    if not UGCGameSystem.IsServer() then return end
    local Displays = BeginAction(self)
    if not Displays or self:FindMyHeldTreasure() then return end
    local Table = Displays:FindNearbyDisplayTable()
    local Treasure = Table and Displays:GetDisplayedTreasure(Table)
    if not Treasure then return end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self:GetOwner())
    if Pawn and Treasure:PickUpByPawn(Pawn, Table) then
        ugcprint("[YX_TreasureComponent] 已从展台拿起宝物")
    end
end

return YX_TreasureComponent
