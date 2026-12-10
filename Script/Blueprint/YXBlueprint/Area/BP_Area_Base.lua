---@class BP_Area_Base_C:AActor
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field AreaID int32
---@field Guardian BP_Guardian_Base_C
---@field EggSpawns ULuaArrayHelper<BP_SpawnEggArea_Base_C>
--Edit Below--
-- 区域 Actor：用身上的 Box 表示一块区域（三维盒），AreaID 与 YX_AreaTable 的 ID 一对一对应。
-- 范围判定：IsPointInside（X/Y/Z 三向，忽略盒子旋转），与 Box 的重叠事件判据完全一致。
-- 数据：Name / SpeedNeed / StrengthNeed 按 AreaID 从表里取，只用于显示（UI 下期接）。
-- 查询：模块同时提供类级静态函数（GetAreaList / GetAreaAt / GetAreaIDAt / HasAnyArea）。
--       靠 Actor 在 ReceiveBeginPlay 自注册到 Registry，不做 GetAllActorsOfClass、不新增定时器。
-- 事件：Box 重叠进/出 → OnPlayerEnter / OnPlayerLeave（服务端全量、客户端只认本机玩家）。
-- 点位：引用蛋生成点位 EggSpawns；初始化时写 AreaID 并让点位生成蛋，OnDayReset 再刷新一次。
-- 门卫：服务端 0.2s 从点位 SpawnedEggs 现取蛋读 HolderKey，把该被追的玩家推给 Guardian。
--       蛋的落点回位由点位 ResolveDroppedEgg 负责。
local BP_Area_Base = {}
local Rope = UGCGameSystem.UGCRequire("Script.Common.SdfRope")

-- 区域表路径（唯一一张表，行结构体 YX_AreaRow；按行内 ID 字段匹配，不依赖行名）
BP_Area_Base.AreaTablePath = 'Asset/Data/Table/YX_AreaTable.YX_AreaTable'

-- 玩家 Pawn 类路径：重叠时先判类型，不是玩家角色直接忽略，不去对非角色取 Key
BP_Area_Base.PlayerPawnClassPath = 'Asset/Blueprint/UGCPlayerPawn.UGCPlayerPawn_C'

-- 玩家 Pawn 类缓存（首次用到才加载；加载失败不缓存，下次重试）
BP_Area_Base.PlayerPawnClass = nil

-- 进区域提示：客户端本地弹（纯表现，不走 RPC；弹不出最多少一条提示，不影响任何状态）
BP_Area_Base.EnableEnterTips = true

-- 调试打印开关（验收完置 false，不删开关）
BP_Area_Base.DebugPrint = false

-- 表缓存：AreaID(number) → 行；读失败不缓存，允许后续重试
BP_Area_Base.AreaRowCache = nil

-- 区域注册表：按 ReceiveBeginPlay 的注册顺序，读取时再筛有效性
BP_Area_Base.AreaRegistry = {}

-- 蛋归属轮询间隔（秒）：服务端只读本区域蛋的 HolderKey
BP_Area_Base.EggHoldCheckInterval = 0.2

-- 失去目标的滞后（秒）：玩家连续这么久不在任何区域内才清目标
-- （区域之间有缝隙，立刻清会误判成回大厅）
BP_Area_Base.LoseTargetGraceTime = 0.8

-- 统一前缀打印
local function AreaLog(Text)
    if BP_Area_Base.DebugPrint then
        ugcprint("[Area] " .. tostring(Text))
    end
end

-- ⭐ 生命周期 ⭐
function BP_Area_Base:ReceiveBeginPlay()
    BP_Area_Base.SuperClass.ReceiveBeginPlay(self)

    BP_Area_Base.RegisterArea(self)

    -- 绑定 Box 的重叠事件：服务端与客户端各自在本地产生，不依赖网络
    if self.Box ~= nil then
        if not self.bAreaEventBound then
            self.bAreaEventBound = true
            self.Box.OnComponentBeginOverlap:Add(self.OnBoxBeginOverlap, self)
            self.Box.OnComponentEndOverlap:Add(self.OnBoxEndOverlap, self)
        end
    else
        AreaLog("Box 组件为空，重叠事件未绑定 AreaID=" .. tostring(self:GetAreaID()))
    end

    -- 启动自检：双端各打一行，便于核对表行与盒范围
    local BoxExtentText = "nil"
    if self.Box ~= nil and self.Box.BoxExtent ~= nil then
        local E = self.Box.BoxExtent
        BoxExtentText = string.format("(%.0f, %.0f, %.0f)", E.X or 0, E.Y or 0, E.Z or 0)
    end
    AreaLog(string.format("区域就绪 AreaID=%s Name=%s BoxExtent=%s IsServer=%s",
        tostring(self:GetAreaID()), tostring(self:GetAreaName()), BoxExtentText, tostring(UGCGameSystem.IsServer())))

    -- 门卫：只在服务端轮询蛋的归属（客户端不参与目标判定）
    if UGCGameSystem.IsServer() then
        local GameState = UGCGameSystem.GetGameState()
        if UE.IsValid(GameState) then
            self.VoxelPawnEnteredDelegate = GameState:GetVoxelPawnEnteredTrigger()
            self.VoxelPawnEnteredDelegate:Add(self.OnTerrainTriggerEntered, self)
        end
        self:AssignSpawnAreaIDs()      -- 先写 AreaID，点位靠它找区域盒
        self:SpawnEggsFromSpawnAreas() -- 开局生成蛋
        self:StartEggHoldCheck()
    end
end

function BP_Area_Base:ReceiveEndPlay()
    -- 定时器必须在销毁前清掉，否则区域重建后会重复启动
    self:StopEggHoldCheck()
    if UGCGameSystem.IsServer() then
        if self.VoxelPawnEnteredDelegate then
            self.VoxelPawnEnteredDelegate:Remove(self.OnTerrainTriggerEntered, self)
            self.VoxelPawnEnteredDelegate = nil
        end
        for PlayerKey, Pawn in pairs(self.GuardianArrowPlayers or {}) do
            local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
            if UE.IsValid(PC) then PC:LeaveGuardianArrowArea(self, Pawn) end
        end
        self.GuardianArrowPlayers = nil
    end
    BP_Area_Base.UnregisterArea(self)
    BP_Area_Base.SuperClass.ReceiveEndPlay(self)
end

--[[
function BP_Area_Base:ReceiveTick(DeltaTime)
    BP_Area_Base.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

-- 属性不需要同步：关卡里的区域 Actor 双端各有一份，AreaID 是摆位时配好的静态值
--[[
function BP_Area_Base:GetReplicatedProperties()
    return
end
--]]

-- 区域功能不需要 C2S RPC
--[[
function BP_Area_Base:GetAvailableServerRPCs()
    return
end
--]]

-- ⭐ 数据（表） ⭐
-- 读取区域表并缓存成 { AreaID = Row }；失败时不缓存，下次调用会重试
function BP_Area_Base.ReadAreaTable()
    if BP_Area_Base.AreaRowCache ~= nil then
        return BP_Area_Base.AreaRowCache
    end

    local TableData = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(BP_Area_Base.AreaTablePath))
    if TableData == nil then
        AreaLog("区域表读取失败: " .. BP_Area_Base.AreaTablePath)
        return nil
    end

    local Cache = {}
    for _, Row in pairs(TableData) do
        local ID = tonumber(Row.ID)
        if ID ~= nil then
            Cache[ID] = Row
        end
    end

    BP_Area_Base.AreaRowCache = Cache
    return Cache
end

-- 取本区域对应的表行（可能为 nil：表里没配这个 AreaID）
function BP_Area_Base:GetAreaRow()
    local Cache = BP_Area_Base.ReadAreaTable()
    if Cache == nil then
        return nil
    end
    return Cache[self:GetAreaID()]
end

-- ⭐ 对外取值 ⭐
-- 区域编号（与表行 ID 一致；0 = 未配置）
function BP_Area_Base:GetAreaID()
    return tonumber(self.AreaID) or 0
end

-- 显示名（表里配的中文名）；取不到返回空串
function BP_Area_Base:GetAreaName()
    local Row = self:GetAreaRow()
    if Row == nil or Row.Name == nil then
        return ""
    end
    return tostring(Row.Name)
end

-- 推荐移速门槛（仅供 UI 显示，不参与任何判定）
function BP_Area_Base:GetSpeedNeed()
    local Row = self:GetAreaRow()
    if Row == nil then
        return 0
    end
    return tonumber(Row.SpeedNeed) or 0
end

-- 力量门槛（仅供 UI 显示，不参与任何判定）
function BP_Area_Base:GetStrengthNeed()
    local Row = self:GetAreaRow()
    if Row == nil then
        return 0
    end
    return tonumber(Row.StrengthNeed) or 0
end

-- ⭐ 范围判定（X/Y/Z 三向） ⭐
-- 点是否在区域盒子内：以盒子的世界位置为中心，半尺寸 = BoxExtent × 盒子缩放。
-- 三个方向都判，与 Box 重叠事件的判据一致；不处理盒子旋转（区域按世界轴对齐）。
function BP_Area_Base:IsPointInside(Location)
    if Location == nil or Location.X == nil or Location.Z == nil then
        return false
    end

    local Box = self.Box
    if Box == nil then
        return false
    end

    local BoxExtent = Box.BoxExtent
    if BoxExtent == nil or BoxExtent.X == nil then
        return false
    end

    local BoxTransform = UGCActorComponentUtility.GetSceneComponentWorldTransform(Box)
    if BoxTransform == nil then
        return false
    end

    local BoxLoc, _, BoxScale = UGCMathUtility.BreakTransform(BoxTransform)
    if BoxLoc == nil or BoxLoc.X == nil then
        return false
    end

    -- 盒子缩放（组件/actor 缩放都体现在这里）；取不到时按 1 处理
    local SX, SY, SZ = 1, 1, 1
    if BoxScale ~= nil and BoxScale.X ~= nil and BoxScale.Y ~= nil and BoxScale.Z ~= nil then
        SX = math.abs(BoxScale.X)
        SY = math.abs(BoxScale.Y)
        SZ = math.abs(BoxScale.Z)
    end

    local HalfX = math.abs(BoxExtent.X) * SX
    local HalfY = math.abs(BoxExtent.Y) * SY
    local HalfZ = math.abs(BoxExtent.Z) * SZ

    -- Z 被缩放压平后三维判定无意义，直接判否（避免"盒子里永远没人"的假象）
    if HalfZ <= 0 then
        return false
    end

    local DX = math.abs(Location.X - BoxLoc.X)
    local DY = math.abs(Location.Y - BoxLoc.Y)
    local DZ = math.abs(Location.Z - BoxLoc.Z)

    return DX <= HalfX and DY <= HalfY and DZ <= HalfZ
end

-- ⭐ 重叠事件（进入 / 离开） ⭐
-- 玩家 Pawn 类（惰性加载一次并缓存）
function BP_Area_Base.GetPlayerPawnClass()
    if BP_Area_Base.PlayerPawnClass ~= nil then
        return BP_Area_Base.PlayerPawnClass
    end

    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(BP_Area_Base.PlayerPawnClassPath))
    if Class == nil then
        AreaLog("玩家 Pawn 类加载失败: " .. BP_Area_Base.PlayerPawnClassPath)
        return nil
    end

    BP_Area_Base.PlayerPawnClass = Class
    return Class
end

-- 只在重叠对象是玩家角色时返回 PlayerKey
-- 先 IsA 判类型（地面蛋、掉落物、宠物、怪物在这里就被挡掉），再取 Key，最后校验 Key 有效性
function BP_Area_Base:GetPlayerKeyFromActor(OtherActor)
    if OtherActor == nil then
        return nil
    end

    local PawnClass = BP_Area_Base.GetPlayerPawnClass()
    if PawnClass == nil then
        return nil
    end

    if not UGCObjectUtility.IsA(OtherActor, PawnClass) then
        return nil
    end

    local PlayerKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(OtherActor))
    if PlayerKey == nil or PlayerKey <= 0 then
        return nil
    end

    return PlayerKey
end

-- 进区域提示（仅客户端）：直接调本机 PC 上的界面管理器，不经过服务端与 RPC
-- 文案就是区域名（表里的 Name），不带"进入"之类的修饰词
function BP_Area_Base:ShowEnterTips()
    if not BP_Area_Base.EnableEnterTips then
        return
    end

    local PC = UGCGameSystem.GetLocalPlayerController()
    if PC == nil then
        return
    end

    local WidgetMgr = PC.YXWidgetMangerComponent
    if WidgetMgr == nil or not UGCObjectUtility.IsObjectValid(WidgetMgr) then
        return
    end

    local AreaName = self:GetAreaName()
    if AreaName == "" then
        AreaName = "区域"
    end

    WidgetMgr:ShowTipsUI(AreaName)
end

function BP_Area_Base:OnBoxBeginOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex, bFromSweep, SweepResult)
    local PlayerKey = self:GetPlayerKeyFromActor(OtherActor)
    if PlayerKey == nil then
        return
    end

    -- 客户端只为"本机玩家"跑逻辑（用 PlayerKey 比较，不比较 Actor userdata）
    if not UGCGameSystem.IsServer() and PlayerKey ~= UGCGameSystem.GetLocalPlayerKey() then
        return
    end

    AreaLog(string.format("进入 AreaID=%s(%s) Key=%s", tostring(self:GetAreaID()), self:GetAreaName(), tostring(PlayerKey)))
    self:OnPlayerEnter(PlayerKey)

    -- 客户端本地弹提示（同一个 Pawn 重复触发 Begin 时只弹一次，靠离开时复位）
    if not UGCGameSystem.IsServer() and not self.bLocalInArea then
        self.bLocalInArea = true
        self:ShowEnterTips()
    end
end

function BP_Area_Base:OnBoxEndOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex)
    local PlayerKey = self:GetPlayerKeyFromActor(OtherActor)
    if PlayerKey == nil then
        return
    end

    if not UGCGameSystem.IsServer() and PlayerKey ~= UGCGameSystem.GetLocalPlayerKey() then
        return
    end

    AreaLog(string.format("离开 AreaID=%s(%s) Key=%s", tostring(self:GetAreaID()), self:GetAreaName(), tostring(PlayerKey)))
    self:OnPlayerLeave(PlayerKey, OtherActor, OtherComp)

    if not UGCGameSystem.IsServer() then
        self.bLocalInArea = false
    end
end

function BP_Area_Base:OnPlayerEnter(PlayerKey)
end

-- 仅供体素触发盒的入场委托使用，区域负责选择守卫。
function BP_Area_Base:OnTerrainTriggerEntered(PlayerKey, Pawn)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(Pawn) then return end
    local Guardian = self:GetGuardian()
    if not UE.IsValid(Guardian) or not self:IsPointInside(Pawn:K2_GetActorLocation()) then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
    if not UE.IsValid(PC) or not PC:EnterGuardianArrowArea(self, Pawn, Guardian) then return end
    self.GuardianArrowPlayers = self.GuardianArrowPlayers or {}
    self.GuardianArrowPlayers[PlayerKey] = Pawn
end

-- 仅供区域重叠事件使用，离开的 Pawn 必须是记录中的入场 Pawn。
function BP_Area_Base:OnPlayerLeave(PlayerKey, Pawn, OtherComp)
    if not UGCGameSystem.IsServer() then return end
    local Players = self.GuardianArrowPlayers
    if not Players or Players[PlayerKey] ~= Pawn
        or not UE.IsValid(Pawn) or OtherComp ~= Pawn.CapsuleComponent then return end
    Players[PlayerKey] = nil
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
    if UE.IsValid(PC) then PC:LeaveGuardianArrowArea(self, Pawn) end
end

-- ⭐ 门卫目标判定（服务端） ⭐
-- 判据：当前持有本区域任意一颗蛋、且人还在任意区域内；多人取离门卫最近的。
-- 位移与分支由行为树负责，这里只把"追谁"通过 SetChaseTarget 推给门卫。

function BP_Area_Base:GetGuardian()
    local Guardian = self.Guardian
    if Guardian == nil then
        return nil
    end
    if not UGCObjectUtility.IsObjectValid(Guardian) then
        return nil
    end
    return Guardian
end

-- ⭐ 点位归属（服务端）⭐
-- 把本区域 AreaID 覆盖写进 EggSpawns 里每个点位：点位按 AreaID 找区域盒结算落点，必须与区域一致。
-- 只在服务端做（点位逻辑全在服务端，AreaID 不复制）。
function BP_Area_Base:AssignSpawnAreaIDs()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Spawns = self.EggSpawns
    if Spawns == nil then
        return
    end

    local MyAreaID = self:GetAreaID()
    local Count = Spawns:Num()
    local Assigned = 0
    for i = 1, Count do
        local SpawnArea = Spawns:Get(i)
        if SpawnArea ~= nil and UGCObjectUtility.IsObjectValid(SpawnArea) then
            SpawnArea.AreaID = MyAreaID
            Assigned = Assigned + 1
        end
    end

    AreaLog(string.format("点位 AreaID 已同步 AreaID=%s 点位数=%d", tostring(MyAreaID), Assigned))
end

-- 让每个点位各生成一次蛋（仅服务端）；初始化与 OnDayReset 共用。返回生成数。
-- 点位自身是刷新语义，重复调用不会叠加。
function BP_Area_Base:SpawnEggsFromSpawnAreas()
    if not UGCGameSystem.IsServer() then
        return 0
    end

    local Spawns = self.EggSpawns
    if Spawns == nil then
        return 0
    end

    local Count = Spawns:Num()
    local Spawned = 0
    for i = 1, Count do
        local SpawnArea = Spawns:Get(i)
        if SpawnArea ~= nil and UGCObjectUtility.IsObjectValid(SpawnArea) then
            -- 点位内部失败会自己打日志
            if SpawnArea:SpawnEggByAreaID() ~= nil then
                Spawned = Spawned + 1
            end
        end
    end

    AreaLog(string.format("点位生成完成 AreaID=%s 点位数=%d 生成蛋数=%d",
        tostring(self:GetAreaID()), Count, Spawned))

    return Spawned
end

-- 取各点位当前生成的蛋（每次现取，不缓存）。EggSpawns 用 Num()/Get(i)，点位 SpawnedEggs 用 ipairs。
function BP_Area_Base:CollectEggs()
    local Result = {}

    local Spawns = self.EggSpawns
    if Spawns == nil then
        return Result
    end

    local Count = Spawns:Num()
    for i = 1, Count do
        local SpawnArea = Spawns:Get(i)
        if SpawnArea ~= nil and UGCObjectUtility.IsObjectValid(SpawnArea) then
            local Spawned = SpawnArea.SpawnedEggs
            if type(Spawned) == "table" then
                for _, Egg in ipairs(Spawned) do
                    if Egg ~= nil and UGCObjectUtility.IsObjectValid(Egg) then
                        Result[#Result + 1] = Egg
                    end
                end
            end
        end
    end

    return Result
end

-- 启动蛋归属轮询（仅服务端）：只要求配了门卫，蛋每轮现取（开局可能一颗都没有）。
function BP_Area_Base:StartEggHoldCheck()
    if not UGCGameSystem.IsServer() then
        return
    end
    if self.EggHoldTimer ~= nil then
        return
    end
    if self:GetGuardian() == nil then
        AreaLog("未配置门卫，跳过蛋归属轮询 AreaID=" .. tostring(self:GetAreaID()))
        return
    end

    local Spawns = self.EggSpawns
    local SpawnCount = 0
    if Spawns ~= nil then
        SpawnCount = Spawns:Num()
    end

    self.LoseTargetElapsed = 0
    self.LastTargetKey = 0
    self.EggHoldTimer = UGCTimerUtility.CreateLuaTimer(BP_Area_Base.EggHoldCheckInterval, function()
        self:OnEggHoldCheck()
    end, true)

    AreaLog(string.format("蛋归属轮询启动 AreaID=%s 点位数=%d 间隔=%.2fs",
        tostring(self:GetAreaID()), SpawnCount, BP_Area_Base.EggHoldCheckInterval))
end

function BP_Area_Base:StopEggHoldCheck()
    if self.EggHoldTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.EggHoldTimer)
        self.EggHoldTimer = nil
    end
end

-- 玩家位置到门卫的直线距离（多人各持一蛋时取最近的）
function BP_Area_Base:GetDistanceToGuardian(Guardian, Location)
    local GuardianLoc = UGCActorComponentUtility.GetActorLocation(Guardian)
    if GuardianLoc == nil or Location == nil then
        return 0
    end

    local Delta = UGCMathUtility.SubtractVector(Location, GuardianLoc)
    if Delta == nil then
        return 0
    end

    return UGCMathUtility.VSize(Delta) or 0
end

-- 0.2s 一次：现取蛋读 HolderKey，选出该被追的玩家推给门卫
function BP_Area_Base:OnEggHoldCheck()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Guardian = self:GetGuardian()
    if Guardian == nil then
        self:StopEggHoldCheck()
        return
    end

    -- 每轮现取：点位刷新蛋后自动跟上
    local EggList = self:CollectEggs()

    -- 记录每颗蛋上一次的持有者，识别"刚被偷"的蛋（无主 → 有主）
    local NewStolenPawn, NewStolenKey = nil, 0
    local HolderCache = self.EggHolderCache
    local NextCache = {}
    for i = 1, #EggList do
        local Egg = EggList[i]
        local HolderKey = tonumber(Egg.HolderKey) or 0
        local EggPath = UGCObjectUtility.GetObjectPathName(Egg)
        NextCache[EggPath] = HolderKey
        -- 首轮只建缓存，不把场上已有的持蛋当成新偷蛋
        if HolderCache ~= nil and HolderKey > 0
            and (tonumber(HolderCache[EggPath]) or 0) == 0 and NewStolenKey == 0 then
            local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(HolderKey)
            if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
                NewStolenPawn, NewStolenKey = Pawn, HolderKey
            end
        end
    end
    self.EggHolderCache = NextCache

    local BestPawn, BestKey, BestDist = nil, 0, nil

    for i = 1, #EggList do
        local Egg = EggList[i]
        local HolderKey = tonumber(Egg.HolderKey) or 0

        -- 候选：持有者还在场上，且人在任意区域内
        if HolderKey > 0 then
            local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(HolderKey)
            if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
                local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
                if PawnLoc ~= nil and BP_Area_Base.HasAnyArea(PawnLoc) then
                    local Dist = self:GetDistanceToGuardian(Guardian, PawnLoc)
                    if BestDist == nil or Dist < BestDist then
                        BestPawn, BestKey, BestDist = Pawn, HolderKey, Dist
                    end
                end
            end
        end
    end

    -- 门卫回位期间不重推目标，只有玩家新偷蛋才打断回位。
    if Guardian:IsReturningHome() then
        if NewStolenPawn ~= nil then
            self.LastTargetKey = NewStolenKey
            self.LoseTargetElapsed = 0
            Guardian:OnEggStolen(NewStolenPawn)
            AreaLog(string.format("回位中检测到新偷蛋 AreaID=%s Key=%s",
                tostring(self:GetAreaID()), tostring(NewStolenKey)))
        end
        return
    end

    if BestPawn ~= nil then
        self.LoseTargetElapsed = 0

        -- 只在目标变化、或黑板引用失效（死亡换 Pawn）时重写
        if BestKey ~= (tonumber(self.LastTargetKey) or 0) or not Guardian:IsChaseTargetValid() then
            self.LastTargetKey = BestKey
            Guardian:SetChaseTarget(BestPawn)
            AreaLog(string.format("目标更新 AreaID=%s Key=%s 距离=%.0f",
                tostring(self:GetAreaID()), tostring(BestKey), BestDist or -1))
        end
    else
        self.LoseTargetElapsed = (tonumber(self.LoseTargetElapsed) or 0) + BP_Area_Base.EggHoldCheckInterval
        if self.LoseTargetElapsed >= BP_Area_Base.LoseTargetGraceTime and (tonumber(self.LastTargetKey) or 0) ~= 0 then
            self.LastTargetKey = 0
            Guardian:ClearChaseTarget()
            AreaLog(string.format("目标清空 AreaID=%s（连续 %.1fs 无持蛋玩家在区域内）",
                tostring(self:GetAreaID()), self.LoseTargetElapsed))
        end
    end
end

-- ⭐ 刷新接口 ⭐
-- 昼夜 Reset 时调用（调用方下期接）：让各点位刷新一次蛋，并清掉本区域内的返程绳
function BP_Area_Base:OnDayReset()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Spawned = self:SpawnEggsFromSpawnAreas()
    local Ropes = Rope.DestroyInArea(self)
    AreaLog(string.format("OnDayReset AreaID=%s 生成蛋数=%d 销毁绳数=%d",
        tostring(self:GetAreaID()), Spawned, Ropes))
end

-- ⭐ 注册表（类级静态） ⭐
function BP_Area_Base.RegisterArea(AreaActor)
    if AreaActor == nil or AreaActor.bAreaRegistered then
        return
    end

    AreaActor.bAreaRegistered = true
    table.insert(BP_Area_Base.AreaRegistry, AreaActor)
end

function BP_Area_Base.UnregisterArea(AreaActor)
    if AreaActor == nil then
        return
    end

    AreaActor.bAreaRegistered = false

    -- 本体会被销毁，留失效引用也不致命（读取时还会再筛一次有效性）
    local List = BP_Area_Base.AreaRegistry
    for i = #List, 1, -1 do
        local Item = List[i]
        if Item == AreaActor or not UGCObjectUtility.IsObjectValid(Item) then
            table.remove(List, i)
        end
    end
end

-- ⭐ 区域查询（类级静态，一次性调用，不是轮询） ⭐
-- 全部区域（按注册顺序，已筛掉失效引用）
function BP_Area_Base.GetAreaList()
    local Result = {}
    local List = BP_Area_Base.AreaRegistry
    for i = 1, #List do
        local Area = List[i]
        if Area ~= nil and UGCObjectUtility.IsObjectValid(Area) then
            Result[#Result + 1] = Area
        end
    end
    return Result
end

-- 命中返回区域 Actor，未命中返回 nil（多盒重叠时返回先注册的那个）
function BP_Area_Base.GetAreaAt(Location)
    local List = BP_Area_Base.GetAreaList()
    for i = 1, #List do
        if List[i]:IsPointInside(Location) then
            return List[i]
        end
    end
    return nil
end

-- 命中返回 AreaID（number），未命中返回 nil
function BP_Area_Base.GetAreaIDAt(Location)
    local Area = BP_Area_Base.GetAreaAt(Location)
    if Area == nil then
        return nil
    end
    return Area:GetAreaID()
end

-- 该点是否在任意区域内（"玩家在关卡内"的唯一判据）
function BP_Area_Base.HasAnyArea(Location)
    return BP_Area_Base.GetAreaAt(Location) ~= nil
end

return BP_Area_Base
