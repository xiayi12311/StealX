---@class BP_Egg_Base_C:AActor
---@field Widget UWidgetComponent
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field EggTypeID int32
--Edit Below--
-- 宠物蛋 Actor：蛋的状态机、随机体重与孵化逻辑（仅服务端推进），状态通过属性同步给客户端。
-- 蛋的外观：静态网格按蛋表 MeshPath 设置（见下方「外观」小节），大小暂不随体重缩放。
--
-- 蛋状态流转：
--   Free(0)       在地上，任何玩家可拾取
--   Held(1)       被玩家持有，可随地放下回到 Free
--   Incubating(2) 在自家领地内放下后开始孵化，放下后不可取回
local BP_Egg_Base = {}

-- 蛋状态常量
BP_Egg_Base.STATE_FREE = 0
BP_Egg_Base.STATE_HELD = 1
BP_Egg_Base.STATE_INCUBATING = 2

-- 蛋表/稀有度表路径
BP_Egg_Base.EggTablePath = 'Asset/Data/Table/YX_EggTable.YX_EggTable'
BP_Egg_Base.RarityTablePath = 'Asset/Data/Table/YX_EggRarityTable.YX_EggRarityTable'

-- 孵蛋围观教授（BP_Professer_Base）相关配置
-- 教授蓝图类路径（改蓝图位置时同步改这里）
BP_Egg_Base.ProfesserClassPath = 'Asset/Blueprint/YXBlueprint/Audience/BP_Professer_Base.BP_Professer_Base_C'
-- 孵蛋开始时在蛋周围环绕生成的教授数量（<=0 表示不生成）
BP_Egg_Base.ProfesserCount = 1
-- 环绕基准半径（cm）：蛋缩放为 1 时教授与蛋的水平距离
-- 实际半径 = 基准半径 × sqrt(蛋当前 Actor 缩放)
-- 用开方而不是线性：蛋放大时教授只拉开一半幅度，大蛋也不会显得离得太远
BP_Egg_Base.ProfesserRadius = 150
-- 起始角是否随机：为 true 时整个环绕随机转一个角度（每次孵蛋教授站位不同），
-- 多个教授之间仍保持等角分布、不会互相重叠；为 false 时固定从蛋的 +X 侧开始
BP_Egg_Base.ProfesserRandomAngle = true
-- 教授的 XYZ 统一缩放
BP_Egg_Base.ProfesserScale = 1
-- 朝向：BP_Professer_Base 模型的正面是蓝图的 **+Y 轴**，
-- 所以让教授面向蛋 = 让 Actor 的 +Y 指向蛋（Yaw = 环绕角 + 90）
-- 朝向修正（度）：模型正面不是蓝图 +Y 时微调；0 = 正好面向蛋
BP_Egg_Base.ProfesserYawOffset = 0

-- 体重归一化基准：孵化时间 = 稀有度基础时间 × (体重 / 该基准)
-- 必须与蛋表 Weight 的量纲一致（当前蛋表体重为百位，如 90/100）；表里填 100 的蛋孵化时间就等于稀有度配置的基础时间
BP_Egg_Base.WeightBase = 100

-- 体重随机：在「表内基准体重」上乘以一个全局浮动系数，系数取 [MinScale, MaxScale]
-- 分布偏小（大蛋稀有）：系数 = MinScale + (MaxScale - MinScale) * RandomFloat()^BiasExp，BiasExp > 1 时结果偏向 MinScale
-- 当前 MinScale = MaxScale = 1，即体重等于基准值（随机暂时关闭）
BP_Egg_Base.RandMinScale = 1.0
BP_Egg_Base.RandMaxScale = 1.0
BP_Egg_Base.RandBiasExp = 2.0

-- 携带（拾取）时蛋相对角色原点的Z偏移。
-- 角色 Actor 原点在胶囊体中心，原点上方约 130 为“头顶”高度
BP_Egg_Base.CarryOffsetZ = 100

-- 放下时蛋相对“角色脚下地面”的额外抬高：0 = 蛋原点贴地；
-- 若蛋模型的网格原点不在底部（放地上会陷进地面或仍略悬空），微调此值即可
BP_Egg_Base.DropGroundOffsetZ = 0

-- 复制属性（服务端与客户端都需要初始值）
BP_Egg_Base.EggState = BP_Egg_Base.STATE_FREE
-- 孵化总时长（秒）：服务器开始孵化时写入，客户端据此本地倒计时并打印到屏幕
BP_Egg_Base.IncubateTime = 0

-- 随机体重（仅服务端使用：决定孵化时间与宠物体型，暂不用于蛋外观缩放）
BP_Egg_Base.Weight = 1

-- 持有该蛋的玩家 Key（0 = 无人持有）；同步给客户端，用于判断“我是否已持有蛋”
BP_Egg_Base.HolderKey = 0

-- 孵化主人（领地主人）的玩家 Key（0 = 未知）；仅服务端使用，用于给孵化出的宠物记录归属
BP_Egg_Base.IncubateOwnerKey = 0

-- 生成这颗蛋的点位 Actor（仅服务端；关卡里手摆的蛋为 nil）：放下时据此判断是否传回生成点
BP_Egg_Base.EggSpawnArea = nil

-- 生成时的世界坐标（仅服务端）：在对应区域内放下时，蛋回到这个位置
BP_Egg_Base.EggSpawnLocation = nil

-- 客户端本地倒计时（秒），仅客户端标牌显示用，不参与同步
BP_Egg_Base.ClientIncubateRemain = nil

-- 孵化进度标牌当前是否可见（仅客户端；用于幂等，避免每帧重复设置组件可见性）
BP_Egg_Base.bProgressWidgetVisible = nil

-- 蛋的静态网格路径（来自蛋表 MeshPath）：换网格本身不参与网络复制，
-- 所以路径走复制属性，服务端写入后客户端在 OnRep_EggMeshPath 里各自设置一次
BP_Egg_Base.EggMeshPath = ""

-- 蛋的外观缩放（来自蛋表 Scale，XYZ 统一）：Actor 缩放同样不参与网络复制，
-- 数值走复制属性，客户端在 OnRep_EggScale 里各自应用
BP_Egg_Base.EggScale = 1

-- 网格缓存：路径 -> UStaticMesh，同一路径只 LoadObject 一次
BP_Egg_Base.MeshCache = {}

--- 引擎回调：服务端读蛋表配置并置为 Free 状态；客户端补一次网格与缩放（初始复制不一定触发 OnRep）
--- 执行端：双端可用
function BP_Egg_Base:ReceiveBeginPlay()
    BP_Egg_Base.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        self.Config = nil
        -- EggTypeID 为 0 说明是运行时生成（点位生成后才写入类型），等 InitEggType 再读配置
        if (tonumber(self.EggTypeID) or 0) > 0 then
            self:LoadConfig()
        end
        self:SetState(self.STATE_FREE)
    else
        -- 客户端：初始复制不一定会触发 OnRep，这里补一次网格与缩放（关卡里手摆的蛋靠这个）
        self:ApplyEggMesh(self.EggMeshPath)
        self:ApplyEggScale(self.EggScale)
    end

    -- 标牌默认只在孵化中显示：开局先隐藏并朝向一次相机
    -- （后加入的客户端可能一进来蛋就在孵化中，Tick 里会按同步过来的状态重新打开）
    if self:HasLocalPlayerOnThisEnd() then
        UGCActorComponentUtility.SetActorTickEnabled(self, true)
        self.bProgressWidgetVisible = nil
        self:TickIncubateWidget(0)
    end
end

--- 引擎回调：每帧驱动孵化进度标牌（朝向相机 + 倒计时 + 进度条）
--- 执行端：双端可用（无本地玩家时为空操作）
---@param DeltaTime number 帧间隔（秒）
function BP_Egg_Base:ReceiveTick(DeltaTime)
    BP_Egg_Base.SuperClass.ReceiveTick(self, DeltaTime)
    self:TickIncubateWidget(DeltaTime)
end

--- 引擎回调：销毁前清掉孵化计时器，避免到点在失效对象上生成宠物
--- 执行端：双端可用
function BP_Egg_Base:ReceiveEndPlay()
    -- 蛋在孵化途中被销毁时，必须把计时器一并清掉，否则到点会在失效对象上生成宠物
    self:StopIncubateTimer()
    self:SetHolderKey(0)
    -- 蛋在孵化途中被销毁（清场 / 重开 / 玩家离开）：围观教授必须一并清掉，不能残留在场上
    self:ClearIncubateProfessers()
    BP_Egg_Base.SuperClass.ReceiveEndPlay(self)
end

--- 声明需要网络复制的属性（服务端写、客户端收）
--- 执行端：双端可用（引擎在类注册时调用）
---@return string 复制属性名列表
function BP_Egg_Base:GetReplicatedProperties()
    return "EggState", "IncubateTime", "HolderKey", "EggMeshPath", "EggScale"
end

--- 声明本类可用的服务端 RPC（当前没有）
--- 执行端：双端可用（引擎在类注册时调用）
function BP_Egg_Base:GetAvailableServerRPCs()
    return
end

-- ⭐ 表数据 ⭐
--- 按蛋 Actor 上配置的 EggTypeID 读取蛋表配置行，并据此随机体重、设置外观
--- 执行端：仅服务端
function BP_Egg_Base:LoadConfig()
    local TableData = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(self.EggTablePath))
    if TableData == nil then
        ugcprint("[BP_Egg_Base] 加载蛋表失败: " .. self.EggTablePath)
        return
    end

    -- 蛋种的字段在结构体里由 ID 改名为 TypeID：两个名字都读，避免表资产还存着旧名时读不到
    for _, Row in pairs(TableData) do
        local RowTypeID = tonumber(Row.TypeID) or tonumber(Row.ID) or 0
        if RowTypeID == (tonumber(self.EggTypeID) or 0) then
            self.Config = Row
            break
        end
    end

    if self.Config == nil then
        ugcprint("[BP_Egg_Base] 蛋表中未找到 EggTypeID=" .. tostring(self.EggTypeID))
        return
    end

    -- 体重随机：以表内Weight为基准体重，乘一个全局浮动系数
    local BaseWeight = tonumber(self.Config.Weight) or 1
    if BaseWeight <= 0 then
        BaseWeight = 1
    end
    
    self.Weight = self:RollWeight(BaseWeight)

    -- 外观：按表里的 MeshPath 换静态网格（没配就保持蓝图默认网格）
    self:SetEggMeshPath(self.Config.MeshPath)
    -- 外观：按表里的 Scale 做 XYZ 统一缩放（没配或填 0 按 1 处理）
    self:SetEggScale(self.Config.Scale)
end

--- 运行时生成的蛋用：先写入蛋种 ID，再重新读一次表配置
--- 蛋的 BeginPlay 早于外部对 EggTypeID 的赋值，光靠 BeginPlay 里的 LoadConfig 读不到配置
--- 执行端：仅服务端
---@param EggTypeID number 蛋种 ID（蛋表的 TypeID / ID）
function BP_Egg_Base:InitEggType(EggTypeID)
    if not UGCGameSystem.IsServer() then
        return
    end

    self.EggTypeID = tonumber(EggTypeID) or 0
    self.Config = nil
    self:LoadConfig()
end

-- ⭐ 外观：按蛋表 MeshPath 换静态网格 ⭐
--- 换网格（SetStaticMesh）不参与网络复制，所以路径本身走复制属性 EggMeshPath：
--- 服务端写路径并先在本端换好，客户端收到后在 OnRep_EggMeshPath 里各自换一次
--- 规范化资源路径：表里可以直接粘编辑器复制出来的引用文本，三种写法都支持
---   1) UGCGameSystem.GetUGCResourcesFullPath('Asset/Mesh/Aote/aoteman_0.aoteman_0')
---   2) '/Game/Arts_Timeliness/CG007_GZchick/Blueprints/eggstaticmesh.eggstaticmesh'
---   3) Asset/Mesh/Aote/aoteman_0.aoteman_0（项目习惯的相对路径）
--- 带引号的一律先取出引号内的路径本体（顺带兼容 Blueprint'/Game/...' 这类带类名前缀的复制引用），
--- 再按是否以 / 开头区分：/Game/... 是和平精英目录资源、原样使用；其余按本工程资源补前缀
--- 执行端：双端可用（服务端写路径与客户端 OnRep 都走这里）
---@param Path string|nil 表里填的原始路径
---@return string|nil 规范化后的完整路径，空/无效返回 nil
local function NormalizeAssetPath(Path)
    if Path == nil then
        return nil
    end

    -- 去掉首尾空白（复制粘贴经常带空格）
    local P = string.gsub(tostring(Path), "^%s*(.-)%s*$", "%1")

    -- 复制引用文本：取引号里的路径本体，丢掉外面的表达式外壳或类名前缀
    local Quoted = string.match(P, "['\"]([^'\"]+)['\"]")
    if Quoted ~= nil then
        P = string.gsub(Quoted, "^%s*(.-)%s*$", "%1")
    end

    if P == "" or P == "None" then
        return nil
    end

    if string.sub(P, 1, 1) ~= "/" then
        P = UGCGameSystem.GetUGCResourcesFullPath(P)
    end

    return P
end

--- 写入蛋的网格路径并立即在本端换好；表里没配则什么都不做（保持蓝图默认网格）
--- 执行端：仅服务端
---@param MeshPath string|nil 蛋表 MeshPath
---@return boolean 换网格成功为 true
function BP_Egg_Base:SetEggMeshPath(MeshPath)
    if not UGCGameSystem.IsServer() then
        return false
    end

    local Path = NormalizeAssetPath(MeshPath)
    if Path == nil then
        return false
    end

    self.EggMeshPath = Path
    return self:ApplyEggMesh(Path)
end

--- 换网格（服务端/客户端都会调用）：同一路径只加载一次，换完做枢轴校正
--- 执行端：双端可用
---@param MeshPath string|nil 网格资源路径
---@return boolean 换网格成功为 true
function BP_Egg_Base:ApplyEggMesh(MeshPath)
    if self.StaticMesh == nil then
        return false
    end

    local Path = NormalizeAssetPath(MeshPath)
    if Path == nil then
        return false
    end

    local Mesh = BP_Egg_Base.MeshCache[Path]
    if Mesh == nil then
        Mesh = UGCObjectUtility.LoadObject(Path)
        if not UGCObjectUtility.IsObjectValid(Mesh) then
            ugcprint("[BP_Egg_Base] 加载蛋网格失败: " .. Path)
            return false
        end
        BP_Egg_Base.MeshCache[Path] = Mesh
    end

    self.StaticMesh:SetStaticMesh(Mesh)
    self:AlignMeshToPivot(Mesh)
    return true
end

--- 把网格的「底部中心」对到 Actor 原点
--- 蛋表里的模型来源不同，枢轴位置和基准点都不一样：不校正就会陷地/悬空、抱在头顶的位置也不对
--- 只调网格组件的相对位置，Actor 位置公式（CarryOffsetZ / DropGroundOffsetZ）保持原有语义
--- 执行端：双端可用
---@param Mesh UStaticMesh 已换上的静态网格
---@return boolean 校正成功为 true
function BP_Egg_Base:AlignMeshToPivot(Mesh)
    if self.StaticMesh == nil then
        return false
    end

    local Box = Mesh:GetBoundingBox()
    if Box == nil or Box.Min == nil or Box.Max == nil then
        ugcprint("[BP_Egg_Base] 取不到网格包围盒，跳过枢轴校正")
        return false
    end

    local OffsetX = -(Box.Min.X + Box.Max.X) * 0.5
    local OffsetY = -(Box.Min.Y + Box.Max.Y) * 0.5
    local OffsetZ = -Box.Min.Z

    self.StaticMesh:K2_SetRelativeLocation(Vector.New(OffsetX, OffsetY, OffsetZ), false, nil, true)
    return true
end

--- 网格路径同步过来后换网格
--- 执行端：仅客户端（复制属性回调）
function BP_Egg_Base:OnRep_EggMeshPath()
    self:ApplyEggMesh(self.EggMeshPath)
end

-- ⭐ 外观缩放：按蛋表 Scale 做 XYZ 统一缩放 ⭐

--- 写入蛋的缩放值并立即在本端生效；表里没配或填了 0/负数按 1 处理
--- （缩放 0 会让蛋隐形、碰撞也退化，不能照搬）
--- 执行端：仅服务端
---@param Scale number 蛋表 Scale
---@return boolean 恒为 true
function BP_Egg_Base:SetEggScale(Scale)
    if not UGCGameSystem.IsServer() then
        return false
    end

    local S = tonumber(Scale)
    if S == nil or S <= 0 then
        S = 1
    end

    self.EggScale = S
    self:ApplyEggScale(S)

    ugcprint("[BP_Egg_Base] 蛋外观缩放 Scale=" .. tostring(S)
        .. " EggTypeID=" .. tostring(self.EggTypeID))

    return true
end

--- 应用 XYZ 统一缩放（服务端/客户端都会调用）
--- 用 Actor 缩放而不是网格组件的相对缩放：Actor 缩放会连带缩放网格的相对偏移，
--- 这样 AlignMeshToPivot 的「底部对齐原点」在任意缩放下依然成立
--- 执行端：双端可用
---@param Scale number 缩放值（非正按 1 处理）
---@return boolean 恒为 true
function BP_Egg_Base:ApplyEggScale(Scale)
    local S = tonumber(Scale)
    if S == nil or S <= 0 then
        S = 1
    end

    self:SetActorScale3D(Vector.New(S, S, S))
    return true
end

--- 缩放值同步过来后应用
--- 执行端：仅客户端（复制属性回调）
function BP_Egg_Base:OnRep_EggScale()
    self:ApplyEggScale(self.EggScale)
end

--- 在基准体重上随机一个浮动系数：系数 = MinScale + (MaxScale - MinScale) * RandomFloat()^BiasExp
--- BiasExp > 1 时结果偏向 MinScale，即偏小、大蛋稀有
--- 执行端：仅服务端（读表配置时调用）
---@param BaseWeight number 表内基准体重
---@return number 随机后的体重
function BP_Egg_Base:RollWeight(BaseWeight)
    local MinScale = tonumber(self.RandMinScale) or 1
    local MaxScale = tonumber(self.RandMaxScale) or 1
    if MaxScale < MinScale then
        MaxScale = MinScale
    end

    local BiasExp = tonumber(self.RandBiasExp) or 1
    if BiasExp < 1 then
        BiasExp = 1
    end

    local T = UGCMathUtility.RandomFloat() ^ BiasExp
    local Factor = MinScale + (MaxScale - MinScale) * T

    return BaseWeight * Factor
end

--- 取该蛋所属稀有度配置行（按蛋配置里的 Rarity 匹配稀有度表）
--- 执行端：双端可用（当前仅服务端读表时调用）
---@return table|nil 稀有度配置行，取不到返回 nil
function BP_Egg_Base:GetRarityRow()
    if self.Config == nil then
        return nil
    end

    local RarityTable = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(self.RarityTablePath))
    if RarityTable == nil then
        return nil
    end

    for _, Row in pairs(RarityTable) do
        if tostring(Row.Rarity) == tostring(self.Config.Rarity) then
            return Row
        end
    end

    return nil
end

-- ⭐ 状态 ⭐
--- 切换蛋状态（Free / Held / Incubating），状态是同步属性，客户端会自动收到
--- 执行端：仅服务端
---@param NewState number 目标状态（STATE_FREE / STATE_HELD / STATE_INCUBATING）
function BP_Egg_Base:SetState(NewState)
    if not UGCGameSystem.IsServer() then
        return
    end

    self.EggState = NewState
    ugcprint("[BP_Egg_Base] EggTypeID=" .. tostring(self.EggTypeID) .. " 状态切换为 " .. tostring(NewState))
end

--- 蛋是否处于 Free 状态（在地上，任何玩家可拾取）
--- 执行端：双端可用
---@return boolean 是 Free 为 true
function BP_Egg_Base:IsFree()
    return self.EggState == self.STATE_FREE
end

--- 蛋是否处于 Held 状态（被玩家持有）
--- 执行端：双端可用
---@return boolean 是 Held 为 true
function BP_Egg_Base:IsHeld()
    return self.EggState == self.STATE_HELD
end

--- 蛋是否处于 Incubating 状态（孵化中，放下后不可取回）
--- 执行端：双端可用
---@return boolean 孵化中为 true
function BP_Egg_Base:IsIncubating()
    return self.EggState == self.STATE_INCUBATING
end

-- ⭐ 属性同步回调 ⭐
--- 蛋状态同步到客户端后的回调（当前只打日志）
--- 执行端：仅客户端（复制属性回调）
function BP_Egg_Base:OnRep_EggState()
    ugcprint("[BP_Egg_Base] OnRep_EggState " .. tostring(self.EggState))
end

--- 孵化总时长同步到客户端：作为客户端本地倒计时的起点
--- 执行端：仅客户端（复制属性回调）
function BP_Egg_Base:OnRep_IncubateTime()
    self.ClientIncubateRemain = tonumber(self.IncubateTime) or 0
end

--- 持有者变更回调（客户端用于抑制描边，无需额外表现）
--- 执行端：仅客户端（复制属性回调）
function BP_Egg_Base:OnRep_HolderKey()

end

--- 是否被指定玩家持有
--- 执行端：双端可用
---@param PlayerKey number 玩家 PlayerKey
---@return boolean 被该玩家持有为 true
function BP_Egg_Base:IsHeldByKey(PlayerKey)
    local Holder = tonumber(self.HolderKey) or 0

    return Holder ~= 0 and Holder == tonumber(PlayerKey)
end

--- 是否已被某玩家占用（有持有者）；用于拾取判定的加固
--- 执行端：双端可用
---@return boolean 有持有者为 true
function BP_Egg_Base:IsOccupied()
    return (tonumber(self.HolderKey) or 0) ~= 0
end

-- ⭐ 孵化进度标牌（Widget 组件，世界空间；仅客户端表现）⭐
-- 组件上挂的 UI 是 BPWidget_AuthenticateProgress：倒计时文本 + 孵化进度条
-- 显示条件：**孵化中** 且 **本地玩家角色离蛋足够近**（WidgetShowDistance）；其余情况一律隐藏整个 Widget 组件
-- 朝向与 BP_Professer_Base 一致：Widget 组件的 **+X 轴** 指向本地玩家相机（完整 LookAt，含俯仰）
-- 遮挡处理：标牌每帧沿「标牌→相机」方向前移到蛋包围球之外（前移量由蛋网格包围球半径决定），
-- 并按距离比反向缩放，保证屏幕上的大小与位置不变——这样蛋本体永远挡不住标牌
-- 缩放：Widget 组件继承蛋的 Actor 缩放会让标牌被拉伸发糊，所以每帧把世界缩放钉死为 WidgetWorldScale

-- 标牌只在本地玩家**角色**距蛋这个距离（cm）内显示（按角色算，拉远视角不影响）
BP_Egg_Base.WidgetShowDistance = 800
-- 标牌前移后与蛋包围球之间额外保留的余量（cm）
BP_Egg_Base.WidgetPushMargin = 10
-- 前移量上限占「标牌→相机」距离的比例：留出余量，避免相机贴脸时标牌被推到相机近裁面里
BP_Egg_Base.WidgetPushMaxRatio = 0.9
-- 标牌的固定世界缩放：每帧把 Widget 组件的世界缩放钉死为这个值（再乘前移距离比），
-- 与蛋的 Actor 缩放解耦——否则蛋放大时标牌跟着被拉伸，渲染目标被放大就会发糊
BP_Egg_Base.WidgetWorldScale = 1
-- 上一帧对 Widget 组件施加的世界位移（仅客户端）：下一帧据此还原原始位置，避免累加漂移
BP_Egg_Base.WidgetLastPush = nil

--- 本端是否存在本地玩家
--- 不能简单按 IsServer() 早退：蛋由服务端 SpawnActor 生成，Listen Server 主机上 IsServer() 为真，
--- 早退会让主机玩家看不到标牌；纯 DS 则确实没有本地玩家，可以跳过
--- 执行端：双端可用
---@return boolean 本端有本地玩家为 true
function BP_Egg_Base:HasLocalPlayerOnThisEnd()
    if not UGCGameSystem.IsServer() then
        return true
    end

    -- 服务端不能调 GetLocalPlayerController（客户端专属，会刷 API 环境错误警告）：
    -- 遍历所有 PC，找 Listen Server 主机自己的那个
    local Controllers = UGCGameSystem.GetAllPlayerController()
    if Controllers == nil then
        return false
    end

    for _, Controller in ipairs(Controllers) do
        if UE.IsValid(Controller) and UGCPlayerControllerSystem.IsLocalController(Controller) then
            return true
        end
    end

    return false
end

--- 取本端本地玩家的 PlayerController（双端可用）
--- ⚠️ 不能用 UGCGameSystem.GetLocalPlayerController：那是**客户端专属**，服务端路径调用会刷 API 环境错误警告
--- 统一遍历所有 PC 找 IsLocalController 的那个：客户端只有一个 PC，服务端（Listen Server）能找到主机自己的
--- 执行端：双端可用
---@return PlayerController|nil 本地玩家的 PC；本端没有本地玩家时返回 nil
function BP_Egg_Base:GetLocalController()
    local Controllers = UGCGameSystem.GetAllPlayerController()
    if Controllers == nil then
        return nil
    end

    for _, Controller in ipairs(Controllers) do
        if UE.IsValid(Controller) and UGCPlayerControllerSystem.IsLocalController(Controller) then
            return Controller
        end
    end

    return nil
end

--- 取本地玩家相机的世界位置
--- 执行端：双端可用（无本地玩家或相机未就绪时返回 nil）
---@return Vector|nil 相机位置
function BP_Egg_Base:GetLocalCameraLocation()
    local Controller = self:GetLocalController()
    if not UE.IsValid(Controller) then
        return nil
    end
    local Camera = Controller.PlayerCameraManager
    if not UE.IsValid(Camera) then
        return nil
    end

    return Camera:GetCameraLocation()
end

--- 取本地玩家角色（Pawn）的世界位置
--- ⚠️ 不用 UGCGameSystem.GetLocalPlayerPawn（客户端专属）：改由本地 PC 取 PlayerKey 再查 Pawn，双端都可用
--- 执行端：双端可用（无本地玩家 / 角色无效时返回 nil）
---@return Vector|nil 角色位置
function BP_Egg_Base:GetLocalPawnLocation()
    local Controller = self:GetLocalController()
    if not UE.IsValid(Controller) then
        return nil
    end

    local PlayerKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerController(Controller)) or 0
    if PlayerKey <= 0 then
        return nil
    end

    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(PlayerKey)
    if not UE.IsValid(Pawn) then
        return nil
    end

    return UGCActorComponentUtility.GetActorLocation(Pawn)
end

--- 本地玩家角色是否离蛋足够近（标牌的显示条件之一）
--- 用**角色**而不是相机判定：第三人称把视角拉远时角色仍站在蛋旁，标牌不该因此消失
--- 执行端：双端可用（无本地玩家时为 false）
---@return boolean 在显示距离内为 true
function BP_Egg_Base:IsLocalPawnNearEgg()
    local PawnLocation = self:GetLocalPawnLocation()
    if PawnLocation == nil then
        return false
    end

    local EggLocation = UGCActorComponentUtility.GetActorLocation(self)
    if EggLocation == nil then
        return false
    end

    local DX = PawnLocation.X - EggLocation.X
    local DY = PawnLocation.Y - EggLocation.Y
    local DZ = PawnLocation.Z - EggLocation.Z
    local MaxDistance = tonumber(self.WidgetShowDistance) or 800

    return (DX * DX + DY * DY + DZ * DZ) <= (MaxDistance * MaxDistance)
end

--- 让 Widget 组件的 +X 轴指向本地玩家相机
--- 执行端：双端可用（无本地玩家的纯 DS 早退；朝向只是本地表现，不影响同步）
---@param CameraLocation Vector 相机位置
function BP_Egg_Base:FaceLocalCamera(CameraLocation)
    if not UE.IsValid(self.Widget) then
        return
    end
    if CameraLocation == nil then
        return
    end

    local Location = self.Widget:K2_GetComponentLocation()
    if Location == nil then
        return
    end

    local DX = CameraLocation.X - Location.X
    local DY = CameraLocation.Y - Location.Y
    local DZ = CameraLocation.Z - Location.Z

    -- 相机与标牌几乎重合：方向无意义，跳过
    if DX * DX + DY * DY + DZ * DZ < 1 then
        return
    end
    -- 相机几乎在标牌正上方/正下方：+X 与世界 Z 平行，MakeRotFromXZ 定不出稳定的 Z 轴，
    -- 跳过本次更新，保留上一帧朝向（否则标牌会随机翻转）
    if DX * DX + DY * DY < 1 then
        return
    end

    -- MakeRotFromXZ：X 轴精确保持（= 标牌正面指向相机的方向），Z 轴给世界上方向并由引擎微调保持正交，
    -- 这样标牌在完整 LookAt 的同时不会绕视线滚转
    local Rotation = UGCMathUtility.MakeRotFromXZ(Vector.New(DX, DY, DZ), Vector.New(0, 0, 1))
    -- 只改组件的世界旋转，不动 Actor：蛋本体朝向不受影响
    self.Widget:K2_SetWorldRotation(Rotation, false, nil, false)
end

--- 取蛋网格的世界包围球：中心与半径（半径取包围盒半对角线，偏保守，保证不会漏判）
--- 执行端：双端可用
---@return Vector|nil 包围球中心；取不到网格时返回 nil
---@return number 包围球半径（cm）
function BP_Egg_Base:GetEggBoundingSphere()
    if not UE.IsValid(self.StaticMesh) then
        return nil, 0
    end

    -- GetBoundsOirgin / GetBoundsBoxExtent 返回的是组件世界空间包围盒（含 Actor 缩放）
    local Center = self.StaticMesh:GetBoundsOirgin()
    local Extent = self.StaticMesh:GetBoundsBoxExtent()
    if Center == nil or Extent == nil then
        return nil, 0
    end

    local Radius = math.sqrt(Extent.X * Extent.X + Extent.Y * Extent.Y + Extent.Z * Extent.Z)

    return Center, Radius
end

--- 把标牌沿「标牌→相机」方向前移到蛋包围球之外，并按距离比反向缩放
--- 沿相机视线前移不会改变屏幕上的投影位置，乘以 (原距离 - 前移量) / 原距离 的缩放则保持屏幕上大小不变，
--- 所以视觉上标牌纹丝不动，只是永远画在蛋网格前面
--- 前移量按「上一帧前移量」做差值还原，因此蛋被移动 / 缩放时标牌能自动跟上，不会漂移
--- 执行端：双端可用（无本地玩家时为空操作）
---@param CameraLocation Vector 相机位置
function BP_Egg_Base:PushWidgetInFrontOfEgg(CameraLocation)
    if not UE.IsValid(self.Widget) then
        return
    end
    if CameraLocation == nil then
        return
    end

    local CurrentLocation = self.Widget:K2_GetComponentLocation()
    if CurrentLocation == nil then
        return
    end

    -- 还原未前移时的原始位置：组件当前位置已含上一帧的前移量，减掉才是原始位置
    local LastPush = self.WidgetLastPush
    local BaseX, BaseY, BaseZ = CurrentLocation.X, CurrentLocation.Y, CurrentLocation.Z
    if LastPush ~= nil then
        BaseX = BaseX - LastPush.X
        BaseY = BaseY - LastPush.Y
        BaseZ = BaseZ - LastPush.Z
    end

    local DX = CameraLocation.X - BaseX
    local DY = CameraLocation.Y - BaseY
    local DZ = CameraLocation.Z - BaseZ
    local Distance = math.sqrt(DX * DX + DY * DY + DZ * DZ)
    if Distance < 1 then
        return
    end

    -- 目标：标牌到相机的距离 ≤ 相机到蛋包围球表面的距离（减余量），
    -- 这样沿视线方向上标牌一定比蛋的任何一点都更靠近相机
    local Push = 0
    local Center, Radius = self:GetEggBoundingSphere()
    if Center ~= nil then
        local CX = CameraLocation.X - Center.X
        local CY = CameraLocation.Y - Center.Y
        local CZ = CameraLocation.Z - Center.Z
        local DistanceToCenter = math.sqrt(CX * CX + CY * CY + CZ * CZ)
        local TargetDistance = DistanceToCenter - Radius - (tonumber(self.WidgetPushMargin) or 0)
        Push = Distance - TargetDistance
    end

    -- 上限：相机贴脸时不把标牌推到近裁面里
    local MaxPush = Distance * (tonumber(self.WidgetPushMaxRatio) or 0.9)
    if Push > MaxPush then
        Push = MaxPush
    end
    if Push < 0 then
        Push = 0
    end

    local InverseDistance = 1 / Distance
    local PushX = DX * InverseDistance * Push
    local PushY = DY * InverseDistance * Push
    local PushZ = DZ * InverseDistance * Push

    self.Widget:K2_SetWorldLocation(Vector.New(BaseX + PushX, BaseY + PushY, BaseZ + PushZ), false, nil, false)
    self.WidgetLastPush = { X = PushX, Y = PushY, Z = PushZ }

    -- 缩放：直接写**绝对世界缩放**，不读组件当前缩放
    -- Widget 组件挂在蛋 Actor 上，会继承蛋的 Actor 缩放 → 蛋放大时标牌被一起拉伸，渲染目标被放大所以发糊
    -- 这里每帧把世界缩放钉死为「固定基准 × 前移距离比」，与蛋的缩放彻底解耦
    -- 距离比的作用：沿视线前移后按比例缩小，屏幕上的大小保持不变
    local BaseScale = tonumber(self.WidgetWorldScale) or 1
    local Factor = (Distance - Push) / Distance
    local Scale = BaseScale * Factor
    self.Widget:SetWorldScale3D(Vector.New(Scale, Scale, Scale))
end

--- 显示/隐藏孵化进度标牌（幂等：状态没变不重复设置）
--- 执行端：双端可用（无本地玩家时为空操作）
---@param bVisible boolean true = 显示标牌
function BP_Egg_Base:SetProgressWidgetVisible(bVisible)
    if not self:HasLocalPlayerOnThisEnd() then
        return
    end
    if not UE.IsValid(self.Widget) then
        return
    end
    if self.bProgressWidgetVisible == bVisible then
        return
    end

    self.bProgressWidgetVisible = bVisible
    UGCActorComponentUtility.SetComponentVisible(self.Widget, bVisible)
end

--- 把剩余时间与总时长推给标牌 UI（BPWidget_AuthenticateProgress:SetIncubateProgress）
--- 执行端：仅客户端（读 Widget 组件承载的控件实例）
---@param Remain number 剩余秒数
---@param Total number 孵化总时长（秒）
function BP_Egg_Base:RefreshProgressWidget(Remain, Total)
    if not UE.IsValid(self.Widget) then
        return
    end

    local UserWidget = UGCWidgetUtility.GetWidgetComponentUserWidget(self.Widget)
    if not UE.IsValid(UserWidget) then
        return
    end

    -- 展示逻辑（进度条填充、倒计时文本格式）都在 UI 侧，这里只推数值
    UserWidget:SetIncubateProgress(Remain, Total)
end

--- 每帧驱动孵化进度标牌
--- 倒计时在孵化中**始终推进**（与是否显示无关），所以玩家走近时看到的剩余时间是准的；
--- 显示条件 = 孵化中 且 本地玩家**角色**在 WidgetShowDistance 内，其余情况隐藏整个 Widget 组件
--- 执行端：双端可用（无本地玩家时为空操作）
---@param DeltaTime number 帧间隔（秒）
function BP_Egg_Base:TickIncubateWidget(DeltaTime)
    if not self:HasLocalPlayerOnThisEnd() then
        return
    end

    if self.EggState ~= self.STATE_INCUBATING then
        self.ClientIncubateRemain = nil
        self:SetProgressWidgetVisible(false)

        return
    end

    if self.ClientIncubateRemain == nil then
        -- 孵化总时长可能晚于状态同步过来，还没有就先不显示（倒计时也还没法起算）
        local Total = tonumber(self.IncubateTime) or 0
        if Total <= 0 then
            self:SetProgressWidgetVisible(false)

            return
        end
        self.ClientIncubateRemain = Total
    end

    self.ClientIncubateRemain = self.ClientIncubateRemain - (tonumber(DeltaTime) or 0)
    if self.ClientIncubateRemain < 0 then
        self.ClientIncubateRemain = 0
    end

    -- 距离判定：角色离得远就隐藏，不做朝向与内容刷新（省开销）
    if not self:IsLocalPawnNearEgg() then
        self:SetProgressWidgetVisible(false)

        return
    end

    local CameraLocation = self:GetLocalCameraLocation()
    self:SetProgressWidgetVisible(true)
    self:PushWidgetInFrontOfEgg(CameraLocation)
    self:FaceLocalCamera(CameraLocation)
    self:RefreshProgressWidget(self.ClientIncubateRemain, tonumber(self.IncubateTime) or 0)
end

-- ⭐ 拾取/放下（仅服务端） ⭐
-- 在写入实际持有者后，通知涉及的两个玩家重新读取宝物持有状态。
function BP_Egg_Base:SetHolderKey(NewHolderKey)
    if not UGCGameSystem.IsServer() then return end
    local PreviousHolderKey = tonumber(self.HolderKey) or 0
    if PreviousHolderKey == NewHolderKey then return end
    self.HolderKey = NewHolderKey
    for _, PlayerKey in ipairs({PreviousHolderKey, NewHolderKey}) do
        if PlayerKey > 0 then
            local Controller = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
            if UE.IsValid(Controller) and Controller.RefreshGuardianArrowOwnership then
                Controller:RefreshGuardianArrowOwnership()
            end
        end
    end
end

--- 被玩家拾取：蛋附着到玩家身上（头顶携带），进入 Held 状态
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn 拾取者
---@return boolean 拾取成功为 true
function BP_Egg_Base:PickUpByPawn(Pawn)
    if not UGCGameSystem.IsServer() then
        return false
    end

    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return false
    end

    if not self:IsFree() or self:IsOccupied() then
        return false
    end

    -- 先解析持有者 Key：取不到就不进入 Held，
    -- 否则会留下「状态是 Held、HolderKey 还是 0」的死蛋——谁都拾不起来
    local HolderKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)) or 0
    if HolderKey == 0 then
        ugcprint("[BP_Egg_Base] 拾取失败：取不到拾取者的 PlayerKey")
        return false
    end

    -- 附着到玩家，并把蛋摆到头顶位置
    UGCActorComponentUtility.AttachToActor(self, Pawn, 0, 0, 0, "")
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc then
        UGCActorComponentUtility.SetActorLocation(self, Vector.New(PawnLoc.X, PawnLoc.Y, PawnLoc.Z + (tonumber(self.CarryOffsetZ) or 100)))
    end

    self:SetHolderKey(HolderKey)
    self:SetState(self.STATE_HELD)

    return true
end

--- 放下蛋：脱离携带并贴到角色脚下的地面，回到 Free 状态
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn 放下者（无效时只脱离携带，不改位置）
---@param bSkipSettle boolean|nil 为 true 时不结算落点（孵化流程用，蛋留在玩家脚下）
function BP_Egg_Base:DropByPawn(Pawn, bSkipSettle)
    if not UGCGameSystem.IsServer() then
        return
    end

    -- 孵化中的蛋不能被放下逻辑打回 Free：否则会被别人拾走，而孵化计时器还在跑，
    -- 到点照样生成宠物并把蛋销毁（玩家手里的蛋凭空消失）
    if self:IsIncubating() then
        ugcprint("[BP_Egg_Base] 孵化中的蛋不能放下")
        return
    end

    local Root = UGCActorComponentUtility.GetRootComponent(self)
    if Root then
        UGCActorComponentUtility.DetachFromParent(Root, true, false)
    end

    if Pawn then
        local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
        if PawnLoc then
            -- 角色原点在胶囊体中心，减去站立半高得到脚下地面高度
            local HalfHeight = UGCPawnAttrSystem.GetStandHalfHeight(Pawn) or 88
            local GroundZ = PawnLoc.Z - HalfHeight + (tonumber(self.DropGroundOffsetZ) or 0)
            UGCActorComponentUtility.SetActorLocation(self, Vector.New(PawnLoc.X, PawnLoc.Y, GroundZ))
        end
    end

    self:SetHolderKey(0)
    self:SetState(self.STATE_FREE)

    -- 落点结算：在「AreaID 对应的区域」内放下 → 传回原生成点；区域外留在原地
    -- 关卡里手摆的蛋没有生成点，SettleDroppedEgg 会直接跳过
    if not bSkipSettle then
        self:SettleDroppedEgg()
    end
end

-- ⭐ 落点结算（唯一对外接口，仅服务端）⭐
--- 由「生成这颗蛋的点位」决定落点：
---   落点在 AreaID 对应的区域盒内 → 传回原生成点；否则留在原地
--- 不是点位生成的蛋（没有 EggSpawnArea）直接返回 false，不改动位置
--- 普通放下 / 死亡掉落都会自动走到这里；其他玩法需要重算时也可直接调
--- 执行端：仅服务端
---@return boolean 已传回生成点为 true
function BP_Egg_Base:SettleDroppedEgg()
    if not UGCGameSystem.IsServer() then
        return false
    end

    local SpawnArea = self.EggSpawnArea
    if SpawnArea == nil or not UGCObjectUtility.IsObjectValid(SpawnArea) then
        return false
    end

    return SpawnArea:ResolveDroppedEgg(self) == true
end

--- 就地释放：脱离携带、清空持有者并回到 Free 状态（保持在当前位置）
--- 用于持有者异常离开（掉线/PC 销毁）且没有可用 Pawn 落脚的情形，避免蛋被“幽灵持有”而无人可拾
--- 落点同样按区域结算，按脱离附着时的当前坐标判（没有 Pawn 可落脚，不贴地面）
--- 执行端：仅服务端
function BP_Egg_Base:ReleaseInPlace()
    if not UGCGameSystem.IsServer() then
        return
    end

    if not self:IsHeld() then
        return
    end

    local Root = UGCActorComponentUtility.GetRootComponent(self)
    if Root then
        UGCActorComponentUtility.DetachFromParent(Root, true, false)
    end

    self:SetHolderKey(0)
    self:SetState(self.STATE_FREE)

    -- 落点结算：同区域回生成点，跨区域留原地
    self:SettleDroppedEgg()
end

-- ⭐ 孵蛋围观教授（仅服务端）：孵化开始时在蛋周围环绕生成，孵化结束/蛋销毁时清理 ⭐
--- 教授蓝图类（缓存一次，避免每次 LoadClass）
--- 执行端：仅服务端
---@return UClass|nil 加载失败返回 nil
function BP_Egg_Base:GetProfesserClass()
    if self.ProfesserClass ~= nil then
        return self.ProfesserClass
    end

    self.ProfesserClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.ProfesserClassPath))
    if self.ProfesserClass == nil then
        ugcprint("[BP_Egg_Base] 加载教授类失败: " .. tostring(self.ProfesserClassPath))
    end

    return self.ProfesserClass
end

--- 清掉本蛋已生成的围观教授（孵化完成、蛋被销毁时调用，幂等）
--- 执行端：仅服务端
function BP_Egg_Base:ClearIncubateProfessers()
    if not UGCGameSystem.IsServer() then
        return
    end

    local List = self.SpawnedProfessers
    self.SpawnedProfessers = nil
    if List == nil then
        return
    end

    for _, Actor in ipairs(List) do
        if UGCObjectUtility.IsObjectValid(Actor) then
            UGCActorComponentUtility.DestroyActor(Actor)
        end
    end
end

--- 孵化开始时在蛋周围环绕生成教授：等角度分布、与蛋同高、每个都面向蛋（模型正面 = 蓝图 +Y）
--- 环绕半径 = ProfesserRadius × sqrt(蛋当前 Actor 缩放)（开方衰减，大蛋不会离得太远）；教授自身缩放不跟蛋变
--- 起始角随机（ProfesserRandomAngle）：每次孵蛋教授站位不同，多个教授之间仍等角不重叠
--- 重复调用会先清掉上一轮的教授，不会越叠越多
--- 执行端：仅服务端
function BP_Egg_Base:SpawnIncubateProfessers()
    if not UGCGameSystem.IsServer() then
        return
    end

    self:ClearIncubateProfessers()

    local Count = math.floor(tonumber(self.ProfesserCount) or 0)
    if Count <= 0 then
        return
    end

    local ProfesserClass = self:GetProfesserClass()
    if ProfesserClass == nil then
        return
    end

    local EggLoc = UGCActorComponentUtility.GetActorLocation(self)
    if EggLoc == nil then
        ugcprint("[BP_Egg_Base] 取不到蛋的位置，跳过生成围观教授")
        return
    end

    -- 蛋的实际缩放：优先读 Actor 缩放（关卡里手摆的蛋可能直接在编辑器里缩放过，EggScale 属性反映不出来），
    -- 读不到再退回 EggScale 属性；非正值一律按 1 处理（缩放 0 会让教授全部贴在蛋上）
    local EggScale = 1
    local ActorScale = UGCActorComponentUtility.GetActorScale(self)
    if ActorScale ~= nil and tonumber(ActorScale.X) ~= nil and tonumber(ActorScale.X) > 0 then
        EggScale = tonumber(ActorScale.X)
    elseif tonumber(self.EggScale) ~= nil and tonumber(self.EggScale) > 0 then
        EggScale = tonumber(self.EggScale)
    end

    -- 开方衰减：蛋缩放 1 → 基准半径；蛋缩放 4 → 只拉开到 2 倍（而不是 4 倍）
    local Radius = (tonumber(self.ProfesserRadius) or 200) * math.sqrt(EggScale)
    -- 教授自身缩放不跟蛋变：他们是围观者，体型固定
    local Scale = tonumber(self.ProfesserScale) or 1
    local YawOffset = tonumber(self.ProfesserYawOffset) or 0
    -- 随机起始角：不加的话 Count=1 时 Angle 恒为 0，教授每次都落在蛋的 +X 侧同一位置
    local BaseAngle = 0
    if self.ProfesserRandomAngle then
        BaseAngle = (tonumber(UGCMathUtility.RandomFloat()) or 0) * 2 * math.pi
    end
    local Spawned = {}

    for i = 1, Count do
        local Angle = BaseAngle + (i - 1) * (2 * math.pi / Count)
        local OffsetX = math.cos(Angle) * Radius
        local OffsetY = math.sin(Angle) * Radius
        local Loc = Vector.New(EggLoc.X + OffsetX, EggLoc.Y + OffsetY, EggLoc.Z)
        -- 朝向蛋：模型正面是蓝图 +Y，Actor 的 +Y 在世界中的方向为 (-sinθ, cosθ)，
        -- 令其等于指回蛋的 (-cosA, -sinA) → θ = A + 90°
        local Yaw = math.deg(Angle) + 90 + YawOffset
        local Actor = UGCActorComponentUtility.SpawnActor(UGCGameSystem.GetGameState(), ProfesserClass, Loc,
            -- ⚠️ 不用 Rotator.New(位置参数)：其实际参数顺序与库注释不一致，
            -- Yaw 放第三位会落到 Roll 上（教授会头朝下插进地里），改用具名字段构造
            { Roll = 0, Pitch = 0, Yaw = Yaw }, Vector.New(Scale, Scale, Scale), nil)
        if Actor ~= nil then
            table.insert(Spawned, Actor)
        end
    end

    self.SpawnedProfessers = Spawned
    ugcprint(string.format("[BP_Egg_Base] 孵蛋围观教授已生成 数量=%d/%d 蛋缩放=%.2f 半径=%.1f 起始角=%.1f°",
        #Spawned, Count, EggScale, Radius, math.deg(BaseAngle)))
end

-- ⭐ 孵化（仅服务端） ⭐
--- 由「在自家领地内放下蛋」触发（GM 指令为绕过领地限制的测试手段）
--- 开始孵化并起一个一次性计时器，到点生成宠物
--- 执行端：仅服务端
---@param OwnerKey number 孵化主人（领地主人）的玩家 Key，用于给宠物记录归属
function BP_Egg_Base:StartIncubate(OwnerKey)
    if not UGCGameSystem.IsServer() then
        return
    end

    if self:IsIncubating() then
        return
    end

    self.IncubateOwnerKey = tonumber(OwnerKey) or 0
    self:SetState(self.STATE_INCUBATING)
    local IncubateTime = self:CalcIncubateTime()
    self.IncubateTime = IncubateTime   -- 同步给客户端做倒计时显示
    ugcprint("[BP_Egg_Base] 开始孵化，孵化时间=" .. tostring(IncubateTime) .. " 秒，OwnerKey=" .. tostring(self.IncubateOwnerKey))
    self:StopIncubateTimer()
    self.IncubateTimerHandle = UGCTimerUtility.CreateLuaTimer(IncubateTime, function()
        self.IncubateTimerHandle = nil   -- 一次性定时器已执行完，句柄作废（回调里不再 Remove 自己）
        self:FinishIncubate()
    end, false)

    -- 孵化开始：在蛋周围环绕生成围观教授
    self:SpawnIncubateProfessers()
end

--- 停止孵化计时器（蛋销毁、或重复开始孵化前调用）
--- 执行端：双端可用（计时器只在服务端创建，客户端调用为空操作）
function BP_Egg_Base:StopIncubateTimer()
    if self.IncubateTimerHandle ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.IncubateTimerHandle)
        self.IncubateTimerHandle = nil
    end
end

--- 孵化时间 = 稀有度基础时间 × (随机体重 / 体重基准)
--- 执行端：仅服务端
---@return number 孵化总时长（秒）
function BP_Egg_Base:CalcIncubateTime()
    local Weight = tonumber(self.Weight) or 1
    local RarityRow = self:GetRarityRow()
    local BaseTime = tonumber(RarityRow and RarityRow.BaseIncubateTime) or 10

    return BaseTime * (Weight / (tonumber(self.WeightBase) or 1))
end

--- 宠物体型 = 随机体重 × 稀有度体型系数
--- 执行端：仅服务端
---@return number 宠物的 XYZ 统一缩放
function BP_Egg_Base:CalcPetScale()
    local Weight = tonumber(self.Weight) or 1
    local RarityRow = self:GetRarityRow()
    local Coef = tonumber(RarityRow and RarityRow.PetSizeCoef) or 1

    return Weight * Coef
end

--- 孵化到点：停计时器、生成宠物并销毁蛋（蛋已失效时只清理不生成）
--- 执行端：仅服务端
function BP_Egg_Base:FinishIncubate()
    if not UGCGameSystem.IsServer() then
        return
    end

    -- 蛋可能在孵化期间已被销毁（清场 / 重开）：对象失效时不再生成宠物
    if not UGCObjectUtility.IsObjectValid(self) then
        self:StopIncubateTimer()
        self:ClearIncubateProfessers()
        ugcprint("[BP_Egg_Base] 孵化结束时蛋已失效，跳过生成宠物")
        return
    end

    self:StopIncubateTimer()
    self:ClearIncubateProfessers()
    self:SpawnPet()
    UGCActorComponentUtility.DestroyActor(self)
end

--- 生成宠物（占位 BP，路径由蛋表 PetClass 指定，后补造型时改表即可），并写入归属 OwnerKey
--- 执行端：仅服务端
function BP_Egg_Base:SpawnPet()
    if self.Config == nil then
        ugcprint("[BP_Egg_Base] 没有蛋配置，无法生成宠物 EggTypeID=" .. tostring(self.EggTypeID))
        return
    end

    local PetClass = self.Config.PetClass
    if PetClass == nil then
        ugcprint("[BP_Egg_Base] 加载宠物类失败: " .. tostring(PetClass))
        
        return
    end

    local Loc = UGCActorComponentUtility.GetActorLocation(self)
    local Scale = self:CalcPetScale()
    local Pet = UGCActorComponentUtility.SpawnActor(UGCGameSystem.GetGameState(), PetClass, Loc, Rotator.New(0, 0, 0), Vector.New(Scale, Scale, Scale), nil)
    -- 记录宠物归属：孵化主人（领地主人）的玩家 Key
    if Pet ~= nil then
        Pet.OwnerKey = tonumber(self.IncubateOwnerKey) or 0
    end

    ugcprint("[BP_Egg_Base] 孵化完成，生成宠物 Scale=" .. tostring(Scale) .. " OwnerKey=" .. tostring(self.IncubateOwnerKey) .. " Pet=" .. tostring(Pet))
end

return BP_Egg_Base
