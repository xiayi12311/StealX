---@class YX_TreasureComponent_C:ActorComponent
--Edit Below--
local YX_TreasureComponent = {}
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

-- 宝物蓝图类路径（改宝物蓝图位置时同步改这里）
YX_TreasureComponent.TreasureClassPath = 'Asset/Blueprint/YXBlueprint/Treasure/BP_Treasure_Base.BP_Treasure_Base_C'
-- 兼容需要全量快照的调用，常规交互直接查询手持索引。
--- 获取当前已注册的成品宝物快照。
--- 执行端：双端可用
---@return BP_Treasure_Base_C[] 有效成品实例列表
function YX_TreasureComponent:GetTreasureList()
    local State = UGCGameSystem.GetGameState()
    local List = {}
    if UE.IsValid(State) and State.FinishedTreasures then
        for Actor in pairs(State.FinishedTreasures) do
            if UE.IsValid(Actor) then List[#List + 1] = Actor end
        end
    end
    return List
end

-- 仅恢复展台上的成品。手持和展演中的成品已在 TreasureBag，重登不自动抱起。
--- 根据存档中的展台编号恢复当前领地的展品。
--- 执行端：仅服务端
---@param State UGCPlayerState_C 所属玩家状态
---@param Territory BP_Territory_Base_C 宝物所属领地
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

--- 依照存档生成成品并恢复收益、尺寸和外观。
--- 执行端：仅服务端
---@param State UGCPlayerState_C 所属玩家状态
---@param Item table 宝物数据条目
---@param Location FVector 目标世界坐标（厘米）
---@param bPublic boolean|nil 开棺掉落物在拾取前无归属
---@return BP_Treasure_Base_C|nil 新生成的实例，失败时为空
function YX_TreasureComponent:SpawnArchivedTreasure(State, Item, Location, bPublic)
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
    Actor.OwnerKey = bPublic and 0 or UGCGameSystem.GetPlayerKeyByPlayerState(State)
    Actor.CoinsPerSecond = GameData.TreasureIncome(Config, Item.Scale, Item.TraitMask, Item.MutationMask)
    Actor:SetTreasureScale(Item.Scale)
    Actor:SetTreasureAppearance(Item.TypeID, Item.Hidden, Item.TraitMask, Item.MutationMask, bPublic and Item.Burst or nil)
    if bPublic then
        Actor.DropSource, Actor.DropEntry = State, Item
        Actor.TreasureState = Actor.STATE_COFFIN_DROP
        Actor:RefreshPresentation()
        return Actor
    end
    Actor.ArchiveEntry = Item
    Actor.ArchiveState = State
    return Actor
end

--- 将一条存档记录恢复到指定展台。
--- 执行端：仅服务端
---@param State UGCPlayerState_C 所属玩家状态
---@param Item table 宝物数据条目
---@param Stand AActor 领地展台实例
---@param Top FVector 目标世界坐标（厘米）
---@return boolean 是否完成生成和摆放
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
--- 判断成品是否占用背包及是否正被本人持有。
--- 执行端：仅服务端
---@param Item table 宝物数据条目
---@param Key number 持有者的玩家标识
---@return boolean 是否可作为背包项操作
---@return boolean 是否为当前玩家手持的该件成品
function YX_TreasureComponent:GetBagItemStatus(Item, Key)
    if not UGCGameSystem.IsServer() then return false, false end
    if not GameData.OccupiesTreasureBagSlot(Item) then return false, false end
    if not UE.IsValid(Item.Actor) then return true, false end
    local bHeld = Item.Actor.ArchiveEntry == Item and Item.Actor:IsHeldByKey(Key)
    return bHeld, bHeld
end

--- 死亡时销毁本角色从背包抱出的临时成品。
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn_C 目标玩家角色
function YX_TreasureComponent:ReturnHeldOnDeath(Pawn)
    if not UGCGameSystem.IsServer() then return end
    local Actor = self:FindMyHeldTreasure()
    if UE.IsValid(Actor) and Actor.ArchiveEntry and Actor.CarryPawn == Pawn
        and Actor.ArchiveState == UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner()) then
        UGCActorComponentUtility.DestroyActor(Actor)
    end
end

-- 手持期间记录仍在背包，展台放置成功才写入 TableID。换抱成功前保留上一件。
--- 从背包抱出、换抱或收回成品。
--- 执行端：仅服务端
---@param State UGCPlayerState_C 所属玩家状态
---@param Item table 宝物数据条目
---@param bReturn boolean 是否收回手持宝物
---@return string|nil 拒绝操作时的提示，成功时无返回值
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
        return
    end
    if bHeld then return "宝物已在手中" end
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
end

--- 本玩家正抱着的宝物
--- 执行端：双端可用
---@return BP_Treasure_Base_C|nil 通过持有状态校验的成品
function YX_TreasureComponent:FindMyHeldTreasure()
    local PC = self:GetOwner()
    local MyKey = PC and UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    if MyKey == nil or MyKey <= 0 then
        return nil
    end

    local State = UGCGameSystem.GetGameState()
    if not UE.IsValid(State) or not State.HeldTreasures then return nil end
    local Held = State.HeldTreasures[MyKey]
    if not Held then return nil end
    -- 正常只有一件。换抱的同步窗口中优先返回最新的有效实例。
    for I = #Held, 1, -1 do
        local Treasure = Held[I]
        if UE.IsValid(Treasure) and Treasure:IsHeldByKey(MyKey) then return Treasure end
    end
    return nil
end


-- 有手持宝物时即便不能展示也不继续显示原始宝物交互。空手且无展品时交回原始宝物组件判断。
--- 判断交互按钮应显示摆放还是取回。
--- 执行端：仅客户端
---@return string|nil Display、TakeFromTable 或 None，无展台交互时返回 nil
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
--- 校验组件与宝物操作冷却。
--- 执行端：仅服务端
---@param Component YX_TreasureComponent_C 成品宝物交互组件
---@return YX_DisplayTableComponent_C|nil 可以处理本次操作的展台组件
local function BeginAction(Component)
    if not UGCGameSystem.IsServer() then return nil end
    local PC = Component:GetOwner()
    if not PC or not PC.YX_DisplayTableComponent or not PC.YXOriginalTreasureComponent then return nil end
    if not PC.YXOriginalTreasureComponent:PassActionInterval() then return nil end
    return PC.YX_DisplayTableComponent
end

--- 尝试将手持成品放上自己领地内的空展台。
--- 执行端：仅服务端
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

--- 尝试从脚下的展台抱起成品。
--- 执行端：仅服务端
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

-- 从收益最低的展台开始匹配，空台优先。同收益保留原展品，避免重置结算时间。
function YX_TreasureComponent:BuildDisplayPlan(State, Key, Pawn, Displays, Territory)
    if not UGCGameSystem.IsServer() then return end
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    if not Index then return nil, "宝物配置尚未就绪" end
    local Candidates, Targets, Slots, Occupied = {}, {}, {}, {}
    for Slot, Item in ipairs(State.TreasureBag) do
        Slots[Item] = Slot
        if Item.TableID > 0 then Occupied[Item.TableID] = true end
        local bAvailable, bHeld = self:GetBagItemStatus(Item, Key)
        local Config = Index.ByType[Item.TypeID]
        if Config and bAvailable and (not bHeld or (Item.Actor.ArchiveState == State and Item.Actor.CarryPawn == Pawn)) then
            local Income = GameData.TreasureIncome(Config, Item.Scale, Item.TraitMask, Item.MutationMask)
            if BigNumber.IsAtLeast(Income, "1") then
                Candidates[#Candidates + 1] = { Slot = Slot, Income = Income }
            end
        end
    end
    if #Candidates == 0 then return nil, "背包中没有可展示的宝物" end
    local Seen = {}
    for _, Stand in ipairs(Territory:GetConfiguredDisplayTables()) do
        if UE.IsValid(Stand) and Territory:HasDisplayTable(Stand) and not Stand.bTerritoryLocked then
            local ID = GameData.GetDisplayTableID(Stand)
            if ID <= 0 or Seen[ID] then return nil, "展台编号异常，无法一键展示" end
            Seen[ID] = true
            local Old = Displays:GetDisplayedTreasure(Stand)
            local OldSlot = Old and Slots[Old.ArchiveEntry]
            local bEmpty = not UE.IsValid(Stand.DisplayedTreasure) and not Occupied[ID]
            local bOwned = OldSlot ~= nil and Old.ArchiveState == State and Old:GetOwnerKey() == Key
                and Old.DisplayTable == Stand and Old.ArchiveEntry.Actor == Old and Old.ArchiveEntry.TableID == ID
            local Name = GameData.GetDisplayName(Stand)
            local Top = Displays:GetDisplayLocation(Stand)
            if (bEmpty or bOwned) and Top and Name and Name ~= "" then
                Targets[#Targets + 1] = {
                    Stand = Stand, ID = ID, Name = Name, Top = Top, Old = Old, OldSlot = OldSlot,
                    Income = Old and BigNumber.Normalize(Old.CoinsPerSecond) or "0",
                }
            end
        end
    end
    if #Targets == 0 then return nil, "暂无可用展台" end
    table.sort(Candidates, function(A, B)
        local Order = BigNumber.Compare(A.Income, B.Income)
        return Order > 0 or (Order == 0 and A.Slot < B.Slot)
    end)
    table.sort(Targets, function(A, B)
        if (A.Old == nil) ~= (B.Old == nil) then return A.Old == nil end
        local Order = BigNumber.Compare(A.Income, B.Income)
        return Order < 0 or (Order == 0 and A.ID < B.ID)
    end)
    local Plan = {}
    for I, Target in ipairs(Targets) do
        local Candidate = Candidates[I]
        if not Candidate or BigNumber.IsAtLeast(Target.Income, Candidate.Income) then break end
        Target.Slot = Candidate.Slot
        Plan[#Plan + 1] = Target
    end
    if #Plan == 0 then return nil, "当前展台收益已最高" end
    return Plan
end

function YX_TreasureComponent:DisplayBestTreasures(State, Key, Pawn)
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetOwner()
    local Displays = PC.YX_DisplayTableComponent
    local Territory = UE.IsValid(Displays) and Displays:GetPlacementTerritory()
    if not UE.IsValid(Territory) then return "请先获得领地" end
    local Plan, Reason = self:BuildDisplayPlan(State, Key, Pawn, Displays, Territory)
    if not Plan then return Reason end

    -- 先附着新实例，保留旧展品和手持物。任何一件失败都只需清理新实例。
    local bReady = true
    for _, Move in ipairs(Plan) do
        Move.Actor = self:SpawnArchivedTreasure(State, State.TreasureBag[Move.Slot], Move.Top)
        if not Move.Actor or not Move.Actor:AlignToDisplay(Move.Stand, Move.Top) then
            bReady = false
            break
        end
    end
    if not bReady or not State:SaveDisplayPlan(Plan) then
        for _, Move in ipairs(Plan) do
            if UE.IsValid(Move.Actor) then UGCActorComponentUtility.DestroyActor(Move.Actor) end
        end
        ugcprint("[YX_TreasureComponent] 一键展示失败 PlayerKey=" .. Key .. " 已完成附着=" .. tostring(bReady))
        return "展示失败，已保留原有展品"
    end
    for _, Move in ipairs(Plan) do
        if Move.Old then
            Move.Old:ReleaseDisplay()
            Move.Old.ArchiveEntry.Actor = nil
            UGCActorComponentUtility.DestroyActor(Move.Old)
        end
        local Item = State.TreasureBag[Move.Slot]
        if UE.IsValid(Item.Actor) then UGCActorComponentUtility.DestroyActor(Item.Actor) end
        Item.Actor = Move.Actor
        PC.YXOriginalTreasureComponent:TrackAppraisalActor(Move.Actor)
        Move.Actor:FinishDisplay(Move.Stand, Move.Name)
    end
    local Bar = State:GetQuickBar()
    if Bar then Bar:Publish(State) end
    return "已更新 " .. #Plan .. " 个展台", #Plan
end

return YX_TreasureComponent
