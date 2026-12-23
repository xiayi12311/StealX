---@class YX_TreasureComponent_C:ActorComponent
--Edit Below--
local YX_TreasureComponent = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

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

-- 仅恢复展台上的成品。手持和展演中的成品已在 TreasureBag，重登不自动抱起。
function YX_TreasureComponent:RestoreDisplayedTreasures(State, Territory)
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetOwner()
    local Displays = PC.YX_DisplayTableComponent
    if not UE.IsValid(Displays) then return end
    local Tables
    for _, Item in ipairs(State.TreasureBag) do
        if Item.TableID > 0 and not UE.IsValid(Item.Actor) then
            if not Tables then
                Tables = {}
                if Displays:GetPlacementTerritory() ~= Territory then return end
                for _, Stand in ipairs(Territory:GetConfiguredDisplayTables()) do
                    local ID = GameData.GetDisplayTableID(Stand)
                    if ID > 0 then
                        -- 只在当前基地内按编号恢复，同一基地重号时不猜测目标。
                        if Tables[ID] ~= nil and Tables[ID] ~= Stand then
                            Tables[ID] = false
                            ugcprint("[YX_TreasureComponent] 展台编号重复 TableID=" .. ID)
                        else
                            Tables[ID] = Stand
                        end
                    end
                end
            end
            local Stand = Tables[Item.TableID]
            if not Stand or Displays:GetDisplayedTreasure(Stand) then
                ugcprint("[YX_TreasureComponent] 展台不可用，成品留在背包 TableID=" .. Item.TableID)
                State:SaveTreasureDisplay(Item, 0)
            elseif not self:RestoreOneDisplay(State, Item, Stand, Displays:GetDisplayLocation(Stand)) then
                ugcprint("[YX_TreasureComponent] 展品恢复失败，保留存档 TableID=" .. Item.TableID)
            end
        end
    end
end

function YX_TreasureComponent:SpawnArchivedTreasure(State, Item, Location)
    if not UGCGameSystem.IsServer() then return nil end
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    local Config = Index and Index.ByType[Item.TypeID]
    if not Config or not Location then return nil end
    local Class = self.TreasureClass or UGCObjectUtility.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.TreasureClassPath))
    if not Class then return nil end
    self.TreasureClass = Class
    local Actor = UGCActorComponentUtility.SpawnActor(UGCGameSystem.GetGameState(), Class, Location,
        { Roll = 0, Pitch = 0, Yaw = 0 }, Vector.New(Item.Scale, Item.Scale, Item.Scale), nil)
    if not UE.IsValid(Actor) then return nil end
    Actor.OwnerKey = UGCGameSystem.GetPlayerKeyByPlayerState(State)
    Actor.CoinsPerSecond = GameData.TreasureIncome(Config, Item.Scale, Item.TraitMask, Item.MutationMask)
    Actor:SetTreasureScale(Item.Scale)
    Actor:SetTreasureAppearance(Item.TypeID, Item.Hidden, Item.TraitMask, Item.MutationMask)
    Actor.ArchiveEntry = Item
    Actor.ArchiveState = State
    return Actor
end

function YX_TreasureComponent:RestoreOneDisplay(State, Item, Stand, Top)
    if not UGCGameSystem.IsServer() then return false end
    local Actor = self:SpawnArchivedTreasure(State, Item, Top)
    if not Actor then return false end
    if not Actor:PlaceOnTable(Stand, Top, true) then
        UGCActorComponentUtility.DestroyActor(Actor)
        return false
    end
    Item.Actor = Actor
    self:GetOwner().YXOriginalTreasureComponent:TrackAppraisalActor(Actor)
    return true
end

-- 展台、展演以及其他玩家手中的场景实例均不能再从背包取出。
function YX_TreasureComponent:GetBagItemStatus(Item, Key)
    if not UGCGameSystem.IsServer() then return false, false end
    if not GameData.OccupiesTreasureBagSlot(Item) then return false, false end
    if not UE.IsValid(Item.Actor) then return true, false end
    local bHeld = Item.Actor.ArchiveEntry == Item and Item.Actor:IsHeldByKey(Key)
    return bHeld, bHeld
end

function YX_TreasureComponent:ReturnHeldOnDeath(Pawn)
    if not UGCGameSystem.IsServer() then return end
    self.TreasureListCache = nil
    local Actor = self:FindMyHeldTreasure()
    if UE.IsValid(Actor) and Actor.ArchiveEntry and Actor.CarryPawn == Pawn
        and Actor.ArchiveState == UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner()) then
        UGCActorComponentUtility.DestroyActor(Actor)
        self.TreasureListCache = nil
    end
end

-- 手持期间记录仍在背包，展台放置成功才写入 TableID。换抱成功前保留上一件。
function YX_TreasureComponent:CarryBagTreasure(State, Item, bReturn)
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetOwner()
    local Key = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    local Originals = PC.YXOriginalTreasureComponent
    if not UE.IsValid(Pawn) or not Pawn:IsAlive() or UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn) ~= Key then
        return "当前无法操作背包"
    end
    if UE.IsValid(Originals.ActiveShowcaseOriginalTreasure) then return "请先完成鉴定演出" end
    local bAvailable, bHeld = self:GetBagItemStatus(Item, Key)
    if not bAvailable then return "宝物状态已变化，请重新打开背包" end
    if bReturn then
        if not bHeld or Item.Actor.CarryPawn ~= Pawn then return "该宝物不在手中" end
        UGCActorComponentUtility.DestroyActor(Item.Actor)
        self.TreasureListCache = nil
        return
    end
    if bHeld then return "宝物已在手中" end
    self.TreasureListCache = nil
    local Held = self:FindMyHeldTreasure()
    if Originals:FindMyHeldOriginalTreasure() or (not Held and Pawn:NeedsCarryPose())
        or (Held and (Held.ArchiveState ~= State or Held.CarryPawn ~= Pawn)) then
        return "请先收回手中物品"
    end
    local Actor = self:SpawnArchivedTreasure(State, Item, UGCActorComponentUtility.GetActorLocation(Pawn))
    if not Actor then return "宝物生成失败" end
    if not Actor:PickUpByPawn(Pawn) then
        UGCActorComponentUtility.DestroyActor(Actor)
        return "抱起失败，宝物仍在背包"
    end
    Item.Actor = Actor
    Originals:TrackAppraisalActor(Actor)
    if Held then UGCActorComponentUtility.DestroyActor(Held) end
    self.TreasureListCache = nil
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
    if self:FindMyHeldTreasure() then
        return Displays:FindNearbyDisplayTable(true) and "Display" or "None"
    end
    local Table = Displays:FindNearbyDisplayTable()
    if Table and Displays:GetDisplayedTreasure(Table) then return "TakeFromTable" end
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
    local Table = Displays:FindNearbyDisplayTable(true)
    if not Table then return end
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
