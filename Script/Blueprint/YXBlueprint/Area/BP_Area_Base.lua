---@class BP_Area_Base_C:AActor
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field AreaID int32
---@field Guardian BP_Guardian_Base_C
---@field OriginalTreasureSpawns ULuaArrayHelper<BP_SpawnOriginalTreasureArea_Base_C>
--Edit Below--
-- 区域基类：只放各区域共用的能力——三维盒判定、进出重叠事件、读表、注册表与查询、进出提示。
-- 野外区域（门卫 + 原始宝物点位）在 BP_Area_Field.lua；大厅区域（只做位置判断）在 BP_Area_Lobby.lua。
-- 类型标记：AreaID = 0 表示大厅（YX_AreaTable 里 ID=0 那行），其余为野外区域。
-- 判定：IsPointInside（X/Y/Z 三向，忽略盒子旋转），与 Box 重叠事件口径一致。
-- 查询：类级方法统一用冒号调用；HasAnyArea 只算野外区域，是"玩家在关卡内"的唯一口径。
-- 注册：Actor 在 ReceiveBeginPlay 自注册到 Registry，不做 GetAllActorsOfClass、不新增定时器。
local BP_Area_Base = {}

-- 区域表路径（唯一一张表，行结构体 YX_AreaRow；按行内 ID 字段匹配，不依赖行名）
BP_Area_Base.AreaTablePath = 'Asset/Data/Table/YX_AreaTable.YX_AreaTable'

-- 玩家 Pawn 类路径：重叠时先判类型，不是玩家角色直接忽略，不去对非角色取 Key
BP_Area_Base.PlayerPawnClassPath = 'Asset/Blueprint/UGCPlayerPawn.UGCPlayerPawn_C'

-- 玩家 Pawn 类缓存（首次用到才加载；加载失败不缓存，下次重试）
BP_Area_Base.PlayerPawnClass = nil

-- 进区域提示：客户端本地弹（纯表现，不走 RPC；弹不出最少���一条提示，不影响任何状态）
BP_Area_Base.EnableEnterTips = true

-- 调试打印开关（验收完置 false，不删开关）
BP_Area_Base.DebugPrint = false

-- 表缓存：AreaID(number) → 行；读失败不缓存，允许后续重试
BP_Area_Base.AreaRowCache = nil

-- 区域注册表：按 ReceiveBeginPlay 的注册顺序，读取时再筛有效性
BP_Area_Base.AreaRegistry = {}

-- 区域类型
BP_Area_Base.KindField = "Field"
BP_Area_Base.KindLobby = "Lobby"

-- 统一前缀打印（子类共用，保证日志前缀一致）
function BP_Area_Base:LogArea(Text)
    if BP_Area_Base.DebugPrint then
        ugcprint("[Area] " .. tostring(Text))
    end
end

-- ⭐ 生命周期 ⭐
-- 守卫：子类会显式调基类实现，框架也可能沿蓝图父链调一次，只跑一遍
function BP_Area_Base:ReceiveBeginPlay()
    if self.bAreaBeginPlayDone then
        return
    end
    self.bAreaBeginPlayDone = true

    BP_Area_Base.SuperClass.ReceiveBeginPlay(self)
    self:InitAreaShared()
end

function BP_Area_Base:ReceiveEndPlay()
    if self.bAreaEndPlayDone then
        return
    end
    self.bAreaEndPlayDone = true

    self:UnregisterArea()
    BP_Area_Base.SuperClass.ReceiveEndPlay(self)
end

-- 共用初始化：注册表 + Box 重叠事件 + 启动自检
function BP_Area_Base:InitAreaShared()
    if self.bAreaSharedInit then
        return
    end
    self.bAreaSharedInit = true

    self:RegisterArea()

    -- 绑定 Box 的重叠事件：服务端与客户端各自在本地产生，不依赖网络
    if self.Box ~= nil then
        if not self.bAreaEventBound then
            self.bAreaEventBound = true
            self.Box.OnComponentBeginOverlap:Add(self.OnBoxBeginOverlap, self)
            self.Box.OnComponentEndOverlap:Add(self.OnBoxEndOverlap, self)
        end
    else
        self:LogArea("Box 组件为空，重叠事件未绑定 AreaID=" .. tostring(self:GetAreaID()))
    end

    -- 启动自检：双端各打一行，便于核对表行与盒范围
    local BoxExtentText = "nil"
    if self.Box ~= nil and self.Box.BoxExtent ~= nil then
        local E = self.Box.BoxExtent
        BoxExtentText = string.format("(%.0f, %.0f, %.0f)", E.X or 0, E.Y or 0, E.Z or 0)
    end
    self:LogArea(string.format("区域就绪 AreaID=%s Name=%s Kind=%s BoxExtent=%s IsServer=%s",
        tostring(self:GetAreaID()), tostring(self:GetAreaName()),
        tostring(self:GetAreaKind()), BoxExtentText, tostring(UGCGameSystem.IsServer())))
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
function BP_Area_Base:ReadAreaTable()
    if BP_Area_Base.AreaRowCache ~= nil then
        return BP_Area_Base.AreaRowCache
    end

    local TableData = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(BP_Area_Base.AreaTablePath))
    if TableData == nil then
        self:LogArea("区域表读取失败: " .. BP_Area_Base.AreaTablePath)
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
    local Cache = self:ReadAreaTable()
    if Cache == nil then
        return nil
    end
    return Cache[self:GetAreaID()]
end

-- ⭐ 对外取值 ⭐
-- 区域编号（与表行 ID 一致；0 = 大厅）
function BP_Area_Base:GetAreaID()
    return tonumber(self.AreaID) or 0
end

-- 区域类型：AreaID = 0 为大厅，其余为野外区域
function BP_Area_Base:GetAreaKind()
    if self:GetAreaID() == 0 then
        return BP_Area_Base.KindLobby
    end
    return BP_Area_Base.KindField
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
function BP_Area_Base:GetPlayerPawnClass()
    if BP_Area_Base.PlayerPawnClass ~= nil then
        return BP_Area_Base.PlayerPawnClass
    end

    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(BP_Area_Base.PlayerPawnClassPath))
    if Class == nil then
        self:LogArea("玩家 Pawn 类加载失败: " .. BP_Area_Base.PlayerPawnClassPath)
        return nil
    end

    BP_Area_Base.PlayerPawnClass = Class
    return Class
end

-- 只在重叠对象是玩家角色时返回 PlayerKey
-- 先 IsA 判类型（地面原始宝物、掉落物、宝物、怪物在这里就被挡掉），再取 Key，最后校验 Key 有效性
function BP_Area_Base:GetPlayerKeyFromActor(OtherActor)
    if OtherActor == nil then
        return nil
    end

    local PawnClass = self:GetPlayerPawnClass()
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

-- 进区域提示开关：大厅不弹（大厅常驻，玩家多半一直在里面）
function BP_Area_Base:ShouldShowEnterTips()
    if self:GetAreaKind() == BP_Area_Base.KindLobby then
        return false
    end
    return BP_Area_Base.EnableEnterTips
end

-- 进区域提示（仅客户端）：直接调本机 PC 上的界面管理器，不经过服务端与 RPC
-- 文案就是区域名（表里的 Name），不带"进入"之类的修饰词
function BP_Area_Base:ShowEnterTips()
    if not self:ShouldShowEnterTips() then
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

    self:LogArea(string.format("进入 AreaID=%s(%s) Key=%s",
        tostring(self:GetAreaID()), tostring(self:GetAreaName()), tostring(PlayerKey)))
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

    self:LogArea(string.format("离开 AreaID=%s(%s) Key=%s",
        tostring(self:GetAreaID()), tostring(self:GetAreaName()), tostring(PlayerKey)))
    self:OnPlayerLeave(PlayerKey, OtherActor, OtherComp)

    if not UGCGameSystem.IsServer() then
        self.bLocalInArea = false
    end
end

-- ⭐ 对外事件钩子 ⭐
function BP_Area_Base:OnPlayerEnter(PlayerKey)
end

function BP_Area_Base:OnPlayerLeave(PlayerKey, Pawn, OtherComp)
end

-- ⭐ 刷新接口 ⭐
-- 昼夜 Reset 时调用（由子类覆写填自己的刷新内容）
function BP_Area_Base:OnDayReset()
end

-- ⭐ 注册表（类级方法） ⭐
function BP_Area_Base:RegisterArea()
    if self == nil or self.bAreaRegistered then
        return
    end

    self.bAreaRegistered = true
    table.insert(BP_Area_Base.AreaRegistry, self)
end

function BP_Area_Base:UnregisterArea()
    if self == nil then
        return
    end

    self.bAreaRegistered = false

    -- 本体会被销毁，留失效引用也不致命（读取时还会再筛一次有效性）
    local List = BP_Area_Base.AreaRegistry
    for i = #List, 1, -1 do
        local Item = List[i]
        if Item == self or not UGCObjectUtility.IsObjectValid(Item) then
            table.remove(List, i)
        end
    end
end

-- ⭐ 区域查询（类级方法，一次性调用，不是轮询） ⭐
-- 全部区域（按注册顺序，已筛掉失效引用）
function BP_Area_Base:GetAreaList()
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

-- 按类型筛区域：Kind 传 nil 表示不限
-- 类型直接读 AreaID 字段判定，不走实例方法，避免子类方法派发差异影响判定
function BP_Area_Base:GetAreaListByKind(Kind)
    local Result = {}
    for _, Area in ipairs(self:GetAreaList()) do
        local AreaKind = BP_Area_Base.KindField
        if (tonumber(Area.AreaID) or 0) == 0 then
            AreaKind = BP_Area_Base.KindLobby
        end
        if Kind == nil or AreaKind == Kind then
            Result[#Result + 1] = Area
        end
    end
    return Result
end

-- 只野外区域（"玩家在关卡内"的判定对象）
function BP_Area_Base:GetFieldAreaList()
    return self:GetAreaListByKind(BP_Area_Base.KindField)
end

-- 只大厅区域
function BP_Area_Base:GetLobbyAreaList()
    return self:GetAreaListByKind(BP_Area_Base.KindLobby)
end

-- 命中返回区域 Actor，未命中返回 nil（多盒重叠时返回先注册的那个）
function BP_Area_Base:GetAreaAt(Location)
    local List = self:GetAreaList()
    for i = 1, #List do
        if List[i]:IsPointInside(Location) then
            return List[i]
        end
    end
    return nil
end

-- 只在野外区域里找
function BP_Area_Base:GetFieldAreaAt(Location)
    local List = self:GetFieldAreaList()
    for i = 1, #List do
        if List[i]:IsPointInside(Location) then
            return List[i]
        end
    end
    return nil
end

-- 只在大厅区域里找
function BP_Area_Base:GetLobbyAreaAt(Location)
    local List = self:GetLobbyAreaList()
    for i = 1, #List do
        if List[i]:IsPointInside(Location) then
            return List[i]
        end
    end
    return nil
end

-- 命中返回 AreaID（number），未命中返回 nil
function BP_Area_Base:GetAreaIDAt(Location)
    local Area = self:GetAreaAt(Location)
    if Area == nil then
        return nil
    end
    return Area:GetAreaID()
end

-- 该点是否在任意野外区域内（"玩家在关卡内"的唯一判据；大厅不算）
function BP_Area_Base:HasAnyArea(Location)
    return self:GetFieldAreaAt(Location) ~= nil
end

-- 该点是否在大厅内
function BP_Area_Base:IsInLobby(Location)
    return self:GetLobbyAreaAt(Location) ~= nil
end

return BP_Area_Base
