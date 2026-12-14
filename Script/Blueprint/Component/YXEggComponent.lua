---@class YXEggComponent_C:ActorComponent
--Edit Below--
-- 宠物蛋系统组件（挂在 PlayerController 上）：负责拾取/放下/触发孵化/完成鉴定/鉴定展演。
-- 鉴定展演（完成鉴定的相机演出）是纯客户端表现：点按钮 → 相机移到蛋的 +Y 前方看向蛋 →
-- 产物出现后按钮切换成「收入展馆」→ 点它把相机与视角归位。
-- 所有会改变蛋状态的逻辑只在服务端执行；交互按键/射线与 GM 指令均可驱动。
-- 孵化规则：只能在「持有者自己的领地」范围内孵化——玩家在自家领地内点交互按钮「孵化」时触发。
-- 持有关系不在本组件里缓存：唯一真相是蛋自己同步的 HolderKey，需要时按 Key 反查（FindMyHeldEgg）。
local YXEggComponent = {}

-- 区域基类（类级查询：IsInLobby 按区域注册表判点，供「大厅内不放蛋」使用）
local AreaBase = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")

-- 可调参数
YXEggComponent.PickRange = 300          -- 拾取距离（以玩家为圆心）

-- 蛋列表缓存有效期（秒）：交互 UI 与描边都会高频查询，合并成一次全场景检索
YXEggComponent.EggListCacheInterval = 0.2

-- 同一玩家两次蛋操作的最小间隔（秒）：C2S 均可被客户端刷，服务端按此节流
YXEggComponent.ActionInterval = 0.2

-- 蛋蓝图类路径（运行时用于查找场景中的蛋；改蛋蓝图位置时同步改这里）
YXEggComponent.EggClassPath = 'Asset/Blueprint/YXBlueprint/Egg/BP_Egg_Base.BP_Egg_Base_C'

-- 最近可拾取蛋的白色描边（仅客户端）
YXEggComponent.OutlineThickness = 3                          -- 描边粗细
YXEggComponent.OutlineColor = {A = 1, B = 1, G = 1, R = 1}   -- 白色
YXEggComponent.OutlineInterval = 0.2                         -- 检索最近蛋的间隔（秒）

--- 引擎回调：客户端初始化描边状态并启动「最近可拾取蛋」的描边刷新定时器
--- 执行端：双端可用（描边定时器仅在客户端创建）
function YXEggComponent:ReceiveBeginPlay()
    YXEggComponent.SuperClass.ReceiveBeginPlay(self)
    if not UGCGameSystem.IsServer() then
        self.OutlinedEgg = nil   -- 当前已描边的蛋（仅客户端）
        -- 循环定时器：定期刷新“最近可拾取蛋”的描边（不使用 Tick）
        self.OutlineTimerHandle = UGCTimerUtility.CreateLuaTimer(self.OutlineInterval, function()
            self:UpdateNearestEggOutline()
        end, true)
    end
end

--- 引擎回调：服务端释放持有的蛋，双端清理描边与定时器
--- 执行端：双端可用
function YXEggComponent:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        -- 玩家离开/掉线/PC 销毁时释放持有的蛋，避免蛋被“幽灵持有”而无人可拾
        self:ReleaseHeldEggOnLeave()
    end
    -- 展演的相机与移动锁都在服务端管，客户端这里只需丢掉抑制窗口的临时标记
    self.PendingShowcaseEgg = nil
    self.PendingShowcaseUntil = nil
    self:CleanupOutline()
    self:ClearOutline()
    YXEggComponent.SuperClass.ReceiveEndPlay(self)
end

--- 玩家离开时释放持有的蛋：角色仍可用则正常落地，已销毁则就地释放
--- 执行端：仅服务端
function YXEggComponent:ReleaseHeldEggOnLeave()
    local Egg = self:FindMyHeldEgg()
    if Egg == nil then
        return
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
        Egg:DropByPawn(Pawn)     -- 角色仍可用：正常落地
    else
        Egg:ReleaseInPlace()     -- 角色已销毁：就地释放
    end
    
    ugcprint("[YXEggComponent] 玩家离开，已释放持有的蛋")
end

--- 停止描边刷新定时器
--- 执行端：双端可用（定时器只在客户端创建，服务端调用为空操作）
function YXEggComponent:CleanupOutline()
    if self.OutlineTimerHandle ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.OutlineTimerHandle)
        self.OutlineTimerHandle = nil
    end
end

-- ⭐ 玩家查询 ⭐
--- 取本组件所属的 PlayerController（即组件 Owner）
--- 执行端：双端可用
---@return UGCPlayerController|nil Owner 不是 PC 时返回 nil
function YXEggComponent:GetOwnerController()
    return self:GetOwner()
end

--- 取本组件所属玩家的当前 Pawn
--- 执行端：双端可用
---@return UGCPlayerPawn|nil 取不到返回 nil
function YXEggComponent:GetOwnerPawn()
    local Controller = self:GetOwnerController()
    if Controller == nil then
        return nil
    end

    return UGCGameSystem.GetPlayerPawnByPlayerController(Controller)
end

--- 本组件所属玩家的 PlayerKey（服务器&客户端可用；无效返回 nil）
--- 同一个 PC 的 Key 不会变，因此把最近一次解析到的 Key 记下来：
--- 玩家离开时 Pawn / PlayerState 可能已先销毁、取不到 Key，靠这个兜底才能找回要释放的蛋
--- 执行端：双端可用
---@return number|nil PlayerKey，取不到返回 nil
function YXEggComponent:GetOwnerPlayerKey()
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

-- ⭐ 持有关系（唯一真相在蛋上）⭐
--- 本玩家当前持有的蛋：直接按蛋同步过来的 HolderKey 反查，组件不再缓存“手上有没有蛋”
--- （缓存会和蛋状态各说各话，出现“卡在已持有”或“幽灵持有”）
--- 执行端：双端可用
---@return BP_Egg_Base|nil 当前持有的蛋，没有返回 nil
function YXEggComponent:FindMyHeldEgg()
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

    return self:FindHeldEggByKey(MyKey)
end

--- 查找被指定玩家持有的蛋
--- 执行端：双端可用
---@param PlayerKey number 目标玩家的 PlayerKey
---@return BP_Egg_Base|nil 该玩家持有的蛋，没有返回 nil
function YXEggComponent:FindHeldEggByKey(PlayerKey)
    if PlayerKey == nil then
        return nil
    end

    local EggList = self:GetEggList()
    if EggList == nil then
        return nil
    end

    for _, Egg in ipairs(EggList) do
        if UGCObjectUtility.IsObjectValid(Egg) and Egg:IsHeldByKey(PlayerKey) then
            return Egg
        end
    end

    return nil
end

-- ⭐ 节流（仅服务端）⭐
--- C2S 请求可被客户端刷包，服务端按 ActionInterval 限制同一玩家的操作频率
--- 执行端：仅服务端
---@return boolean 通过节流（可以执行）为 true
function YXEggComponent:PassActionInterval()
    local Now = UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())
    if Now == nil then
        return true
    end

    local Last = tonumber(self.LastActionTime)
    if Last ~= nil and Now - Last < (tonumber(self.ActionInterval) or 0.2) then
        return false
    end

    self.LastActionTime = Now
    return true
end

--- 蛋蓝图类（缓存一次，避免每次查询都 LoadClass）
--- 执行端：双端可用
---@return UClass|nil 加载失败返回 nil
function YXEggComponent:GetEggClass()
    if self.EggClass ~= nil then
        return self.EggClass
    end

    self.EggClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.EggClassPath))
    if self.EggClass == nil then
        ugcprint("[YXEggComponent] 加载蛋类失败: " .. self.EggClassPath)
    end

    return self.EggClass
end

--- 直接向场景查询所有蛋 Actor（不再依赖蛋主动注册到 GameState）
--- 带短缓存：交互 UI(0.1s) 与描边(0.2s) 高频调用，合并成一次全场景检索
--- 执行端：双端可用
---@return table|nil 蛋 Actor 列表，类加载失败返回 nil
function YXEggComponent:GetEggList()
    local Now = UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())
    if Now ~= nil and self.EggListCache ~= nil
        and (Now - (tonumber(self.EggListCacheTime) or -1000)) < (tonumber(self.EggListCacheInterval) or 0.2) then
        return self.EggListCache
    end

    local EggClass = self:GetEggClass()
    if EggClass == nil then
        return nil
    end

    local EggList = UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), EggClass)
    self.EggListCache = EggList
    self.EggListCacheTime = Now
    return EggList
end

--- 查找距玩家最近、且可拾取（Free）的蛋；服务端拾取与客户端描边共用同一判定
--- 执行端：双端可用
---@return BP_Egg_Base|nil 最近的空闲蛋，范围内没有返回 nil
function YXEggComponent:FindNearestFreeEgg()
    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return nil
    end

    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc == nil then
        return nil
    end

    local EggList = self:GetEggList()
    if EggList == nil then
        return nil
    end

    local Nearest, NearestDist = nil, tonumber(self.PickRange) or 300
    for _, Egg in ipairs(EggList) do
        if UGCObjectUtility.IsObjectValid(Egg) and Egg:IsFree() and not Egg:IsOccupied() then
            local EggLoc = UGCActorComponentUtility.GetActorLocation(Egg)
            if EggLoc then
                local DX = EggLoc.X - PawnLoc.X
                local DY = EggLoc.Y - PawnLoc.Y
                local DZ = EggLoc.Z - PawnLoc.Z
                local Dist = math.sqrt(DX * DX + DY * DY + DZ * DZ)
                if Dist <= NearestDist then
                    Nearest, NearestDist = Egg, Dist
                end
            end
        end
    end
    return Nearest
end

--- 查找距本玩家最近、且孵化主人就是本玩家的「孵化完成」蛋（等待点「完成鉴定」领取）
--- 只有孵化主人能完成鉴定，所以这里按蛋同步过来的 IncubateOwnerKey 过滤：
--- 别人孵化完成的蛋不会让本玩家出现这个按钮
--- 执行端：双端可用（客户端据此显示按钮，服务端据此校验领取者）
---@return BP_Egg_Base|nil 最近的已完成蛋，范围内没有返回 nil
function YXEggComponent:FindNearestHatchedEgg()
    local MyKey = self:GetOwnerPlayerKey()
    if MyKey == nil or MyKey <= 0 then
        return nil
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return nil
    end

    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc == nil then
        return nil
    end

    local EggList = self:GetEggList()
    if EggList == nil then
        return nil
    end

    local Nearest, NearestDist = nil, tonumber(self.PickRange) or 300
    for _, Egg in ipairs(EggList) do
        if UGCObjectUtility.IsObjectValid(Egg) and Egg:IsHatched()
            and (tonumber(Egg.IncubateOwnerKey) or 0) == MyKey then
            local EggLoc = UGCActorComponentUtility.GetActorLocation(Egg)
            if EggLoc then
                local DX = EggLoc.X - PawnLoc.X
                local DY = EggLoc.Y - PawnLoc.Y
                local DZ = EggLoc.Z - PawnLoc.Z
                local Dist = math.sqrt(DX * DX + DY * DY + DZ * DZ)
                if Dist <= NearestDist then
                    Nearest, NearestDist = Egg, Dist
                end
            end
        end
    end
    return Nearest
end

-- ⭐ 描边（仅客户端）：给最近可拾取的蛋加白色描边，让玩家知道会拾哪一个 ⭐
--- 刷新「最近可拾取蛋」的白色描边：只对本地玩家生效，已持有蛋时清掉描边
--- 描边只对本地玩家生效（客户端上存在所有玩家的 PC 副本，非本地的不处理）
--- 执行端：仅客户端（主机上 DrawOutline 不生效，直接跳过）
function YXEggComponent:UpdateNearestEggOutline()
    -- 描边是纯客户端表现（DrawOutline 生效范围仅客户端）：主机上画不出来，跳过检索
    if UGCGameSystem.IsServer() then
        return
    end

    if not self:IsLocalPlayerComponent() then
        return
    end

    -- 已持有蛋时，不再给其他蛋加描边
    if self:IsLocalPlayerHoldingEgg() then
        self:ClearOutline()
        return
    end

    local Nearest = self:FindNearestFreeEgg()
    if Nearest == self.OutlinedEgg then
        return
    end

    self:ClearOutline()
    self.OutlinedEgg = Nearest
    if Nearest ~= nil then
        UGCGameSystem.DrawOutline(Nearest, true, self.OutlineThickness, self.OutlineColor)
    end
end

--- 本组件是否属于本机玩家（比较本地 PC 与本组件所属 PC）
--- 执行端：仅客户端
---@return boolean 属于本机玩家为 true
function YXEggComponent:IsLocalPlayerComponent()
    local LocalController = UGCGameSystem.GetLocalPlayerController()
    if LocalController == nil then
        return false
    end

    return self:GetOwnerController() == LocalController
end

--- 本地玩家当前是否已持有蛋（依据蛋同步过来的 HolderKey 判定）
--- 执行端：仅客户端
---@return boolean 已持有为 true
function YXEggComponent:IsLocalPlayerHoldingEgg()
    local MyKey = UGCGameSystem.GetLocalPlayerKey()
    if MyKey == nil then
        return false
    end

    return self:FindHeldEggByKey(MyKey) ~= nil
end

--- 供交互 UI 查询（本机玩家组件的，主机也适用）的交互状态
--- 返回值："Display"（抱着产物、站在展台里）/ "TakeFromTable"（站在有展品的展台里）/
---         "PutIn"（鉴定展演中、产物已出现）/ "FinishHatch"（附近有自己的孵化完成蛋，等待完成鉴定）
---         / "Incubate"（已持有蛋且在自己领地内）
---         / "Drop"（已持有蛋、且不在大厅与自家领地内）
---         / "None"（已持有蛋但身处大厅 → 大厅内不放蛋，按钮整体不显示）
---         / "Pick"（附近有可拾取蛋）/ "None"
--- 完成鉴定排在最前：手里正拿着别的蛋、身旁又有自己孵化完成的蛋时，优先提示去完成鉴定
--- 执行端：仅客户端（主机 Listen Server 同样适用）
---@return string 交互状态枚举
function YXEggComponent:GetInteractionState()
    -- 不能按 IsServer() 早退：主机（Listen Server）既是服务端又是本机玩家，
    -- 早退会让主机玩家永远拿不到状态、交互按钮不显示。只按「是否本机玩家组件」判断即可。
    if not self:IsLocalPlayerComponent() then
        return "None"
    end

    -- 抱着产物：站在展台里就显示「展示」，否则什么都不显示（产物不能随手放下）
    local HeldTreasure = self:FindMyHeldTreasure()
    if HeldTreasure ~= nil then
        local Table = self:FindNearbyDisplayTable()
        if Table ~= nil and self:FindDisplayedTreasureOfTable(Table) == nil then
            return "Display"
        end
        return "None"
    end

    -- 空手站在有展品的展台里 → 可以拿起
    local TableUnderFeet = self:FindNearbyDisplayTable()
    if TableUnderFeet ~= nil and self:FindDisplayedTreasureOfTable(TableUnderFeet) ~= nil then
        return "TakeFromTable"
    end

    -- 鉴定展演：产物已生成、蛋已隐藏，等玩家收进展馆 → 只显示「收入展馆」
    if self:FindNearestShowcaseEgg() ~= nil then
        return "PutIn"
    end

    -- 刚点过完成鉴定、产物还没出 → 把「完成鉴定」藏掉，避免重复点
    if self:HasPendingShowcase() then
        return "None"
    end

    if self:FindNearestHatchedEgg() ~= nil then
        return "FinishHatch"
    end

    if self:IsLocalPlayerHoldingEgg() then
        if self:IsLocalPlayerInOwnTerritory() then
            return "Incubate"
        end
        -- 大厅内不放蛋：手上有蛋进了大厅，整个交互按钮都不显示（野外区域照旧显示「放下」）
        if self:IsLocalPlayerInLobby() then
            return "None"
        end
        return "Drop"
    end

    if self:FindNearestFreeEgg() ~= nil then
        return "Pick"
    end

    return "None"
end

--- 取消当前描边（对已描边的蛋关掉描边并清空记录）
--- 执行端：仅客户端
function YXEggComponent:ClearOutline()
    local Egg = self.OutlinedEgg
    self.OutlinedEgg = nil
    if Egg ~= nil and UGCObjectUtility.IsObjectValid(Egg) then
        UGCGameSystem.DrawOutline(Egg, false, self.OutlineThickness, self.OutlineColor)
    end
end

-- ⭐ 死亡掉落（仅服务端）：玩家死亡时，把携带中的蛋放在玩家死亡的位置 ⭐
--- 玩家死亡时把携带中的蛋放到死亡位置（早于角色被销毁，由 UGCPlayerPawn:ChangeState 调用）
--- 执行端：仅服务端
---@param DeathPawn UGCPlayerPawn 死亡的 Pawn（无效时蛋就地释放）
function YXEggComponent:DropEggOnDeath(DeathPawn)
    if not UGCGameSystem.IsServer() then
        return
    end

    local Egg = self:FindMyHeldEgg()
    if Egg == nil then
        return
    end

    if DeathPawn == nil or not UGCObjectUtility.IsObjectValid(DeathPawn) then
        -- 此时没有可用 Pawn 落脚，就地释放让蛋回到 Free（否则蛋会跟着尸体一起没掉）
        Egg:ReleaseInPlace()
        ugcprint("[YXEggComponent] 掉落时 Pawn 无效，蛋已就地释放")
        return
    end
    -- 复用放下逻辑：按死亡位置落脚并回到 Free，任何玩家可再拾取
    Egg:DropByPawn(DeathPawn)
    ugcprint("[YXEggComponent] 玩家死亡，蛋已掉落在死亡位置")
end

-- ⭐ 拾取（仅服务端）：拾取附近最近的、未被持有的蛋 ⭐
--- 拾取附近最近的、未被持有的蛋（服务端入口，交互按钮「拾取」触发）
--- 执行端：仅服务端
function YXEggComponent:TryPickEgg()
    if not UGCGameSystem.IsServer() then
        return false
    end
    if not self:PassActionInterval() then
        ugcprint("[YXEggComponent] 操作过于频繁，忽略本次拾取")
        return false
    end
    if self:FindMyHeldEgg() ~= nil then
        ugcprint("[YXEggComponent] 已持有蛋，不能再次拾取")
        return false
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return false
    end

    local Nearest = self:FindNearestFreeEgg()
    if Nearest == nil then
        ugcprint("[YXEggComponent] 附近没有可拾取的蛋")
        return false
    end

    if Nearest:PickUpByPawn(Pawn) then
        ugcprint("[YXEggComponent] 拾取蛋成功")
        return true
    end
    return false
end

--- 落点是否在本玩家自己的领地范围内
--- 执行端：仅服务端
---@param Location Vector 待判定的世界坐标
---@return boolean 在自家领地内为 true
function YXEggComponent:IsDropInMyTerritory(Location)
    local Controller = self:GetOwnerController()
    if Controller == nil or Controller.YXTerritoryComponent == nil then
        return false
    end
    return Controller.YXTerritoryComponent:IsPositionInMyTerritory(Location)
end

--- 本机玩家当前是否处于「自己的领地」范围内（交互按钮据此切换成“孵化”）
--- 执行端：仅客户端（主机 Listen Server 同样适用）
---@return boolean 在自家领地内为 true
function YXEggComponent:IsLocalPlayerInOwnTerritory()
    -- 同样不能按 IsServer() 早退：主机玩家也需要在自家领地内看到「孵化」按钮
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
---@return boolean 在大厅内为 true
function YXEggComponent:IsLocalPlayerInLobby()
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

-- ⭐ 放下（仅服务端）：把当前携带的蛋放回地面（回到 Free，任何玩家可再拾取）⭐
--- 把当前携带的蛋放回地面（回到 Free，任何玩家可再拾取）
--- 执行端：仅服务端
function YXEggComponent:TryDropEgg()
    if not UGCGameSystem.IsServer() then
        return
    end
    if not self:PassActionInterval() then
        ugcprint("[YXEggComponent] 操作过于频繁，忽略本次放下")
        return
    end

    local Egg = self:FindMyHeldEgg()
    if Egg == nil then
        ugcprint("[YXEggComponent] 当前没有携带蛋")
        return
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return
    end

    Egg:DropByPawn(Pawn)
end

-- ⭐ 在自家领地内孵化（仅服务端，交互按钮「孵化」触发）⭐
--- 把当前携带的蛋放到脚下并开始孵化；落点必须在玩家自己的领地范围内，否则拒绝（蛋仍拿在手上）
--- 执行端：仅服务端（交互按钮「孵化」触发）
function YXEggComponent:TryIncubateEggInTerritory()
    if not UGCGameSystem.IsServer() then
        return false
    end
    if not self:PassActionInterval() then
        ugcprint("[YXEggComponent] 操作过于频繁，忽略本次孵化")
        return false
    end

    local Egg = self:FindMyHeldEgg()
    if Egg == nil then
        ugcprint("[YXEggComponent] 当前没有携带蛋，无法孵化")
        return false
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return false
    end

    -- 盒体判定只看水平足迹，用玩家位置与蛋的落点等价；不在自家领地内则不放、不孵化
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if not self:IsDropInMyTerritory(PawnLoc) then
        ugcprint("[YXEggComponent] 孵化被拒绝：不在自己的领地内")
        return false
    end

    -- 孵化流程跳过落点结算：蛋要留在玩家脚下开始孵化，不能被传回生成点
    Egg:DropByPawn(Pawn, true)
    local PlayerKey = self:GetOwnerPlayerKey()
    Egg:StartIncubate(PlayerKey)
    return Egg:IsIncubating()
end

-- ⭐ 触发孵化（仅服务端，GM 驱测用）⭐
--- 把当前携带的蛋放到脚下并开始孵化；此为 GM 测试手段，会绕过「必须在自家领地内」的限制
--- 执行端：仅服务端
function YXEggComponent:TryIncubateEgg()
    if not UGCGameSystem.IsServer() then
        return
    end
    if not self:PassActionInterval() then
        ugcprint("[YXEggComponent] 操作过于频繁，忽略本次触发孵化")
        return
    end

    local Egg = self:FindMyHeldEgg()
    if Egg == nil then
        ugcprint("[YXEggComponent] 当前没有携带蛋，无法触发孵化")
        return
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return
    end

    -- 孵化流程跳过落点结算（同上：GM 触发孵化也不把蛋传回生成点）
    Egg:DropByPawn(Pawn, true)
    local PlayerKey = self:GetOwnerPlayerKey()
    Egg:StartIncubate(PlayerKey)
end

-- ⭐ 完成鉴定（仅服务端，交互按钮「完成鉴定」触发）⭐
--- 把本玩家最近的「孵化完成」蛋兑现成宠物并销毁蛋
--- 只有孵化主人能领：FindNearestHatchedEgg 已按 IncubateOwnerKey 过滤过
--- 执行端：仅服务端
function YXEggComponent:TryFinishHatchEgg()
    if not UGCGameSystem.IsServer() then
        return
    end
    if not self:PassActionInterval() then
        ugcprint("[YXEggComponent] 操作过于频繁，忽略本次完成鉴定")
        return
    end

    local Egg = self:FindNearestHatchedEgg()
    if Egg == nil then
        ugcprint("[YXEggComponent] 附近没有自己孵化完成的蛋，无法完成鉴定")
        return
    end

    if Egg:HatchOut() then
        ugcprint("[YXEggComponent] 完成鉴定，宠物已生成")
    end
end

-- ⭐ 鉴定展演（客户端只负责状态）：相机由服务端切到蛋上自带的 Camera，客户端不做任何相机操作 ⭐
-- 服务端流程：点完成鉴定 → SetUpSubViewTargetServer 切到蛋的相机 → 摇晃演出 → 产物生成 + 蛋隐藏
--            → 点「收入展馆」→ 视角切回角色 → 等切换结束才销毁蛋
-- 客户端只做两件事：
--   1) 点了「完成鉴定」后短时间把该按钮藏掉（蛋此时还是 Hatched，不藏会重复提示）
--   2) 蛋进入 Showcase 状态（产物已出、蛋已隐藏）后显示「收入展馆」

-- 「演出中」抑制窗口（秒）：点完完成鉴定后这么久内不再显示「完成鉴定」
YXEggComponent.ShowcaseSuppressTime = 5

--- 查找距本玩家最近、且处于展演状态的蛋（产物已生成、蛋已隐藏，等收进展馆）
--- 只有孵化主人能收，所以按 IncubateOwnerKey 过滤
--- 执行端：双端可用
---@return BP_Egg_Base|nil 最近的展演蛋，范围内没有返回 nil
function YXEggComponent:FindNearestShowcaseEgg()
    local MyKey = self:GetOwnerPlayerKey()
    if MyKey == nil or MyKey <= 0 then
        return nil
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return nil
    end

    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc == nil then
        return nil
    end

    local EggList = self:GetEggList()
    if EggList == nil then
        return nil
    end

    local Nearest, NearestDist = nil, tonumber(self.PickRange) or 300
    for _, Egg in ipairs(EggList) do
        if UGCObjectUtility.IsObjectValid(Egg) and Egg:IsShowcase()
            and (tonumber(Egg.IncubateOwnerKey) or 0) == MyKey then
            local EggLoc = UGCActorComponentUtility.GetActorLocation(Egg)
            if EggLoc then
                local DX = EggLoc.X - PawnLoc.X
                local DY = EggLoc.Y - PawnLoc.Y
                local DZ = EggLoc.Z - PawnLoc.Z
                local Dist = math.sqrt(DX * DX + DY * DY + DZ * DZ)
                if Dist <= NearestDist then
                    Nearest, NearestDist = Egg, Dist
                end
            end
        end
    end
    return Nearest
end

--- 点了「完成鉴定」：记一个抑制窗口，演出期间不再提示「完成鉴定」
--- 相机切换由服务端在收到 C2S 后执行，这里不做任何相机操作
--- 执行端：仅客户端
function YXEggComponent:StartHatchShowcase()
    local Egg = self:FindNearestHatchedEgg()
    if Egg == nil then
        return
    end

    self.PendingShowcaseEgg = Egg
    local Now = tonumber(UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())) or 0
    self.PendingShowcaseUntil = Now + (tonumber(self.ShowcaseSuppressTime) or 5)
end

--- 是否仍在「已点完成鉴定、产物还没出」的抑制窗口内
--- 蛋变成展演状态 / 被销毁 / 超时都会自动解除
--- 执行端：仅客户端
---@return boolean 需要藏掉「完成鉴定」按钮为 true
function YXEggComponent:HasPendingShowcase()
    local Egg = self.PendingShowcaseEgg
    if Egg == nil then
        return false
    end

    if not UGCObjectUtility.IsObjectValid(Egg) or not Egg:IsHatched() then
        self.PendingShowcaseEgg = nil
        self.PendingShowcaseUntil = nil
        return false
    end

    local Deadline = tonumber(self.PendingShowcaseUntil) or 0
    if Deadline > 0 then
        local Now = tonumber(UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())) or 0
        if Now > Deadline then
            self.PendingShowcaseEgg = nil
            self.PendingShowcaseUntil = nil
            return false
        end
    end

    return true
end

--- 点「收入展馆」：请求服务端把视角切回玩家，并在切回结束后销毁蛋
--- 执行端：仅客户端
function YXEggComponent:StopHatchShowcase()
    self.PendingShowcaseEgg = nil
    self.PendingShowcaseUntil = nil

    local GameState = UGCGameSystem.GetGameState()
    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end

    GameState.YX_RPCComponent:SendToServerWithKey("C2S_EndHatchShowcase")
end

-- ⭐ 收入展馆（仅服务端，交互按钮「收入展馆」触发）⭐
--- 给本玩家最近的展演蛋收尾：视角切回角色、解锁操作，切回结束后销毁蛋
--- 执行端：仅服务端
function YXEggComponent:TryEndHatchShowcase()
    if not UGCGameSystem.IsServer() then
        return
    end
    if not self:PassActionInterval() then
        ugcprint("[YXEggComponent] 操作过于频繁，忽略本次收入展馆")
        return
    end

    local Egg = self:FindNearestShowcaseEgg()
    if Egg == nil then
        ugcprint("[YXEggComponent] 附近没有处于展演的蛋，无法收入展馆")
        return
    end

    if Egg:EndShowcase() then
        ugcprint("[YXEggComponent] 收入展馆：视角归位中，切换结束后销毁蛋")
    end
end

-- ⭐ 产物携带 / 展台陈列 ⭐
-- 客户端查状态决定按钮，服务端执行放置与拿起

-- 宝物蓝图类路径（改宝物蓝图位置时同步改这里）
YXEggComponent.TreasureClassPath = 'Asset/Blueprint/YXBlueprint/Treasure/BP_Treasure_Base.BP_Treasure_Base_C'
-- 展台蓝图类路径
YXEggComponent.DisplayTableClassPath = 'Asset/Blueprint/YXBlueprint/DisplayTable/BP_DisplayTable_Base.BP_DisplayTable_Base_C'
-- 判断「展台上有没有产物」的距离（cm）：产物与摆放点距离小于它就归这个展台
YXEggComponent.DisplayedTreasureRange = 200

--- 按路径取类（缓存一次）
--- 执行端：双端可用
---@param ClassPath string 蓝图类路径
---@return UClass|nil 加载失败返回 nil
function YXEggComponent:GetClassByPath(ClassPath)
    if self.PathClassCache == nil then
        self.PathClassCache = {}
    end

    local Cached = self.PathClassCache[ClassPath]
    if Cached ~= nil then
        return Cached
    end

    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(ClassPath))
    if Class == nil then
        ugcprint("[YXEggComponent] 加载类失败: " .. tostring(ClassPath))
        return nil
    end

    self.PathClassCache[ClassPath] = Class
    return Class
end

--- 取场景内全部宝物（带 0.2s 缓存：交互 UI 每 0.1s 查一次）
--- 执行端：双端可用
---@return table|nil 宝物列表
function YXEggComponent:GetTreasureList()
    local Now = UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())
    if Now ~= nil and self.TreasureListCache ~= nil
        and (Now - (tonumber(self.TreasureListCacheTime) or -1000)) < (tonumber(self.EggListCacheInterval) or 0.2) then
        return self.TreasureListCache
    end

    local Class = self:GetClassByPath(self.TreasureClassPath)
    if Class == nil then
        return nil
    end

    local List = UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), Class)
    self.TreasureListCache = List
    self.TreasureListCacheTime = Now
    return List
end

--- 取场景内全部展台（带 0.2s 缓存）
--- 执行端：双端可用
---@return table|nil 展台列表
function YXEggComponent:GetDisplayTableList()
    local Now = UGCGameSystem.GetTimeSeconds(UGCGameSystem.GetGameState())
    if Now ~= nil and self.DisplayTableListCache ~= nil
        and (Now - (tonumber(self.DisplayTableListCacheTime) or -1000)) < (tonumber(self.EggListCacheInterval) or 0.2) then
        return self.DisplayTableListCache
    end

    local Class = self:GetClassByPath(self.DisplayTableClassPath)
    if Class == nil then
        return nil
    end

    local List = UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), Class)
    self.DisplayTableListCache = List
    self.DisplayTableListCacheTime = Now
    return List
end

--- 本玩家正抱着的产物
--- 执行端：双端可用
---@return AActor|nil 抱着的产物，没有返回 nil
function YXEggComponent:FindMyHeldTreasure()
    local MyKey = self:GetOwnerPlayerKey()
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

--- 本玩家脚下（Box 内）最近的展台
--- 执行端：双端可用
---@return AActor|nil 站着的展台，没站在展台里返回 nil
function YXEggComponent:FindNearbyDisplayTable()
    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return nil
    end

    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc == nil then
        return nil
    end

    local List = self:GetDisplayTableList()
    if List == nil then
        return nil
    end

    local Nearest, NearestDist = nil, nil
    for _, Table in ipairs(List) do
        if UGCObjectUtility.IsObjectValid(Table) and Table:IsPawnInsideBox(Pawn) then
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

--- 取展台上的产物（没有返回 nil）
--- 执行端：双端可用
---@param Table AActor 展台
---@return AActor|nil 摆在展台上的产物
function YXEggComponent:FindDisplayedTreasureOfTable(Table)
    if Table == nil or not UGCObjectUtility.IsObjectValid(Table) then
        return nil
    end

    local TableLoc = Table:GetDisplayLocation()
    if TableLoc == nil then
        return nil
    end

    local List = self:GetTreasureList()
    if List == nil then
        return nil
    end

    local Range = tonumber(self.DisplayedTreasureRange) or 200
    for _, Treasure in ipairs(List) do
        if UGCObjectUtility.IsObjectValid(Treasure) and Treasure:IsPlaced() then
            local Loc = UGCActorComponentUtility.GetActorLocation(Treasure)
            if Loc ~= nil then
                local DX = Loc.X - TableLoc.X
                local DY = Loc.Y - TableLoc.Y
                local DZ = Loc.Z - TableLoc.Z
                if (DX * DX + DY * DY + DZ * DZ) <= (Range * Range) then
                    return Treasure
                end
            end
        end
    end

    return nil
end

--- 展示：把手里抱着的产物摆到脚下的展台上
--- 执行端：仅服务端
function YXEggComponent:TryDisplayTreasure()
    if not UGCGameSystem.IsServer() then
        return
    end
    if not self:PassActionInterval() then
        ugcprint("[YXEggComponent] 操作过于频繁，忽略本次展示")
        return
    end

    local Treasure = self:FindMyHeldTreasure()
    if Treasure == nil then
        ugcprint("[YXEggComponent] 当前没有抱着产物，无法展示")
        return
    end

    local Table = self:FindNearbyDisplayTable()
    if Table == nil then
        ugcprint("[YXEggComponent] 没有站在展台范围内，无法展示")
        return
    end

    -- 一个展台只摆一件：摆放点重合会互相穿插
    if self:FindDisplayedTreasureOfTable(Table) ~= nil then
        ugcprint("[YXEggComponent] 这个展台已经有展品了")
        return
    end

    if Treasure:PlaceOnTable(Table) then
        ugcprint("[YXEggComponent] 已把产物摆到展台")
    end
end

--- 拿起：把站着的展台上的产物抱起来
--- 执行端：仅服务端
function YXEggComponent:TryTakeFromTable()
    if not UGCGameSystem.IsServer() then
        return
    end
    if not self:PassActionInterval() then
        ugcprint("[YXEggComponent] 操作过于频繁，忽略本次拿起")
        return
    end

    local Table = self:FindNearbyDisplayTable()
    if Table == nil then
        ugcprint("[YXEggComponent] 没有站在展台范围内，无法拿起")
        return
    end

    local Treasure = self:FindDisplayedTreasureOfTable(Table)
    if Treasure == nil then
        ugcprint("[YXEggComponent] 这个展台上没有展品")
        return
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil then
        return
    end

    -- 手里已经抱着别的产物就不拿了（一双手只抱一个）
    if self:FindMyHeldTreasure() ~= nil then
        ugcprint("[YXEggComponent] 手里已经抱着产物，无法再拿")
        return
    end

    if Treasure:PickUpByPawn(Pawn) then
        ugcprint("[YXEggComponent] 已从展台拿起产物")
    end
end

return YXEggComponent
