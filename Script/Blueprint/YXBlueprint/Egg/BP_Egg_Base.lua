---@class BP_Egg_Base_C:AActor
---@field Camera UCameraComponent
---@field ShakeAnim UActorSequenceComponent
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
--   Hatched(3)    孵化完成，围观教授立即消失、蛋留在原地；孵化主人靠近点「完成鉴定」
--                 才兑现成宠物（蛋此时不可拾取、不可再次孵化）
--   Showcase(4)   展演中：产物已生成、蛋已隐藏，等玩家点「收入展馆」把视角归位后再销毁
local BP_Egg_Base = {}
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.NewPlayerGuide")

-- 蛋状态常量
BP_Egg_Base.STATE_FREE = 0
BP_Egg_Base.STATE_HELD = 1
BP_Egg_Base.STATE_INCUBATING = 2
-- 孵化完成，等待孵化主人点「完成鉴定」领取：不可拾取、不可再孵化
BP_Egg_Base.STATE_HATCHED = 3
-- 展演中：产物已生成、蛋已隐藏，等玩家点「收入展馆」把视角归位后再销毁
BP_Egg_Base.STATE_SHOWCASE = 4

-- 蛋表/稀有度表路径
BP_Egg_Base.EggTablePath = 'Asset/Data/Table/YX_EggTable.YX_EggTable'
BP_Egg_Base.RarityTablePath = 'Asset/Data/Table/YX_EggRarityTable.YX_EggRarityTable'

-- 孵化产物的类（固定这一个）：外观网格不在代码里配，由蛋表 TreasurePath 逐蛋指定
-- 改宝物蓝图位置时同步改这里
BP_Egg_Base.TreasureClassPath = 'Asset/Blueprint/YXBlueprint/Treasure/BP_Treasure_Base.BP_Treasure_Base_C'

-- 产物朝向（Yaw，度）：固定朝世界 +Y，不跟蛋的朝向走
-- 蓝图的前方是 +X，Yaw = 90 时 +X 正好指到世界 +Y
-- 若产物网格自身的正面不是 +X（而是 +Y 之类），把这里改成 0 / 180 校正
BP_Egg_Base.TreasureYaw = 90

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
-- 持有者变更通知走全局消息广播（见 NotifyHolderKeyChanged）

-- 孵化主人（领地主人）的玩家 Key（0 = 未知）：服务端用于给孵化出的宠物记录归属，
-- 同步给客户端后交互按钮据此判断「我是不是这颗蛋的孵化主人」（只有主人能完成鉴定）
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
    -- 完成鉴定的演出计时器同理：演出途中被清场，到点不能再动已经失效的蛋
    self:StopHatchTimer()
    self:StopShowcaseTimer()
    self:SetHolderKey(0)
    -- 客户端上蛋被销毁时 HolderKey 不会再同步，持有者要靠这条消息退出搬运表现
    if not UGCGameSystem.IsServer() then
        local Prev = tonumber(self.HolderKey) or 0
        if Prev > 0 then
            self:NotifyHolderKeyChanged(0, Prev)
        end
    end
    if UGCGameSystem.IsServer() and self.EggSpawnArea then NewGuide.Notify("lost",self,self.EggSpawnArea) end
    -- 蛋在孵化途中被销毁（清场 / 重开 / 玩家离开）：围观教授必须一并清掉，不能残留在场上
    self:ClearIncubateProfessers()
    BP_Egg_Base.SuperClass.ReceiveEndPlay(self)
end

--- 声明需要网络复制的属性（服务端写、客户端收）
--- 执行端：双端可用（引擎在类注册时调用）
---@return string 复制属性名列表
function BP_Egg_Base:GetReplicatedProperties()
    return "EggState", "IncubateTime", "HolderKey", "EggMeshPath", "EggScale", "IncubateOwnerKey", "ShakeSeq"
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

--- 蛋是否处于 Hatched 状态（孵化完成，等待主人点「完成鉴定」）
--- 该状态的蛋不会被拾取、不会被放下逻辑打回 Free，也不会再次进入孵化
--- 执行端：双端可用
---@return boolean 孵化完成为 true
function BP_Egg_Base:IsHatched()
    return self.EggState == self.STATE_HATCHED
end

--- 蛋是否处于 Showcase 状态（展演中：产物已生成、蛋已隐藏，等玩家收进展馆）
--- 执行端：双端可用
---@return boolean 展演中为 true
function BP_Egg_Base:IsShowcase()
    return self.EggState == self.STATE_SHOWCASE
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

--- 持有者变更回调（客户端）：只广播全局消息，使用方按自己的 Key 判断是否与自己有关
--- 执行端：仅客户端（复制属性回调）
function BP_Egg_Base:OnRep_HolderKey()
    local New = tonumber(self.HolderKey) or 0
    local Prev = tonumber(self.LastHolderKey) or 0
    self.LastHolderKey = New
    self:NotifyHolderKeyChanged(New, Prev)
end

--- 摇晃播次同步过来：本端播一次演出（StartPlay 不参与网络复制，只能各端自己播）
--- 执行端：仅客户端（复制属性回调）
function BP_Egg_Base:OnRep_ShakeSeq()
    self:PlayShakeAnim()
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

-- ⭐ 孵化进度标牌（Widget 组件；仅客户端表现）⭐
-- 组件上挂的 UI 是 BPWidget_AuthenticateProgress：倒计时文本 + 孵化进度条
-- 蓝图里 Widget 组件的 Space = **Screen（屏幕空间）**：引擎自动正对相机、不会被任何 3D 物体遮挡、
-- 也不受蛋 Actor 缩放影响（不拉伸发糊）。因此代码**不需要**再做任何朝向 / 位移 / 缩放干预：
--   · FaceLocalCamera（每帧转组件对准相机）—— Screen 模式自动朝向，已删除
--   · PushWidgetInFrontOfEgg（沿视线前移防遮挡）—— Screen 模式不参与深度测试，已删除
-- 显示条件：**孵化中** 且 **本地玩家角色离蛋足够近**（WidgetShowDistance）；
-- 距离限制必须保留：Screen 标牌会穿透墙体，否则隔着墙也能看到

-- 标牌只在本地玩家**角色**距蛋这个距离（cm）内显示
-- （按角色算而非相机：第三人称拉远视角时角色仍站在蛋旁，标牌不该因此消失）
BP_Egg_Base.WidgetShowDistance = 500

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

--- 取本地玩家角色（Pawn）的世界位置
--- 按**角色**而不是相机判定距离：第三人称把视角拉远时角色仍站在蛋旁，标牌不该因此消失
--- ⚠️ GetLocalPlayerPawn 是**客户端专属**，服务端路径调用会刷 API 环境错误警告：
--- 服务端（Listen Server 主机）改为遍历 PC 找 IsLocalController 的那个，再按 PlayerKey 查 Pawn
--- 执行端：双端可用（无本地玩家 / 角色无效时返回 nil）
---@return Vector|nil 角色位置
function BP_Egg_Base:GetLocalPawnLocation()
    if not self:HasLocalPlayerOnThisEnd() then
        return nil
    end

    if not UGCGameSystem.IsServer() then
        -- 客户端：直接取本地 Pawn
        local Pawn = UGCGameSystem.GetLocalPlayerPawn()
        if not UE.IsValid(Pawn) then
            return nil
        end

        return UGCActorComponentUtility.GetActorLocation(Pawn)
    end

    -- 服务端（Listen Server 主机）：遍历所有 PC 找本地那个，再按 PlayerKey 查 Pawn
    local Controllers = UGCGameSystem.GetAllPlayerController()
    if Controllers == nil then
        return nil
    end

    for _, Controller in ipairs(Controllers) do
        if UE.IsValid(Controller) and UGCPlayerControllerSystem.IsLocalController(Controller) then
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
    end

    return nil
end

--- 本地玩家角色是否离蛋足够近（标牌的显示条件）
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
    local MaxDistance = tonumber(self.WidgetShowDistance) or 500

    return (DX * DX + DY * DY + DZ * DZ) <= (MaxDistance * MaxDistance)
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

    -- 距离判定：角色离得远就隐藏，不做内容刷新（省开销）
    -- Screen 模式标牌会穿透墙体，所以必须靠距离限制，避免隔着墙也看到
    if not self:IsLocalPawnNearEgg() then
        self:SetProgressWidgetVisible(false)

        return
    end

    self:SetProgressWidgetVisible(true)
    self:RefreshProgressWidget(self.ClientIncubateRemain, tonumber(self.IncubateTime) or 0)
end

-- 广播「持有者变更」全局消息（双端）：只带新旧持有者 Key，接收方自己判断要不要换动作
function BP_Egg_Base:NotifyHolderKeyChanged(NewHolderKey, PreviousHolderKey)
    UGCGenericMessageSystem.BroadcastUserDefinedGlobalMessage("YX.Egg.HolderKeyChanged", NewHolderKey, PreviousHolderKey)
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
    self:NotifyHolderKeyChanged(NewHolderKey, PreviousHolderKey)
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

    -- ⚠️ 顺序很重要：**先把蛋摆到头顶，再附着**（KeepWorld）。
    -- 反过来（先 Attach 再 SetActorLocation）时，附着关系复制给客户端的是「附着那一刻」的相对变换(0,0,0)，
    -- 随后那次位移不会跟着复制，客户端就会看到蛋贴在角色原点而不是头顶（产物那边实测过这个症状）。
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc then
        UGCActorComponentUtility.SetActorLocation(self, Vector.New(PawnLoc.X, PawnLoc.Y, PawnLoc.Z + (tonumber(self.CarryOffsetZ) or 100)))
    end

    -- KeepWorld(1)：附着瞬间保持世界变换，于是相对变换正好是「角色头顶」
    UGCActorComponentUtility.AttachToActor(self, Pawn, 1, 1, 1, "")

    self:SetHolderKey(HolderKey)
    self:SetState(self.STATE_HELD)
    NewGuide.Notify("egg",self,HolderKey)

    local NowLoc = UGCActorComponentUtility.GetActorLocation(self)
    ugcprint(string.format("[BP_Egg_Base] 蛋已被拾取 HolderKey=%s 位置=(%.0f,%.0f,%.0f)",
        tostring(HolderKey),
        NowLoc and NowLoc.X or -1, NowLoc and NowLoc.Y or -1, NowLoc and NowLoc.Z or -1))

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
    if not bSkipSettle then self:SettleDroppedEgg() end
    NewGuide.Notify(bSkipSettle and "lost" or "egg",self,bSkipSettle and self.EggSpawnArea or nil)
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
    NewGuide.Notify("egg",self)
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

    -- 孵化完成（等待完成鉴定）的蛋同样不能再进孵化：它的唯一出口是 HatchOut
    if self:IsIncubating() or self:IsHatched() then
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

--- 宠物体型 = 蛋表 Scale（与蛋外观同一个字段，XYZ 统一缩放）
--- 没配 / 填了 0 或负数按 1 处理（缩放 0 会让宠物隐形、碰撞退化）
--- 执行端：仅服务端
---@return number 宠物的 XYZ 统一缩放
function BP_Egg_Base:CalcPetScale()
    local Scale = self.Config and tonumber(self.Config.Scale)
    if Scale == nil or Scale <= 0 then
        Scale = 1
    end

    return Scale
end

--- 孵化到点：停计时器、清掉围观教授，并把蛋转成「孵化完成」状态
--- 蛋不在这里销毁、宠物也不在这里生成：等孵化主人靠近点「完成鉴定」（见 HatchOut）再兑现
--- 执行端：仅服务端
function BP_Egg_Base:FinishIncubate()
    if not UGCGameSystem.IsServer() then
        return
    end

    -- 蛋可能在孵化期间已被销毁（清场 / 重开）：对象失效时只清理，不再推进状态
    if not UGCObjectUtility.IsObjectValid(self) then
        self:StopIncubateTimer()
        self:ClearIncubateProfessers()
        ugcprint("[BP_Egg_Base] 孵化结束时蛋已失效，跳过完成处理")
        return
    end

    self:StopIncubateTimer()
    -- 围观教授在孵化完成时立即消失（蛋留在原地等主人来领）
    self:ClearIncubateProfessers()
    self:SetState(self.STATE_HATCHED)
    ugcprint("[BP_Egg_Base] 孵化完成，等待主人完成鉴定 EggTypeID=" .. tostring(self.EggTypeID)
        .. " OwnerKey=" .. tostring(self.IncubateOwnerKey))
end

--- 宝物的类（缓存一次，避免每次生成都 LoadClass）
--- 执行端：仅服务端
---@return UClass|nil 加载失败返回 nil
function BP_Egg_Base:GetTreasureClass()
    if self.TreasureClass ~= nil then
        return self.TreasureClass
    end

    self.TreasureClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(self.TreasureClassPath))
    if self.TreasureClass == nil then
        ugcprint("[BP_Egg_Base] 加载宝物类失败: " .. tostring(self.TreasureClassPath))
    end

    return self.TreasureClass
end

--- 生成宝物（类固定为 TreasureClassPath，外观网格取蛋表 TreasurePath），并写入归属 OwnerKey
--- 网格换不上不影响生成：宝物蓝图自带默认网格，先保证蛋能被兑现
--- 执行端：仅服务端
---@return AActor|nil 生成的宝物，失败返回 nil
function BP_Egg_Base:SpawnPet()
    if self.Config == nil then
        ugcprint("[BP_Egg_Base] 没有蛋配置，无法生成宝物 EggTypeID=" .. tostring(self.EggTypeID))
        return nil
    end

    local TreasureClass = self:GetTreasureClass()
    if TreasureClass == nil then
        return nil
    end

    local Loc = UGCActorComponentUtility.GetActorLocation(self)
    local Scale = self:CalcPetScale()

    -- 朝向：固定朝世界 +Y，不随蛋的摆放角度变化
    -- 用带字段名的表构造，避免 Rotator.New 参数顺序与注释不一致的问题
    local Yaw = tonumber(self.TreasureYaw) or 90
    local SpawnRot = { Roll = 0, Pitch = 0, Yaw = Yaw }

    local Pet = UGCActorComponentUtility.SpawnActor(UGCGameSystem.GetGameState(), TreasureClass, Loc, SpawnRot, Vector.New(Scale, Scale, Scale), nil)
    if Pet == nil then
        ugcprint("[BP_Egg_Base] 生成宝物失败 EggTypeID=" .. tostring(self.EggTypeID))
        return nil
    end

    -- 记录宝物归属：孵化主人（领地主人）的玩家 Key
    Pet.OwnerKey = tonumber(self.IncubateOwnerKey) or 0

    -- 体型：Actor 缩放不参与网络复制，必须写进宝物的复制属性，客户端才能跟着变大变小
    if Pet.SetTreasureScale ~= nil then
        Pet:SetTreasureScale(Scale)
    end

    -- 外观：按蛋表 TreasurePath 换网格（路径本身走宝物的复制属性，客户端各自应用）
    local TreasurePath = self.Config.TreasurePath
    if Pet.SetTreasureMeshPath ~= nil then
        if TreasurePath == nil or tostring(TreasurePath) == "" then
            ugcprint("[BP_Egg_Base] 蛋表 TreasurePath 未配置，宝物保持蓝图默认网格 EggTypeID=" .. tostring(self.EggTypeID))
        else
            Pet:SetTreasureMeshPath(TreasurePath)
        end
    end

    -- 记下来：后面「收入展馆」要把它交到玩家手里抱着
    self.HatchedTreasure = Pet

    ugcprint("[BP_Egg_Base] 生成宝物 Scale=" .. tostring(Scale) .. " Yaw=" .. tostring(Yaw) .. " OwnerKey=" .. tostring(self.IncubateOwnerKey)
        .. " TreasurePath=" .. tostring(TreasurePath) .. " Pet=" .. tostring(Pet))

    return Pet
end

-- ⭐ 完成鉴定演出（ActorSequence 组件 ShakeAnim）⭐
-- 摇晃时长（秒）：按 ShakeAnim 里序列的实际长度填（代码读不到序列长度），
-- 到点后才销毁蛋并展示产物；填 0 表示不等待、当帧直接出产物
BP_Egg_Base.HatchShakeDuration = 1.2

-- 摇晃播次（复制属性）：服务端自增，客户端在 OnRep_ShakeSeq 里各自 StartPlay 一次
BP_Egg_Base.ShakeSeq = 0

-- 完成鉴定进行中（仅服务端）：演出期间挡住重复点击，避免连点生成两个产物
BP_Egg_Base.bHatchOutInProgress = false

-- 展演相机：把孵化主人视角切到蛋上自带的 Camera 组件（蛋 Actor 作为 ViewTarget），线性切换时长（秒）
BP_Egg_Base.ShowcaseBlendTime = 0.6

--- 在本端播放摇晃演出（ShakeAnim 组件的 StartPlay）
--- 每端各播一次：服务端在自增播次时直接调，客户端在 OnRep_ShakeSeq 里调
--- 执行端：双端可用
---@return boolean 已触发播放为 true
function BP_Egg_Base:PlayShakeAnim()
    local Comp = self.ShakeAnim
    if Comp == nil or not UE.IsValid(Comp) then
        return false
    end

    -- 播放接口是 StartPlay：拿不到就跳过演出，不能因此中断完成鉴定流程
    if Comp.StartPlay == nil then
        ugcprint("[BP_Egg_Base] ShakeAnim 上没有 StartPlay，跳过摇晃演出")
        return false
    end

    Comp:StartPlay(0, true)
    return true
end

--- 停止完成鉴定的演出计时器（蛋销毁 / 演出途中被清场时调用）
--- 执行端：双端可用（计时器只在服务端创建，客户端调用为空操作）
function BP_Egg_Base:StopHatchTimer()
    if self.HatchTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.HatchTimer)
        self.HatchTimer = nil
    end
end

--- 完成鉴定：切相机 → 播摇晃演出 → 演出结束后隐藏蛋、生成产物（蛋不销毁）
--- 蛋留给「收入展馆」收尾：点击后视角归位，切换结束才销毁
--- 只有孵化主人会走到这里（交互按钮的可见性与服务端入口都按 IncubateOwnerKey 过滤）
--- 执行端：仅服务端
---@return boolean 已开始完成鉴定流程为 true
function BP_Egg_Base:HatchOut()
    if not UGCGameSystem.IsServer() then
        return false
    end

    if not UGCObjectUtility.IsObjectValid(self) then
        return false
    end

    if not self:IsHatched() then
        ugcprint("[BP_Egg_Base] 蛋尚未孵化完成，不能完成鉴定 EggState=" .. tostring(self.EggState))
        return false
    end

    if self.bHatchOutInProgress then
        ugcprint("[BP_Egg_Base] 完成鉴定演出进行中，忽略重复请求")
        return false
    end

    self.bHatchOutInProgress = true

    -- 1) 视角切到蛋上的相机，并锁住孵化主人的操作
    local bViewSwitched = self:StartShowcaseView()

    -- 2) 相机切过去之后再播摇晃；切不过去（取不到角色）就立刻播，别把流程卡住
    local Blend = 0
    if bViewSwitched then
        Blend = tonumber(self.ShowcaseBlendTime) or 0
    end

    local Duration = tonumber(self.HatchShakeDuration) or 0
    self:StopHatchTimer()
    if Blend <= 0 then
        self:BeginHatchShake(Duration)
        return true
    end

    -- 等相机过渡结束：Blend 期间镜头还在飞，这时候抖起来看不清
    self.HatchTimer = UGCTimerUtility.CreateLuaTimer(Blend, function()
        self.HatchTimer = nil
        self:BeginHatchShake(Duration)
    end, false)

    return true
end

--- 开始摇晃：本端先播，再把播次同步给客户端各自播；播完（HatchShakeDuration）再收尾
--- 时长 <= 0 表示不等待，当帧直接收尾
--- 执行端：仅服务端
---@param Duration number 摇晃时长（秒）
function BP_Egg_Base:BeginHatchShake(Duration)
    if not UGCGameSystem.IsServer() then
        return
    end

    self:PlayShakeAnim()
    self.ShakeSeq = (tonumber(self.ShakeSeq) or 0) + 1

    local Wait = tonumber(Duration) or 0
    if Wait <= 0 then
        self:FinishHatchOut()
        return
    end

    self:StopHatchTimer()
    self.HatchTimer = UGCTimerUtility.CreateLuaTimer(Wait, function()
        self.HatchTimer = nil
        self:FinishHatchOut()
    end, false)
end

--- 演出结束：生成宝物、隐藏蛋并进入展演状态（生成失败则还原视角保留蛋）
--- 执行端：仅服务端
function BP_Egg_Base:FinishHatchOut()
    if not UGCGameSystem.IsServer() then
        return
    end

    if not UGCObjectUtility.IsObjectValid(self) then
        return
    end

    self.bHatchOutInProgress = false

    -- 先确认产物能生成：生成失败就把视角与操作还回去，蛋留着可以重试
    if self:SpawnPet() == nil then
        ugcprint("[BP_Egg_Base] 生成宝物失败，蛋保留等待重试 EggTypeID=" .. tostring(self.EggTypeID))
        self:RestoreShowcaseView()
        return
    end

    self:StopIncubateTimer()
    self:ClearIncubateProfessers()

    -- 产物已经出现：蛋先隐藏（不销毁），等玩家点「收入展馆」、视角归位后再销毁
    UGCActorComponentUtility.SetActorVisible(self, false)
    self:SetState(self.STATE_SHOWCASE)
end

--- 取孵化主人的 PlayerController（展演只对孵化主人做）
--- 执行端：仅服务端
---@return UGCPlayerController|nil 取不到返回 nil
function BP_Egg_Base:GetShowcaseController()
    local OwnerKey = tonumber(self.IncubateOwnerKey) or 0
    if OwnerKey <= 0 then
        return nil
    end

    local Controller = UGCGameSystem.GetPlayerControllerByPlayerKey(OwnerKey)
    if Controller == nil or not UGCObjectUtility.IsObjectValid(Controller) then
        return nil
    end

    return Controller
end

--- 锁 / 解锁孵化主人的操作（SetIgnoreMoveInput 只对本端生效，必须发 S2C 让客户端自己锁）
--- 执行端：仅服务端
---@param bLock boolean true = 锁
function BP_Egg_Base:SetOwnerControlLock(bLock)
    local Controller = self:GetShowcaseController()
    if Controller == nil then
        return
    end

    local GameState = UGCGameSystem.GetGameState()
    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end

    GameState.YX_RPCComponent:SendToClient(Controller, "S2C_SetControlLock", bLock == true)
end

--- 把孵化主人的视角切到蛋上自带的 Camera（蛋 Actor 作为 ViewTarget）
--- 取不到角色（掉线 / 已死亡）就跳过，不影响孵化流程本身
--- 执行端：仅服务端
---@return boolean 已切视角为 true
function BP_Egg_Base:StartShowcaseView()
    if not UGCGameSystem.IsServer() then
        return false
    end

    local OwnerKey = tonumber(self.IncubateOwnerKey) or 0
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(OwnerKey)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        ugcprint("[BP_Egg_Base] 展演：取不到孵化主人的角色，跳过切相机")
        return false
    end

    local Blend = tonumber(self.ShowcaseBlendTime) or 0.6
    UGCPlayerPawnSystem.SetUpSubViewTargetServer(Pawn, true, self, Blend)
    self:SetOwnerControlLock(true)

    ugcprint("[BP_Egg_Base] 展演：视角切到蛋上的相机 BlendTime=" .. tostring(Blend))
    return true
end

--- 平滑把视角切回角色自身：把「角色自己」当成新的 ViewTarget 做线性过渡
--- 直接清覆盖是瞬切回去的，看不到过渡，所以归位也走一次切换
--- 执行端：仅服务端
---@return boolean 已开始切回为 true
function BP_Egg_Base:BlendViewBackToPawn()
    if not UGCGameSystem.IsServer() then
        return false
    end

    local OwnerKey = tonumber(self.IncubateOwnerKey) or 0
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(OwnerKey)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        ugcprint("[BP_Egg_Base] 展演：取不到角色，无法平滑归位")
        return false
    end

    local Blend = tonumber(self.ShowcaseBlendTime) or 0.6
    UGCPlayerPawnSystem.SetUpSubViewTargetServer(Pawn, true, Pawn, Blend)

    ugcprint("[BP_Egg_Base] 展演：视角平滑切回角色 BlendTime=" .. tostring(Blend))
    return true
end

--- 清掉 ViewTarget 覆盖（此时视角已经回到角色身上，清掉不会跳）
--- ⚠️ TargetActor 不能传 nil：API 内部会先校验 TargetActor，nil 直接报 'TargetActor is not valid' 并中断调用
--- 执行端：仅服务端
function BP_Egg_Base:ClearShowcaseView()
    if not UGCGameSystem.IsServer() then
        return
    end

    local OwnerKey = tonumber(self.IncubateOwnerKey) or 0
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(OwnerKey)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return
    end

    -- bSetUp=false 表示撤销覆盖；TargetActor 仍要塞角色本体，传 nil 会被 API 拒掉
    UGCPlayerPawnSystem.SetUpSubViewTargetServer(Pawn, false, Pawn, 0)
end

--- 回滚：平滑切回角色并立刻解锁（产物生成失败时用，不需要等过渡结束）
--- 执行端：仅服务端
function BP_Egg_Base:RestoreShowcaseView()
    if not UGCGameSystem.IsServer() then
        return
    end

    if not self:BlendViewBackToPawn() then
        -- 取不到角色（已掉线）：直接清覆盖，别把镜头留在蛋上
        self:ClearShowcaseView()
    end
    self:SetOwnerControlLock(false)
end

--- 把本蛋产出的产物交给孵化主人抱着
--- 执行端：仅服务端
---@return boolean 抱起成功为 true
function BP_Egg_Base:GiveTreasureToOwner()
    if not UGCGameSystem.IsServer() then
        return false
    end

    local Treasure = self.HatchedTreasure
    if Treasure == nil or not UGCObjectUtility.IsObjectValid(Treasure) then
        return false
    end

    if Treasure.PickUpByPawn == nil then
        return false
    end

    local OwnerKey = tonumber(self.IncubateOwnerKey) or 0
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(OwnerKey)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return false
    end

    return Treasure:PickUpByPawn(Pawn) == true
end

--- 停止收尾计时器（视角归位后销毁蛋用）
--- 执行端：双端可用（计时器只在服务端创建）
function BP_Egg_Base:StopShowcaseTimer()
    if self.ShowcaseTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ShowcaseTimer)
        self.ShowcaseTimer = nil
    end
end

--- 收入展馆：先把视角切回玩家并解锁，等切回结束再销毁蛋
--- 执行端：仅服务端
---@return boolean 已开始收尾为 true
function BP_Egg_Base:EndShowcase()
    if not UGCGameSystem.IsServer() then
        return false
    end

    if not UGCObjectUtility.IsObjectValid(self) then
        return false
    end

    if not self:IsShowcase() then
        ugcprint("[BP_Egg_Base] 不在展演状态，忽略收入展馆 EggState=" .. tostring(self.EggState))
        return false
    end

    -- 归位同样走一次平滑切换；过渡期间不解锁，避免镜头还在飞玩家就能操作
    local bBlending = self:BlendViewBackToPawn()

    -- 顺手把产物交到玩家手里抱着（镜头飞回去的同一时间抱起来，落地时正好拿在手上）
    self:GiveTreasureToOwner()

    local Blend = tonumber(self.ShowcaseBlendTime) or 0.6
    self:StopShowcaseTimer()
    if Blend <= 0 or not bBlending then
        self:ClearShowcaseView()
        self:SetOwnerControlLock(false)
        UGCActorComponentUtility.DestroyActor(self)
        return true
    end

    self.ShowcaseTimer = UGCTimerUtility.CreateLuaTimer(Blend, function()
        self.ShowcaseTimer = nil
        -- 先解锁：后面任何一步出错都不能把玩家锁在原地
        self:SetOwnerControlLock(false)
        -- 过渡结束：视角已经回到角色身上，这时清覆盖不会跳
        self:ClearShowcaseView()
        if UGCObjectUtility.IsObjectValid(self) then
            UGCActorComponentUtility.DestroyActor(self)
        end
    end, false)

    return true
end

return BP_Egg_Base
