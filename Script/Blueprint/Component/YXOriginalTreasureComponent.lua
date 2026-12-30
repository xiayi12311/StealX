---@class YXOriginalTreasureComponent_C:ActorComponent
--Edit Below--
local YXOriginalTreasureComponent = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")

-- 宝物鉴定系统组件（挂在 PlayerController 上）：负责拾取/放下/触发鉴定/完成鉴定/鉴定展演。
-- 鉴定展演（完成鉴定的相机演出）是纯客户端表现：点按钮 → 相机移到原始宝物的 +Y 前方看向原始宝物 →
-- 宝物出现后按钮切换成「收入背包」→ 点它把相机与视角归位。
-- 所有会改变原始宝物状态的逻辑只在服务端执行；交互按键/射线与 GM 指令均可驱动。
-- 鉴定规则：只能在「持有者自己的领地」范围内鉴定——玩家在自家领地内点交互按钮「鉴定」时触发。
-- 持有关系以原始宝物同步的 HolderKey 为准，客户端只复用同一时刻的交互查询。

-- 区域基类（类级查询：IsInLobby 按区域注册表判点，供「大厅内不放原始宝物」使用）
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local AreaBase = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")

-- 可调参数
YXOriginalTreasureComponent.PickRange = StealXConfig.OriginalTreasure.PickRange          -- 拾取距离（以玩家为圆心）

-- 同一玩家两次原始宝物操作的最小间隔（秒）：C2S 均可被客户端刷，服务端按此节流
local DefaultActionInterval = 0.2
YXOriginalTreasureComponent.ActionInterval = DefaultActionInterval

-- 原始宝物蓝图类路径（运行时用于查找场景中的原始宝物；改原始宝物蓝图位置时同步改这里）
YXOriginalTreasureComponent.OriginalTreasureClassPath = 'Asset/Blueprint/YXBlueprint/OriginalTreasure/BP_OriginalTreasure_Base.BP_OriginalTreasure_Base_C'

-- 最近可拾取原始宝物的白色描边（仅客户端）
YXOriginalTreasureComponent.OutlineThickness = 2                          -- 描边粗细
YXOriginalTreasureComponent.OutlineColor = { A = 1, B = 1, G = 1, R = 1 }   -- 白色
YXOriginalTreasureComponent.OutlineInterval = 0.2                         -- 检索最近原始宝物的间隔（秒）

--- 引擎回调：客户端初始化描边状态并启动「最近可拾取原始宝物」的描边刷新定时器
--- 执行端：双端可用（描边定时器仅在客户端创建）
function YXOriginalTreasureComponent:ReceiveBeginPlay()
    YXOriginalTreasureComponent.SuperClass.ReceiveBeginPlay(self)
    if not UGCGameSystem.IsServer() then
        self.OutlinedOriginalTreasure = nil   -- 当前已描边的原始宝物（仅客户端）
        -- 循环定时器：定期刷新“最近可拾取原始宝物”的描边（不使用 Tick）
        self.OutlineTimerHandle = UGCTimerUtility.CreateLuaTimer(self.OutlineInterval, function()
            if UE.IsValid(self) then self:UpdateNearestOriginalTreasureOutline() end
        end, true)
    end
end

--- 引擎回调：服务端释放持有的原始宝物，双端清理描边与定时器
--- 执行端：双端可用
function YXOriginalTreasureComponent:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        -- 玩家离开/掉线/PC 销毁时释放持有的原始宝物，避免原始宝物被“幽灵持有”而无人可拾
        self:InterruptShowcase()
        self:ReleaseHeldOriginalTreasureOnLeave()
        self:ClearAppraisalActors()
    elseif self:IsLocalPlayerComponent() then
        -- 连接关闭时最后一条解锁消息可能无法送达。
        local GameState = UGCGameSystem.GetGameState()
        local RPC = UE.IsValid(GameState) and GameState.YX_RPCComponent
        if RPC and UE.IsValid(RPC) and RPC.bShowcaseLocked then
            RPC:S2C_SetControlLock(false, "Showcase")
        end
    end
    self.PendingShowcaseOriginalTreasure = nil
    self.PendingShowcaseUntil = nil
    self.OriginalTreasureTargets = nil
    self:CleanupOutline()
    self:ClearOutline()
    YXOriginalTreasureComponent.SuperClass.ReceiveEndPlay(self)
end

--- 展演与是否手持有原始宝物无关，死亡和离开都要先收回镜头。
--- 执行端：仅服务端
function YXOriginalTreasureComponent:InterruptShowcase()
    if not UGCGameSystem.IsServer() then return end
    local OriginalTreasure = self.ActiveShowcaseOriginalTreasure
    self.ActiveShowcaseOriginalTreasure = nil
    if UE.IsValid(OriginalTreasure) then OriginalTreasure:FinishShowcase() end
end

--- 玩家离开时释放持有的原始宝物：角色仍可用则正常落地，已销毁则就地释放
--- 执行端：仅服务端
function YXOriginalTreasureComponent:ReleaseHeldOriginalTreasureOnLeave()
    if not UGCGameSystem.IsServer() then return end
    local OriginalTreasure = self:FindMyHeldOriginalTreasure()
    if OriginalTreasure == nil then
        return
    end

    if OriginalTreasure.BagSlot then
        OriginalTreasure:ReturnToBag()
        return
    end
    local Pawn = self:GetOwnerPawn()
    if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
        OriginalTreasure:DropByPawn(Pawn)     -- 角色仍可用：正常落地
    else
        OriginalTreasure:ReleaseInPlace()     -- 角色已销毁：就地释放
    end
    
    ugcprint("[YXOriginalTreasureComponent] 玩家离开，已释放持有的原始宝物")
end

--- 停止描边刷新定时器
--- 执行端：双端可用（定时器只在客户端创建，服务端调用为空操作）
function YXOriginalTreasureComponent:CleanupOutline()
    if not UGCGameSystem.IsServer() then self:SetFocusedCoffinDrop(nil) end
    if self.OutlineTimerHandle ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.OutlineTimerHandle)
        self.OutlineTimerHandle = nil
    end
end

-- ⭐ 玩家查询 ⭐
--- 取本组件所属的 PlayerController（即组件 Owner）
--- 执行端：双端可用
---@return UGCPlayerController_C|nil 所属玩家控制器
function YXOriginalTreasureComponent:GetOwnerController()
    return self:GetOwner()
end

--- 取本组件所属玩家的当前 Pawn
--- 执行端：双端可用
---@return UGCPlayerPawn_C|nil 所属角色
function YXOriginalTreasureComponent:GetOwnerPawn()
    local Controller = self:GetOwnerController()
    if Controller == nil then
        return nil
    end

    return UGCGameSystem.GetPlayerPawnByPlayerController(Controller)
end

--- 本组件所属玩家的 PlayerKey（服务器&客户端可用；无效返回 nil）
--- 同一个 PC 的 Key 不会变，因此把最近一次解析到的 Key 记下来：
--- 玩家离开时 Pawn / PlayerState 可能已先销毁、取不到 Key，靠这个兜底才能找回要释放的原始宝物
--- 执行端：双端可用
---@return number|nil 玩家标识
function YXOriginalTreasureComponent:GetOwnerPlayerKey()
    local Controller = self:GetOwnerController()
    if Controller ~= nil then
        local Key = UGCGameSystem.GetPlayerKeyByPlayerController(Controller)
        if Key ~= nil and Key >= 0 then
            self.CachedOwnerKey = Key
            return Key
        end
    end

    return tonumber(self.CachedOwnerKey)
end

-- ⭐ 持有关系（唯一真相在原始宝物上）⭐
--- 本玩家当前持有的原始宝物：直接按原始宝物同步过来的 HolderKey 反查，组件不再缓存“手上有没有原始宝物”
--- （缓存会和原始宝物状态各说各话，出现“卡在已持有”或“幽灵持有”）
--- 执行端：双端可用
---@return BP_OriginalTreasure_Base_C|nil 手持宝物
function YXOriginalTreasureComponent:FindMyHeldOriginalTreasure()
    if not UGCGameSystem.IsServer() then
        return self:GetOriginalTreasureTargets().Held
    end
    local MyKey = self:GetOwnerPlayerKey()
    if MyKey == nil then
        -- Owner PC 已失效（离开流程的极端情况）：退回用 Pawn 取 Key 再查
        local Pawn = self:GetOwnerPawn()
        if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
            MyKey = UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)
        end
    end

    if MyKey == nil or MyKey < 0 then
        return nil
    end

    return self:FindHeldOriginalTreasureByKey(MyKey)
end

-- 返回可掉落宝物、通行半径、模型顶端相对玩家中心的高度（厘米）。背包展示物不参与。
function YXOriginalTreasureComponent:GetHeldPassageSize(Pawn)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(Pawn) or Pawn ~= self:GetOwnerPawn() then return end
    local Item = self:FindMyHeldOriginalTreasure()
    if not UE.IsValid(Item) or Item:GetAttachParentActor() ~= Pawn or not Item:CanDropInWorld() then return end
    local Radius, Height = Item:GetPassageRadius()
    if Radius then return Item, Radius, Item.CarryOffsetZ+Height end
end

--- 查找被指定玩家持有的原始宝物
--- 执行端：双端可用
---@param PlayerKey number 目标玩家的 PlayerKey
---@return BP_OriginalTreasure_Base_C|nil 对应玩家手持的原始宝物
function YXOriginalTreasureComponent:FindHeldOriginalTreasureByKey(PlayerKey)
    if PlayerKey == nil then
        return nil
    end

    local OriginalTreasureList = self:GetOriginalTreasureList()
    if OriginalTreasureList == nil then
        return nil
    end

    for _, OriginalTreasure in ipairs(OriginalTreasureList) do
        if UGCObjectUtility.IsObjectValid(OriginalTreasure) and OriginalTreasure:IsHeldByKey(PlayerKey) then
            return OriginalTreasure
        end
    end

    return nil
end

-- ⭐ 节流（仅服务端）⭐
--- C2S 请求可被客户端刷包，服务端按 ActionInterval 限制同一玩家的操作频率
--- 执行端：仅服务端
---@param bReturn boolean|nil 是否为收回操作
---@return boolean 是否允许本次操作
function YXOriginalTreasureComponent:PassActionInterval(bReturn)
    if not UGCGameSystem.IsServer() then return false end
    local Now = UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())
    if Now == nil then
        return true
    end

    -- 刚抱起就点击收回也应生效，连续收回请求仍单独限频。
    local TimeField = bReturn and "LastBagReturnTime" or "LastActionTime"
    local Last = tonumber(self[TimeField])
    if Last ~= nil and Now - Last < (tonumber(self.ActionInterval) or DefaultActionInterval) then
        return false
    end

    self[TimeField] = Now
    return true
end

--- 原始宝物蓝图类（缓存一次，避免每次查询都 LoadClass）
--- 执行端：双端可用
---@return UClass|nil 原始宝物类
function YXOriginalTreasureComponent:GetOriginalTreasureClass(TypeID)
    if GameData.IsCoffin(TypeID) then return GameData.GetCoffinClass() end
    if self.OriginalTreasureClass ~= nil then
        return self.OriginalTreasureClass
    end

    self.OriginalTreasureClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.OriginalTreasureClassPath))
    if self.OriginalTreasureClass == nil then
        ugcprint("[YXOriginalTreasureComponent] 加载原始宝物类失败: " .. self.OriginalTreasureClassPath)
    end

    return self.OriginalTreasureClass
end

--- 只读本局已注册列表，生成和销毁直接更新，无需等待短缓存过期。
--- 执行端：双端可用
---@return table 已登记的原始宝物
function YXOriginalTreasureComponent:GetOriginalTreasureList()
    local State = UGCGameSystem.GetGameState()
    if UE.IsValid(State) then return State.OriginalTreasures end
end

--- 客户端同帧共享按钮、长按和描边结果。服务端每次操作重新判定，只计算所需类别的距离。
--- 执行端：双端可用
---@param Kind string|nil 需要查询的交互目标类别
---@return table 按用途分类的候选宝物
function YXOriginalTreasureComponent:GetOriginalTreasureTargets(Kind, RequestedDrop)
    local bServer = UGCGameSystem.IsServer()
    local State = UGCGameSystem.GetGameState()
    if not UE.IsValid(State) then return {} end
    local Pawn = self:GetOwnerPawn()
    local Serial = UE.IsValid(Pawn) and Pawn.HeldMutationSerial or 0
    local Now
    if not bServer then
        Kind = nil
        Now = UGCGameSystem.GetTimeSeconds(State)
        local Cached = self.OriginalTreasureTargets
        if Now and Cached and Cached.Time == Now and Cached.MutationSerial == Serial
            and Cached.Revision == State.TreasureRevision
            and (not Cached.Active or UE.IsValid(Cached.Active))
            and (not Cached.Held or UE.IsValid(Cached.Held))
            and (not Cached.Free or UE.IsValid(Cached.Free))
            and (not Cached.Drop or UE.IsValid(Cached.Drop))
            and (not Cached.Mutate or UE.IsValid(Cached.Mutate))
            and (not Cached.Hatched or UE.IsValid(Cached.Hatched))
            and (not Cached.Showcase or UE.IsValid(Cached.Showcase)) then
            return Cached
        end
    end

    local Targets = { Time = Now, MutationSerial = Serial, Revision = State.TreasureRevision }
    local MyKey = self:GetOwnerPlayerKey()
    if not MyKey and UE.IsValid(Pawn) then
        MyKey = UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)
    end
    local Origin = Pawn and UGCActorComponentUtility.GetActorLocation(Pawn)
    local bCheckMutation = (not Kind or Kind == "Mutate") and Serial > 0
    local Range = tonumber(self.PickRange) or StealXConfig.OriginalTreasure.PickRange
    local RangeSquared = Range * Range
    local Distances = {}
    if Origin and (not Kind or Kind == "Drop") then
        for Actor in pairs(State.CoffinDrops or {}) do
            local Pos = (not bServer or Actor == RequestedDrop) and UE.IsValid(Actor)
                and Actor:IsCoffinDrop() and UGCActorComponentUtility.GetActorLocation(Actor)
            if Pos then
                local X, Y, Z = Pos.X - Origin.X, Pos.Y - Origin.Y, Pos.Z - Origin.Z
                local Distance = X * X + Y * Y + Z * Z
                if Distance <= (Distances.Drop or RangeSquared) then
                    Targets.Drop, Distances.Drop = Actor, Distance
                end
            end
        end
    end
    if bServer and Kind == "Drop" then return Targets end
    local bCheckHeld = not Kind or Kind == "Free"
    for _, OriginalTreasure in ipairs(State.OriginalTreasures or {}) do
        if UGCObjectUtility.IsObjectValid(OriginalTreasure) then
            if bCheckHeld and not Targets.Held and MyKey and MyKey > 0 and OriginalTreasure:IsHeldByKey(MyKey) then
                Targets.Held = OriginalTreasure
            end

            local Category
            if (not Kind or Kind == "Free") and OriginalTreasure:IsFree() and not OriginalTreasure:IsOccupied() then
                Category = "Free"
            elseif MyKey and MyKey > 0 and tonumber(OriginalTreasure.IncubateOwnerKey) == MyKey then
                if OriginalTreasure.bShowcaseActive then Targets.Active = OriginalTreasure end
                if bCheckMutation and OriginalTreasure:CanReceiveMutation() then
                    Category = "Mutate"
                elseif (not Kind or Kind == "Hatched") and OriginalTreasure:IsHatched() then
                    Category = "Hatched"
                elseif (not Kind or Kind == "Showcase") and OriginalTreasure:IsShowcase() then
                    Category = "Showcase"
                end
            end

            if Category and Origin then
                local Loc = UGCActorComponentUtility.GetActorLocation(OriginalTreasure)
                if Loc then
                    local DX, DY, DZ = Loc.X - Origin.X, Loc.Y - Origin.Y, Loc.Z - Origin.Z
                    local Distance = DX * DX + DY * DY + DZ * DZ
                    if Distance <= (Distances[Category] or RangeSquared) then
                        Targets[Category] = OriginalTreasure
                        Distances[Category] = Distance
                    end
                end
            end
        end
    end
    if bServer then
        Targets.Pawn = Pawn
    else
        self.OriginalTreasureTargets = Targets
    end
    return Targets
end

--- 查找最近可抱起的原始宝物。
--- 执行端：双端可用
---@return BP_OriginalTreasure_Base_C|nil 空闲宝物
function YXOriginalTreasureComponent:FindNearestFreeOriginalTreasure()
    return self:GetOriginalTreasureTargets("Free").Free
end

--- 查找最近已鉴定的原始宝物。
--- 执行端：双端可用
---@return BP_OriginalTreasure_Base_C|nil 待完成鉴定的宝物
function YXOriginalTreasureComponent:FindNearestHatchedOriginalTreasure()
    return self:GetOriginalTreasureTargets("Hatched").Hatched
end

--- 查找最近可展演的原始宝物。
--- 执行端：双端可用
---@return BP_OriginalTreasure_Base_C|nil 展演目标
function YXOriginalTreasureComponent:FindNearestShowcaseOriginalTreasure()
    return self:GetOriginalTreasureTargets("Showcase").Showcase
end

--- 客户端。复用拾取范围内的最近目标，切换时先隐藏上一件的详情。
function YXOriginalTreasureComponent:SetFocusedCoffinDrop(Drop)
    if UGCGameSystem.IsServer() then return end
    if Drop and (not UE.IsValid(Drop) or Drop.DropFlight) then Drop = nil end
    local Previous = self.FocusedCoffinDrop
    if Previous == Drop then return end
    if UE.IsValid(Previous) then Previous:SetCoffinResultFocused(false) end
    self.FocusedCoffinDrop = Drop
    if Drop then Drop:SetCoffinResultFocused(true) end
end

-- ⭐ 描边（仅客户端）：给最近可拾取的原始宝物加白色描边，让玩家知道会拾哪一个 ⭐
--- 刷新「最近可拾取原始宝物」的白色描边：只对本地玩家生效，已持有原始宝物时清掉描边
--- 描边只对本地玩家生效（客户端上存在所有玩家的 PC 副本，非本地的不处理）
--- 执行端：仅客户端（主机上 DrawOutline 不生效，直接跳过）
function YXOriginalTreasureComponent:UpdateNearestOriginalTreasureOutline()
    -- 描边是纯客户端表现（DrawOutline 生效范围仅客户端）：主机上画不出来，跳过检索
    if UGCGameSystem.IsServer() then
        return
    end

    if not self:IsLocalPlayerComponent() then
        self:SetFocusedCoffinDrop(nil)
        return
    end

    local Targets = self:GetOriginalTreasureTargets()
    self:SetFocusedCoffinDrop(Targets.Drop)
    -- 已持有原始宝物时，不再给其他原始宝物加描边
    if Targets.Held then
        self:ClearOutline()
        return
    end

    local Nearest = Targets.Drop or Targets.Free
    local Pawn = self:GetOwnerPawn()
    if UE.IsValid(Pawn) and (Pawn.HeldMutationSerial or 0) > 0 then
        Nearest = Targets.Mutate
    end
    if Nearest == self.OutlinedOriginalTreasure then
        return
    end

    self:ClearOutline()
    self.OutlinedOriginalTreasure = Nearest
    if Nearest ~= nil then
        UGCGameSystem.DrawOutline(Nearest, true, self.OutlineThickness, self.OutlineColor)
    end
end

--- 本组件是否属于本机玩家（比较本地 PC 与本组件所属 PC）
--- 执行端：仅客户端
---@return boolean 组件是否属于本地玩家
function YXOriginalTreasureComponent:IsLocalPlayerComponent()
    if UGCGameSystem.IsServer() then return false end
    local LocalController = UGCGameSystem.GetLocalPlayerController()
    if LocalController == nil then
        return false
    end

    return self:GetOwnerController() == LocalController
end

--- 供本地交互 UI 查询。
--- 返回值："Display"（抱着宝物、站在展台里）/ "TakeFromTable"（站在有展品的展台里）/
---         "PutIn"（鉴定展演中、宝物已出现）/ "FinishHatch"（附近有本人待领取的原始宝物）
---         / "Incubate"（从背包抱出且位于自己领地）/ "Drop"（野外拾取且不在大厅）
---         / "Pick"（附近有可拾取原始宝物）/ "None"
--- 展演优先于展台交互。附近有待领取的原始宝物时，完成鉴定优先于放下。
--- 执行端：仅客户端
---@return string 当前交互状态
---@return BP_OriginalTreasure_Base_C|nil 变异目标
---@return number|nil 手持变异石序号
function YXOriginalTreasureComponent:GetInteractionState()
    if UGCGameSystem.IsServer() or not self:IsLocalPlayerComponent() then
        return "None"
    end

    -- 锁定镜头期间只允许结束当前展演，避免附近展台覆盖收入按钮。
    local Targets = self:GetOriginalTreasureTargets()
    if Targets.Active then
        -- 服务端已确认开始展演，后续以同步状态为准，中断后无需等待抑制窗口超时。
        self.PendingShowcaseOriginalTreasure = nil
        self.PendingShowcaseUntil = nil
        if Targets.Active:IsShowcase() then return "PutIn" end
        return "ShowcasePending"
    end
    if Targets.Showcase then return "PutIn" end
    if self:HasPendingShowcase() then return "ShowcasePending" end

    local PC = self:GetOwnerController()
    local Pawn = self:GetOwnerPawn()
    if UE.IsValid(Pawn) and (Pawn.HeldMutationSerial or 0) > 0 then
        if Targets.Mutate and UE.IsValid(PC) and not PC:IsTrapped() then return "Mutate", Targets.Mutate, Pawn.HeldMutationSerial end
        return "None"
    end
    if Targets.Drop then return "CollectDrop", Targets.Drop end
    local Treasures = PC and PC.YX_TreasureComponent
    local Interaction = Treasures and Treasures:GetDisplayInteraction()
    if Interaction then return Interaction end

    if Targets.Hatched then
        if Targets.Hatched.bIsCoffin then return "OpenCoffin", Targets.Hatched end
        return "FinishHatch"
    end

    if Targets.Held then
        if PC and (PC.HeldOriginalTreasureSlot or 0) > 0 then
            return self:IsLocalPlayerInOwnTerritory() and "Incubate" or "None"
        end
        -- 野外拾取的原始宝物必须先经大厅入包。
        return self:IsLocalPlayerInLobby() and "None" or "Drop"
    end

    if Targets.Free then
        return "Pick"
    end

    return "None"
end

--- 取消当前描边（对已描边的原始宝物关掉描边并清空记录）
--- 执行端：仅客户端
function YXOriginalTreasureComponent:ClearOutline()
    local OriginalTreasure = self.OutlinedOriginalTreasure
    self.OutlinedOriginalTreasure = nil
    if OriginalTreasure ~= nil and UGCObjectUtility.IsObjectValid(OriginalTreasure) then
        UGCGameSystem.DrawOutline(OriginalTreasure, false, self.OutlineThickness, self.OutlineColor)
    end
end

-- ⭐ 死亡掉落（仅服务端）：玩家死亡时，把携带中的原始宝物放在玩家死亡的位置 ⭐
--- 玩家死亡时把携带中的原始宝物放到死亡位置（早于角色被销毁，由 UGCPlayerPawn:ChangeState 调用）
--- 执行端：仅服务端
---@param DeathPawn UGCPlayerPawn 死亡的 Pawn（无效时原始宝物就地释放）
function YXOriginalTreasureComponent:DropOriginalTreasureOnDeath(DeathPawn)
    if not UGCGameSystem.IsServer() then
        return
    end

    self:InterruptShowcase()
    local PC = self:GetOwnerController()
    if UE.IsValid(PC) and UE.IsValid(PC.YX_TreasureComponent) then
        PC.YX_TreasureComponent:ReturnHeldOnDeath(DeathPawn)
    end
    local OriginalTreasure = self:FindMyHeldOriginalTreasure()
    if OriginalTreasure == nil then
        return
    end

    if OriginalTreasure.BagSlot then
        OriginalTreasure:ReturnToBag()
        return
    end
    if DeathPawn == nil or not UGCObjectUtility.IsObjectValid(DeathPawn) then
        -- 此时没有可用 Pawn 落脚，就地释放让原始宝物回到 Free（否则原始宝物会跟着尸体一起没掉）
        OriginalTreasure:ReleaseInPlace()
        ugcprint("[YXOriginalTreasureComponent] 掉落时 Pawn 无效，原始宝物已就地释放")
        return
    end
    -- 复用放下逻辑：按死亡位置落脚并回到 Free，任何玩家可再拾取
    OriginalTreasure:DropByPawn(DeathPawn)
    ugcprint("[YXOriginalTreasureComponent] 玩家死亡，原始宝物已掉落在死亡位置")
end

-- 成功返回 nil，失败返回供玩家查看的原因。
--- 处理背包原始宝物的取放与切换。
--- 执行端：仅服务端
---@param PC UGCPlayerController_C 所属玩家控制器
---@param Position number 宝物背包槽位序号
---@param Entry table 宝物数据条目
---@param bReturn boolean 是否收回手持宝物
---@return string|nil 操作失败时的提示
function YXOriginalTreasureComponent:CarryBagTreasure(PC, Position, Entry, bReturn)
    if not UGCGameSystem.IsServer() then return end
    local Pawn = self:GetOwnerPawn()
    if not UE.IsValid(Pawn) or not Pawn:IsAlive()
        or UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn) ~= self:GetOwnerPlayerKey() then
        return "当前无法操作背包"
    end
    local Held = self:FindMyHeldOriginalTreasure()
    if bReturn then
        if not Held or Held.BagSlot ~= Position or Held.BagController ~= PC or not Held:IsHeld() then
            return "该宝物不在手中"
        end
        Held:ReturnToBag()
        return
    end
    if UE.IsValid(self.ActiveShowcaseOriginalTreasure) then return "请先完成鉴定演出" end
    if Held and Held.BagSlot then
        if Held.BagController ~= PC or PC.HeldOriginalTreasureSlot ~= Held.BagSlot
            or not Held:IsHeld() or Held:GetAttachParentActor() ~= Pawn then
            return "手持状态已变化，请重试"
        end
        if Held.BagSlot == Position then return end
        if GameData.IsCoffin(Held.TypeID) ~= GameData.IsCoffin(Entry.TypeID) then
            Held:ReturnToBag()
            return self:CarryBagTreasure(PC, Position, Entry, false)
        end
        if not Held:InitOriginalTreasureType(Entry.TypeID, Entry.Scale, Entry.Hidden, Entry.TraitMask) then return "换抱失败，仍保留原物品" end
        Held.BagSlot = Position
        PC.HeldOriginalTreasureSlot = Position
        return
    end
    if Held or PC.HeldOriginalTreasureSlot > 0 or Pawn:NeedsCarryPose() then
        return "请先收回手中的宝物"
    end
    local Class = self:GetOriginalTreasureClass(Entry.TypeID)
    local Location = UGCActorComponentUtility.GetActorLocation(Pawn)
    if not Class or not Location then return "无法生成原始宝物" end
    local OriginalTreasure = UGCActorComponentUtility.SpawnActor(UGCGameSystem.GetGameState(), Class, Location,
        { Roll = 0, Pitch = 0, Yaw = 0 }, Vector.New(Entry.Scale, Entry.Scale, Entry.Scale), nil)
    if not UE.IsValid(OriginalTreasure) then return "无法生成原始宝物" end
    -- PickUpByPawn 会立即刷新移速，先标记背包来源，成功后再占用控制器的手持槽。
    OriginalTreasure.BagController = PC
    OriginalTreasure.BagSlot = Position
    if not OriginalTreasure:InitOriginalTreasureType(Entry.TypeID, Entry.Scale, Entry.Hidden, Entry.TraitMask) or not OriginalTreasure:PickUpByPawn(Pawn) then
        UGCActorComponentUtility.DestroyActor(OriginalTreasure)
        return "抱起失败，物品仍在背包中"
    end
    PC.HeldOriginalTreasureSlot = Position
end

-- ⭐ 拾取（仅服务端）：拾取附近最近的、未被持有的原始宝物 ⭐
--- 尝试抱起原始宝物。
--- 执行端：仅服务端
---@return boolean 是否成功抱起
function YXOriginalTreasureComponent:TryPickOriginalTreasure()
    if not UGCGameSystem.IsServer() then
        return false
    end
    -- 硬直期间的请求不消耗拾取间隔，结束后可立即重新操作。
    local Pawn = self:GetOwnerPawn()
    if not UE.IsValid(Pawn) or Pawn:IsActionRestricted() then return false end
    if not self:PassActionInterval() then
        ugcprint("[YXOriginalTreasureComponent] 操作过于频繁，忽略本次拾取")
        return false
    end
    local Targets = self:GetOriginalTreasureTargets("Free")
    if Targets.Held then
        ugcprint("[YXOriginalTreasureComponent] 已持有原始宝物，不能再次拾取")
        return false
    end

    if Targets.Pawn ~= Pawn then return false end
    local Nearest = Targets.Free
    if Nearest == nil then
        ugcprint("[YXOriginalTreasureComponent] 附近没有可拾取的原始宝物")
        return false
    end

    if Nearest:PickUpByPawn(Pawn) then
        -- 专服只对成功的野外拾取计次。同一次爬绳中捡回原物也要重新检查尺寸。
        self.WorldPickupSerial = (self.WorldPickupSerial or 0) + 1
        ugcprint("[YXOriginalTreasureComponent] 拾取原始宝物成功")
        return true
    end
    return false
end

--- 落点是否在本玩家自己的领地范围内
--- 执行端：仅服务端
---@param Location Vector 待判定的世界坐标
---@return boolean 落点是否位于自己的领地
function YXOriginalTreasureComponent:IsDropInMyTerritory(Location)
    local Controller = self:GetOwnerController()
    if Controller == nil or Controller.YXTerritoryComponent == nil then
        return false
    end
    return Controller.YXTerritoryComponent:IsPositionInMyTerritory(Location)
end

--- 本机玩家当前是否处于「自己的领地」范围内（交互按钮据此切换成“鉴定”）
--- 执行端：仅客户端（主机 Listen Server 同样适用）
---@return boolean 本地玩家是否在自己的领地
function YXOriginalTreasureComponent:IsLocalPlayerInOwnTerritory()
    -- 同样不能按 IsServer() 早退：主机玩家也需要在自家领地内看到「鉴定」按钮
    local Controller = self:GetOwnerController()
    if Controller == nil or Controller.YXTerritoryComponent == nil then
        return false
    end

    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return false
    end

    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc == nil then
        return false
    end

    return Controller.YXTerritoryComponent:IsPlayerInOwnTerritory(UGCGameSystem.GetLocalPlayerKey(), PawnLoc)
end

--- 本机玩家当前是否在「大厅区域」范围内（AreaID = 0 的区域盒）
--- 判定与区域系统同源（BP_Area_Base 的注册表 + 盒体判定），不另存一份坐标
--- 执行端：仅客户端（主机 Listen Server 同样适用）
---@return boolean 本地玩家是否位于大厅
function YXOriginalTreasureComponent:IsLocalPlayerInLobby()
    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return false
    end

    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc == nil then
        return false
    end

    -- 类级方法：IsInLobby 只读区域注册表，不依赖具体区域实例
    return AreaBase:IsInLobby(PawnLoc) == true
end

-- ⭐ 放下（仅服务端）：把当前携带的原始宝物放回地面（回到 Free，任何玩家可再拾取）⭐
--- 把当前携带的原始宝物放回地面（回到 Free，任何玩家可再拾取）
--- 在所属区域或更后方放下，由门卫按偷取顺序取回。
--- 执行端：仅服务端
---@return boolean 是否成功放下
function YXOriginalTreasureComponent:TryDropOriginalTreasure()
    if not UGCGameSystem.IsServer() then return false end
    if not self:PassActionInterval() then
        ugcprint("[YXOriginalTreasureComponent] 操作过于频繁，忽略本次放下")
        return false
    end
    return self:ForceDropOriginalTreasure(self:GetOwnerPawn(), nil, true)
end

-- 服务端命中直接调用，跳过玩家按键冷却。传入受击时的 Pawn 和位置，避免误用复活后的角色。
-- bSettleByArea 为真时掉落后按区域结算落点。
--- 从指定位置强制放下宝物。
---@param Pawn UGCPlayerPawn_C 目标玩家角色
---@param DropOrigin FVector|nil 指定的掉落起点（厘米）
---@param bSettleByArea boolean|nil 是否按落点所在区域处理宝物
---@return boolean 是否成功执行掉落
function YXOriginalTreasureComponent:ForceDropOriginalTreasure(Pawn, DropOrigin, bSettleByArea)
    if not UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(Pawn) or Pawn ~= self:GetOwnerPawn() then return false end
    local Origin = DropOrigin or UGCActorComponentUtility.GetActorLocation(Pawn)
    if not Origin then return false end
    local OriginalTreasure = self:FindMyHeldOriginalTreasure()
    if not UE.IsValid(OriginalTreasure) or OriginalTreasure:GetAttachParentActor() ~= Pawn then return false end
    -- 主动放下没有受击快照，仍按普通脚边落点处理。
    -- 返程绳逻辑关闭，保留旧代码。
    local RopeBottom
    -- if DropOrigin and UE.IsValid(Pawn.YXRopeClimbingComponent) then
    --     local Rope = Pawn.YXRopeClimbingComponent:GetCurrentRope()
    --     if UE.IsValid(Rope) then RopeBottom = Rope.SdfRopeBottom end
    -- end
    return OriginalTreasure:DropByPawn(Pawn, false, Origin, RopeBottom, bSettleByArea)
end

-- 与领地碰撞判定共用盒子中心和世界轴，换领地后按相对位置恢复。
--- 获取鉴定坐标原点。
--- 执行端：仅服务端
---@return FVector|nil 领地中心的世界坐标
---@return BP_Territory_Base_C|nil 所属领地
function YXOriginalTreasureComponent:GetAppraisalOrigin()
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetOwnerController()
    if not UE.IsValid(PC) or not UE.IsValid(PC.YXTerritoryComponent) then return end
    local Territory = PC.YXTerritoryComponent:GetMyTerritory()
    if not UE.IsValid(Territory) or not UE.IsValid(Territory.Box) then return end
    local Transform = UGCActorComponentUtility.GetSceneComponentWorldTransform(Territory.Box)
    if not Transform then return end
    local Center = UGCMathUtility.BreakTransform(Transform)
    return Center, Territory
end

--- 保存鉴定起始信息。
--- 执行端：仅服务端
---@param State UGCPlayerState_C 所属玩家状态
---@param Actor BP_OriginalTreasure_Base_C 原始宝物实例
---@param Ground FVector 目标世界坐标（厘米）
---@return boolean 是否保存成功
function YXOriginalTreasureComponent:SaveAppraisalStart(State, Actor, Ground)
    if not UGCGameSystem.IsServer() then return false end
    local Center, Territory = self:GetAppraisalOrigin()
    if not Center or not Territory:IsOwnedByKey(self:GetOwnerPlayerKey()) then return false end
    local Offset = Vector.New(Ground.X - Center.X, Ground.Y - Center.Y, Ground.Z - Center.Z)
    if not State:BeginTreasureAppraisal(Actor, Offset, Actor:CalcIncubateTime()) then return false end
    self:TrackAppraisalActor(Actor)
    return true
end

--- 登记正在鉴定的场景实例。
--- 执行端：仅服务端
---@param Actor BP_OriginalTreasure_Base_C 原始宝物实例
function YXOriginalTreasureComponent:TrackAppraisalActor(Actor)
    if not UGCGameSystem.IsServer() then return end
    self.AppraisalActors = self.AppraisalActors or {}
    self.AppraisalActors[Actor] = true
    Actor.AppraisalComponent = self
end

--- 清理已登记的鉴定实例。
--- 执行端：仅服务端
function YXOriginalTreasureComponent:ClearAppraisalActors()
    if not UGCGameSystem.IsServer() then return end
    local Actors = self.AppraisalActors
    self.AppraisalActors = nil
    for Actor in pairs(Actors or {}) do
        if UE.IsValid(Actor) and Actor.AppraisalComponent == self then
            local Entry = Actor.ArchiveEntry or Actor.AppraisalEntry
            if Entry and Entry.Actor == Actor then Entry.Actor = nil end
            UGCActorComponentUtility.DestroyActor(Actor)
        end
    end
end

-- 存档就绪、领地认领两条路径都可触发。先到的一方等待另一方，重复调用不再生成。
--- 从存档恢复鉴定中的宝物。
--- 执行端：仅服务端
---@param State UGCPlayerState_C 所属玩家状态
---@param bLayoutReady boolean 当前领地已切换到存档等级
function YXOriginalTreasureComponent:RestoreAppraisalArchive(State, bLayoutReady)
    if not UGCGameSystem.IsServer() then return end
    if not State.IncubatingTreasures or not State.TreasureBag then return end
    local Center, Territory = self:GetAppraisalOrigin()
    local PC = self:GetOwnerController()
    local Key = self:GetOwnerPlayerKey()
    if not Center or not Key or Key <= 0 or not Territory:IsOwnedByKey(Key)
        or UGCGameSystem.GetPlayerKeyByPlayerState(State) ~= Key then return end
    -- 重连若沿用 PlayerState，旧控制器的 EndPlay 可能晚于新控制器认领领地。
    local Previous = State.AppraisalComponent
    if UE.IsValid(Previous) and Previous ~= self then
        Previous:ClearAppraisalActors()
    end
    State.AppraisalComponent = self
    State:RefreshAppraisalNight()
    local Now = UGCTimeSystem.Now()
    for _, Item in ipairs(State.IncubatingTreasures) do
        if not UE.IsValid(Item.Actor) and Now and Now > 0 then
            local Pos = Vector.New(Center.X + Item.X, Center.Y + Item.Y, Center.Z + Item.Z)
            if not Territory:IsPointInside(Pos) then Pos = Vector.New(Center.X, Center.Y, Pos.Z) end
            local Class = self:GetOriginalTreasureClass(Item.TypeID)
            local Actor = Class and UGCActorComponentUtility.SpawnActor(UGCGameSystem.GetGameState(), Class, Pos,
                { Roll = 0, Pitch = 0, Yaw = 0 }, Vector.New(Item.Scale, Item.Scale, Item.Scale), nil)
            if UE.IsValid(Actor) and Actor:InitOriginalTreasureType(Item.TypeID, Item.Scale, Item.Hidden, Item.TraitMask) then
                Item.Actor = Actor
                Actor.AppraisalEntry = Item
                self:TrackAppraisalActor(Actor)
                Actor:StartIncubate(Key)
            else
                if UE.IsValid(Actor) then UGCActorComponentUtility.DestroyActor(Actor) end
                ugcprint("[YXOriginalTreasureComponent] 恢复鉴定失败 TypeID=" .. tostring(Item.TypeID))
            end
        end
    end
    -- 布局缺失时保留展品编号，避免按低级布局退包。
    if bLayoutReady and #Territory:GetConfiguredDisplayTables() > 0 and UE.IsValid(PC.YX_TreasureComponent) then
        PC.YX_TreasureComponent:RestoreDisplayedTreasures(State, Territory)
    end
end

-- ⭐ 在自家领地内鉴定（仅服务端，交互按钮「鉴定」触发）⭐
--- 把从背包抱出的原始宝物放到脚下并开始鉴定；落点必须在玩家自己的领地范围内，否则拒绝（原始宝物仍拿在手上）
--- 执行端：仅服务端（交互按钮「鉴定」触发）
---@return boolean 宝物是否已进入鉴定状态
function YXOriginalTreasureComponent:TryIncubateOriginalTreasureInTerritory()
    if not UGCGameSystem.IsServer() then
        return false
    end
    if not self:PassActionInterval() then
        ugcprint("[YXOriginalTreasureComponent] 操作过于频繁，忽略本次鉴定")
        return false
    end

    local OriginalTreasure = self:FindMyHeldOriginalTreasure()
    if OriginalTreasure == nil then
        ugcprint("[YXOriginalTreasureComponent] 当前没有携带原始宝物，无法鉴定")
        return false
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return false
    end

    -- 盒体判定只看水平足迹，用玩家位置与原始宝物的落点等价；不在自家领地内则不放、不鉴定
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if not self:IsDropInMyTerritory(PawnLoc) then
        ugcprint("[YXOriginalTreasureComponent] 鉴定被拒绝：不在自己的领地内")
        return false
    end

    -- 鉴定流程跳过落点结算：原始宝物要留在玩家脚下开始鉴定，不能被传回生成点
    if OriginalTreasure:DropByPawn(Pawn, true) == false then return false end
    local PlayerKey = self:GetOwnerPlayerKey()
    OriginalTreasure:StartIncubate(PlayerKey)
    return OriginalTreasure:IsIncubating()
end

-- ⭐ 触发鉴定（仅服务端，GM 驱测用）⭐
--- 把从背包抱出的原始宝物放到脚下并开始鉴定；此为 GM 测试手段，会绕过「必须在自家领地内」的限制
--- 执行端：仅服务端
---@return false|nil 放下失败时返回 false，其他路径无返回值
function YXOriginalTreasureComponent:TryIncubateOriginalTreasure()
    if not UGCGameSystem.IsServer() then
        return
    end
    if not self:PassActionInterval() then
        ugcprint("[YXOriginalTreasureComponent] 操作过于频繁，忽略本次触发鉴定")
        return
    end

    local OriginalTreasure = self:FindMyHeldOriginalTreasure()
    if OriginalTreasure == nil then
        ugcprint("[YXOriginalTreasureComponent] 当前没有携带原始宝物，无法触发鉴定")
        return
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return
    end

    -- 鉴定流程跳过落点结算（同上：GM 触发鉴定也不把原始宝物传回生成点）
    if OriginalTreasure:DropByPawn(Pawn, true) == false then return false end
    local PlayerKey = self:GetOwnerPlayerKey()
    OriginalTreasure:StartIncubate(PlayerKey)
end

-- ⭐ 完成鉴定（仅服务端，交互按钮「完成鉴定」触发）⭐
--- 为本玩家最近的已鉴定原始宝物启动宝物鉴定演出
--- 只有鉴定者能领：FindNearestHatchedOriginalTreasure 已按 IncubateOwnerKey 过滤过
--- 执行端：仅服务端
function YXOriginalTreasureComponent:TryFinishHatchOriginalTreasure()
    if not UGCGameSystem.IsServer() then
        return
    end
    if not self:PassActionInterval() then
        ugcprint("[YXOriginalTreasureComponent] 操作过于频繁，忽略本次完成鉴定")
        return
    end

    if UE.IsValid(self.ActiveShowcaseOriginalTreasure) then return end
    local OriginalTreasure = self:FindNearestHatchedOriginalTreasure()
    if OriginalTreasure == nil then
        ugcprint("[YXOriginalTreasureComponent] 附近没有本人可领取的原始宝物")
        return
    end

    if OriginalTreasure.bIsCoffin then
        ugcprint("[YXOriginalTreasureComponent] 拒绝通过普通鉴定接口开棺")
        return
    end
    if OriginalTreasure:CompleteAuthentication() then
        ugcprint("[YXOriginalTreasureComponent] 已启动宝物鉴定演出")
    end
end

-- ⭐ 鉴定展演（客户端只负责状态）：相机由服务端切到原始宝物上自带的 Camera，客户端不做任何相机操作 ⭐
-- 服务端流程：点完成鉴定 → SetUpSubViewTargetServer 切到原始宝物的相机 → 摇晃演出 → 宝物生成 + 原始宝物隐藏
--            → 点「收入背包」→ 视角切回角色 → 等切换结束才销毁原始宝物
-- 客户端只做两件事：
--   1) 点了「完成鉴定」后短时间把该按钮藏掉（原始宝物此时还是 Hatched，不藏会重复提示）
--   2) 原始宝物进入 Showcase 状态（宝物已出、原始宝物已隐藏）后显示「收入背包」

-- 「演出中」抑制窗口（秒）：点完完成鉴定后这么久内不再显示「完成鉴定」
local DefaultShowcaseSuppressTime = 5
YXOriginalTreasureComponent.ShowcaseSuppressTime = DefaultShowcaseSuppressTime

--- 启动鉴定结果演出。
--- 执行端：仅客户端
function YXOriginalTreasureComponent:StartHatchShowcase()
    if UGCGameSystem.IsServer() then return end
    local OriginalTreasure = self:FindNearestHatchedOriginalTreasure()
    if OriginalTreasure == nil then
        return
    end

    if OriginalTreasure.bIsCoffin then return end
    self.PendingShowcaseOriginalTreasure = OriginalTreasure
    local Now = tonumber(UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())) or 0
    self.PendingShowcaseUntil = Now + (tonumber(self.ShowcaseSuppressTime) or DefaultShowcaseSuppressTime)
end

--- 是否仍在「已点完成鉴定、宝物还没出」的抑制窗口内
--- 原始宝物变成展演状态 / 被销毁 / 超时都会自动解除
--- 执行端：仅客户端
---@return boolean 是否有待处理的鉴定演出
function YXOriginalTreasureComponent:HasPendingShowcase()
    local OriginalTreasure = self.PendingShowcaseOriginalTreasure
    if OriginalTreasure == nil then
        return false
    end

    if not UGCObjectUtility.IsObjectValid(OriginalTreasure) or not OriginalTreasure:IsHatched() then
        self.PendingShowcaseOriginalTreasure = nil
        self.PendingShowcaseUntil = nil
        return false
    end

    local Deadline = tonumber(self.PendingShowcaseUntil) or 0
    if Deadline > 0 then
        local Now = tonumber(UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())) or 0
        if Now > Deadline then
            self.PendingShowcaseOriginalTreasure = nil
            self.PendingShowcaseUntil = nil
            return false
        end
    end

    return true
end

--- 点「收入背包」：请求服务端把视角切回玩家，并在切回结束后销毁原始宝物
--- 执行端：仅客户端
function YXOriginalTreasureComponent:StopHatchShowcase()
    if UGCGameSystem.IsServer() then return end
    self.PendingShowcaseOriginalTreasure = nil
    self.PendingShowcaseUntil = nil

    local GameState = UGCGameSystem.GetGameState()
    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end

    GameState.YX_RPCComponent:SendToServerWithKey("C2S_EndHatchShowcase")
end

-- ⭐ 收入背包（仅服务端，交互按钮「收入背包」触发）⭐
--- 优先交付当前展演的宝物，异常中断后可就近重试。
--- 执行端：仅服务端
function YXOriginalTreasureComponent:TryEndHatchShowcase()
    if not UGCGameSystem.IsServer() then
        return
    end
    if not self:PassActionInterval() then
        ugcprint("[YXOriginalTreasureComponent] 操作过于频繁，忽略本次收入背包")
        return
    end

    local OriginalTreasure = self.ActiveShowcaseOriginalTreasure
    if UE.IsValid(OriginalTreasure) then
        -- 已锁定的展演只接受原主人的收尾请求，不改领附近另一件原始宝物。
        if tonumber(OriginalTreasure.IncubateOwnerKey) ~= self:GetOwnerPlayerKey() or not OriginalTreasure:IsShowcase() then
            ugcprint("[YXOriginalTreasureComponent] 拒绝收入背包，当前展演归属或状态不符")
            return
        end
        local Pawn = self:GetOwnerPawn()
        local Origin = UE.IsValid(Pawn) and UGCActorComponentUtility.GetActorLocation(Pawn)
        local Loc = UGCActorComponentUtility.GetActorLocation(OriginalTreasure)
        local Range = tonumber(self.PickRange) or StealXConfig.OriginalTreasure.PickRange
        if not Origin or not Loc or (Origin.X - Loc.X)^2 + (Origin.Y - Loc.Y)^2 + (Origin.Z - Loc.Z)^2 > Range * Range then
            self:InterruptShowcase()
            ugcprint("[YXOriginalTreasureComponent] 玩家已离开展演范围，恢复操作并保留宝物")
            return
        end
    else
        OriginalTreasure = self:FindNearestShowcaseOriginalTreasure()
    end
    if OriginalTreasure == nil then
        ugcprint("[YXOriginalTreasureComponent] 附近没有处于展演的原始宝物，无法收入背包")
        return
    end

    if OriginalTreasure:EndShowcase() then
        ugcprint("[YXOriginalTreasureComponent] 宝物交付成功")
    end
end

return YXOriginalTreasureComponent
