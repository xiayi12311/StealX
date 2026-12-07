---@class BP_Area_Base_C:AActor
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field AreaID int32
---@field Guardian BP_Guardian_Base_C
---@field Eggs ULuaArrayHelper<BP_Egg_Base_C>
--Edit Below--
-- 区域 Actor：用身上的 Box 表示一块区域（三维盒），AreaID 与 YX_AreaTable 的 ID 一对一对应。
-- 范围判定：IsPointInside（X/Y/Z 三向，忽略盒子旋转），与 Box 的重叠事件判据完全一致。
-- 数据：Name / SpeedNeed / StrengthNeed 按 AreaID 从表里取，只用于显示（UI 下期接）。
-- 查询：模块同时提供类级静态函数（GetAreaList / GetAreaAt / GetAreaIDAt / HasAnyArea）。
--       靠 Actor 在 ReceiveBeginPlay 自注册到 Registry，不做 GetAllActorsOfClass、不新增定时器。
-- 事件：Box 重叠进/出 → OnPlayerEnter / OnPlayerLeave（服务端全量、客户端只认本机玩家）。
-- 门卫：服务端 0.2s 读本区域蛋的持有者，选出"该被追"的玩家推给 Guardian（SetChaseTarget）；
--       蛋被丢在本区域内则传回初始生成点。位移与分支交给行为树，本模块不做追击动作。
local BP_Area_Base = {}

-- 区域表路径（唯一一张表，行结构体 YX_AreaRow；按行内 ID 字段匹配，不依赖行名）
BP_Area_Base.AreaTablePath = 'Asset/Data/Table/YX_AreaTable.YX_AreaTable'

-- 玩家 Pawn 类路径：重叠时先判类型，不是玩家角色直接忽略，不去对非角色取 Key
BP_Area_Base.PlayerPawnClassPath = 'Asset/Blueprint/UGCPlayerPawn.UGCPlayerPawn_C'

-- 玩家 Pawn 类缓存（首次用到才加载；加载失败不缓存，下次重试）
BP_Area_Base.PlayerPawnClass = nil

-- 进区域提示：客户端本地弹（纯表现，不走 RPC；弹不出最多少一条提示，不影响任何状态）
BP_Area_Base.EnableEnterTips = true

-- 调试打印开关（验收完置 false，不删开关）
BP_Area_Base.DebugPrint = true

-- 表缓存：AreaID(number) → 行；读失败不缓存，允许后续重试
BP_Area_Base.AreaRowCache = nil

-- 区域注册表：按 ReceiveBeginPlay 的注册顺序，读取时再筛有效性
BP_Area_Base.AreaRegistry = {}

-- ⭐ 门卫（守护者）配置 ⭐
-- 蛋归属轮询间隔（秒）：服务端每 0.2s 只读本区域 3 颗蛋的 HolderKey。
-- 蛋的拾取/放下只在 YXEggComponent / BP_Egg_Base 内部发生且没有对外事件，
-- 所以这是本模块唯一的轮询；位置判定仍然不轮询（靠 IsPointInside 一次性判）。
BP_Area_Base.EggHoldCheckInterval = 0.2

-- 失去目标的滞后期（秒）：连续这么久"没有持蛋玩家在任意区域内"，才清空门卫目标。
-- 不能立刻清：森林与湖边之间只有 112/257 的缝隙，玩家跑过去会短暂落在"无区域"，会误判成回大厅。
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
        self:StartEggHoldCheck()
    end
end

function BP_Area_Base:ReceiveEndPlay()
    -- 定时器必须在销毁前清掉，否则区域重建后会重复启动
    self:StopEggHoldCheck()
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
    self:OnPlayerLeave(PlayerKey)

    if not UGCGameSystem.IsServer() then
        self.bLocalInArea = false
    end
end

-- 进/出钩子：本期只打印，供下期（夜晚判定、HUD、守护者）接
function BP_Area_Base:OnPlayerEnter(PlayerKey)
end

function BP_Area_Base:OnPlayerLeave(PlayerKey)
end

-- ⭐ 门卫：目标判定（服务端） ⭐
-- 判据只有一条：当前持有本区域任意一颗蛋、且人还在任意区域内的玩家。
-- 多人各持一蛋时取离门卫最近的那个；蛋被放下 / 拿光 / 玩家跑回大厅 → 无目标 → 清空。
-- 位移与状态分支由行为树负责，本模块只管"谁该被追"，通过门卫的 SetChaseTarget 推过去。

-- 本区域配置的门卫；没配或已失效返回 nil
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

-- 把蓝图里配的 Eggs 整理成普通 Lua 数组（只在启动时做一次）
-- Eggs 是 ULuaArrayHelper（userdata 包装类，见 UGCGlobal.lua），只能用 Num()/Get(Index) 访问，
-- 不能当普通 table 用 # 或 [Index]；后两条分支只作为跨版本兜底。
function BP_Area_Base:CollectEggs()
    local Result = {}
    local Eggs = self.Eggs
    if Eggs == nil then
        return Result
    end

    -- 主路径：ULuaArrayHelper:Num() / Get(Index)
    local OkNum, Count = pcall(function()
        return Eggs:Num()
    end)
    if OkNum and type(Count) == "number" and Count > 0 then
        for i = 1, Count do
            local Egg = Eggs:Get(i)
            if Egg ~= nil then
                Result[#Result + 1] = Egg
            end
        end
        return Result
    end

    -- 兜底一：当作数组型 table（1..N）
    local OkLen, Len = pcall(function()
        return #Eggs
    end)
    if OkLen and type(Len) == "number" and Len > 0 then
        for i = 1, Len do
            local Egg = Eggs[i]
            if Egg ~= nil then
                Result[#Result + 1] = Egg
            end
        end
        return Result
    end

    -- 兜底二：键值型
    local OkPairs = pcall(function()
        for _, Egg in pairs(Eggs) do
            if Egg ~= nil then
                Result[#Result + 1] = Egg
            end
        end
    end)
    if not OkPairs or #Result == 0 then
        AreaLog("Eggs 数组读取失败（Num/Get 与遍历均不可用），本区域不参与门卫目标判定 AreaID="
            .. tostring(self:GetAreaID()))
    end

    return Result
end

-- 启动蛋归属轮询（仅服务端）
-- 没配门卫或没有蛋的区域不启动（Area2/3 天然不参与），不会产生空转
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

    self.EggList = self:CollectEggs()
    if #self.EggList == 0 then
        AreaLog("区域内没有蛋，跳过蛋归属轮询 AreaID=" .. tostring(self:GetAreaID()))
        return
    end

    -- 缓存每个蛋的初始生成点（蛋自己不记，由区域这一侧记，不改蛋的代码）
    self.EggInitLoc = {}
    self.LastHolderKey = {}
    for i = 1, #self.EggList do
        local Egg = self.EggList[i]
        if UGCObjectUtility.IsObjectValid(Egg) then
            self.EggInitLoc[i] = UGCActorComponentUtility.GetActorLocation(Egg)
            self.LastHolderKey[i] = tonumber(Egg.HolderKey) or 0
        else
            self.LastHolderKey[i] = 0
        end
    end

    self.LoseTargetElapsed = 0
    self.LastTargetKey = 0
    self.EggHoldTimer = UGCTimerUtility.CreateLuaTimer(BP_Area_Base.EggHoldCheckInterval, function()
        self:OnEggHoldCheck()
    end, true)

    AreaLog(string.format("蛋归属轮询启动 AreaID=%s 蛋数=%d 间隔=%.2fs",
        tostring(self:GetAreaID()), #self.EggList, BP_Area_Base.EggHoldCheckInterval))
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

-- 0.2s 一次：读本区域每颗蛋的 HolderKey，选出该被追的玩家推给门卫
function BP_Area_Base:OnEggHoldCheck()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Guardian = self:GetGuardian()
    if Guardian == nil then
        -- 门卫被销毁/未生成：停轮询，避免空转
        self:StopEggHoldCheck()
        return
    end

    local EggList = self.EggList
    if EggList == nil then
        return
    end

    local BestPawn, BestKey, BestDist = nil, 0, nil

    for i = 1, #EggList do
        local Egg = EggList[i]
        -- 孵化完成的蛋会被销毁，跳过失效引用
        if UGCObjectUtility.IsObjectValid(Egg) then
            local HolderKey = tonumber(Egg.HolderKey) or 0
            local PrevKey = tonumber(self.LastHolderKey[i]) or 0

            -- 由"有人持有"变成"无人持有" = 刚被丢下 → 按落点规则处理
            if PrevKey > 0 and HolderKey == 0 then
                self:OnEggDropped(i, Egg)
            end
            self.LastHolderKey[i] = HolderKey

            -- 候选目标：持有者还在场上，且人还在任意区域内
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
    end

    if BestPawn ~= nil then
        self.LoseTargetElapsed = 0

        -- 只在目标变化时写黑板（避免每 0.2s 重写同一个对象）
        -- 同一个人死亡/重生会换 Pawn，此时黑板里的引用已失效，也要重新推一次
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

-- 蛋被丢下：落在本区域盒内 → 传回它的初始生成点；落在区域外 → 保持落点（就地落地）
function BP_Area_Base:OnEggDropped(Index, Egg)
    local InitLoc = self.EggInitLoc and self.EggInitLoc[Index]
    if InitLoc == nil then
        return
    end

    local EggLoc = UGCActorComponentUtility.GetActorLocation(Egg)
    if EggLoc == nil then
        return
    end

    if not self:IsPointInside(EggLoc) then
        AreaLog("蛋在区域外被丢下，保持落点 AreaID=" .. tostring(self:GetAreaID()))
        return
    end

    UGCActorComponentUtility.SetActorLocation(Egg, InitLoc)
    AreaLog("蛋被丢在区域内，已传回初始点 AreaID=" .. tostring(self:GetAreaID()))
end

-- ⭐ 刷新接口（下期填） ⭐
-- 服务端在昼夜 Reset 瞬间对每个区域调用；本期只打日志
function BP_Area_Base:OnDayReset()
    AreaLog("OnDayReset AreaID=" .. tostring(self:GetAreaID()) .. "（本期空实现）")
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
