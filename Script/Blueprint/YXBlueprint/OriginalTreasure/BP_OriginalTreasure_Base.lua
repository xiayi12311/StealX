---@class BP_OriginalTreasure_Base_C:AActor
---@field ParticleSystem_3 UParticleSystemComponent
---@field ParticleSystem_2 UParticleSystemComponent
---@field ParticleSystem_1 UParticleSystemComponent
---@field Camera UCameraComponent
---@field ShakeAnim UActorSequenceComponent
---@field Widget UWidgetComponent
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field TypeID int32
--Edit Below--
local BP_OriginalTreasure_Base = {}
-- 返程绳逻辑关闭，保留旧代码。
-- local Rope = UGCGameSystem.UGCRequire("Script.Common.Rope.SdfRope")
local Landing = UGCGameSystem.UGCRequire("Script.Common.Rope.RopeLanding")
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")

local DropContactGap = 1  -- 落地空间检测时，检测盒底与地面预留的距离（厘米，非负），不改变实际落点。
local DropMaxSlope = 45  -- 允许放置的最大地面坡度（度，建议大于等于 0 且小于 90）。0 只允许水平面。
local FallbackPawnHalfHeight = 88  -- 读取不到角色站立半高时，用于估算脚底位置的半高（厘米）。
local FallbackHalfSize = { X = 20, Y = 20, Z = 25 }  -- 取不到模型包围盒时的半尺寸（厘米）。X、Y 为水平半长和半宽，Z 为半高，随后再乘宝物缩放。
local DefaultAppraisalTime = 10  -- 宝物表未配置有效鉴定时间时使用的基础时长（秒）。表内填 0 仍按 0 计算。
local FarCheckInterval = 0.3  -- 远处标牌再次检查距离前至少等待的时间（秒）。调大后，靠近时标牌可能稍晚出现。


-- 服务端管理原始宝物的状态、尺寸和鉴定时间，客户端通过复制属性更新外观和进度。
--
-- 原始宝物状态流转：
--   Free(0)       在地上，任何玩家可拾取
--   Held(1)       被玩家持有，可随地放下回到 Free
--   Incubating(2) 在自家领地内放下后开始鉴定，放下后不可取回
--   Hatched(3)    鉴定计时结束，围观教授立即消失、原始宝物留在原地；鉴定者靠近点「完成鉴定」
--                 才兑现成宝物（原始宝物此时不可拾取、不可再次鉴定）
--   Showcase(4)   展演中：宝物已生成、原始宝物已隐藏，等玩家点「收入背包」把视角归位后再销毁
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.NewPlayerGuide")

-- 原始宝物状态常量
BP_OriginalTreasure_Base.STATE_FREE = 0
BP_OriginalTreasure_Base.STATE_HELD = 1
BP_OriginalTreasure_Base.STATE_INCUBATING = 2
-- 鉴定计时结束，等待鉴定者点「完成鉴定」领取：不可拾取、不可再鉴定
BP_OriginalTreasure_Base.STATE_HATCHED = 3
-- 展演中：宝物已生成、原始宝物已隐藏，等玩家点「收入背包」把视角归位后再销毁
BP_OriginalTreasure_Base.STATE_SHOWCASE = 4
BP_OriginalTreasure_Base.STATE_GUARDIAN = 5

-- 宝物表和尺寸表路径
BP_OriginalTreasure_Base.TreasureTablePath = GameData.TreasureTablePath
BP_OriginalTreasure_Base.TreasureSizeTablePath = GameData.TreasureSizeTablePath

-- 宝物蓝图类固定，鉴定后的模型和材质由宝物表决定。
-- 改宝物蓝图位置时同步改这里
BP_OriginalTreasure_Base.TreasureClassPath = 'Asset/Blueprint/YXBlueprint/Treasure/BP_Treasure_Base.BP_Treasure_Base_C'

-- 鉴定时的围观教授（BP_Professer_Base）相关配置
-- 教授蓝图类路径（改蓝图位置时同步改这里）
BP_OriginalTreasure_Base.ProfesserClassPath = 'Asset/Blueprint/YXBlueprint/Audience/BP_Professer_Base.BP_Professer_Base_C'
-- 鉴定开始时在原始宝物周围环绕生成的教授数量（<=0 表示不生成）
BP_OriginalTreasure_Base.ProfesserCount = 1
-- 环绕基准半径（cm）：原始宝物缩放为 1 时教授与原始宝物的水平距离
-- 实际半径 = 基准半径 × sqrt(原始宝物当前 Actor 缩放)
-- 用开方而不是线性：原始宝物放大时教授只拉开一半幅度，大原始宝物也不会显得离得太远
local DefaultProfesserRadius = 150
BP_OriginalTreasure_Base.ProfesserRadius = DefaultProfesserRadius
-- 起始角是否随机：为 true 时整个环绕随机转一个角度（每次鉴定时教授站位不同），
-- 多个教授之间仍保持等角分布、不会互相重叠；为 false 时固定从原始宝物的 +X 侧开始
BP_OriginalTreasure_Base.ProfesserRandomAngle = true
-- 教授的 XYZ 统一缩放
BP_OriginalTreasure_Base.ProfesserScale = 1
-- 朝向：BP_Professer_Base 模型的正面是蓝图的 **+Y 轴**，
-- 所以让教授面向原始宝物 = 让 Actor 的 +Y 指向原始宝物（Yaw = 环绕角 + 90）
-- 朝向修正（度）：模型正面不是蓝图 +Y 时微调；0 = 正好面向原始宝物
BP_OriginalTreasure_Base.ProfesserYawOffset = 0

-- 放下时原始宝物相对“角色脚下地面”的额外抬高：0 = 原始宝物原点贴地；
-- 若原始宝物模型的网格原点不在底部（放地上会陷进地面或仍略悬空），微调此值即可
BP_OriginalTreasure_Base.DropGroundOffsetZ = 0
BP_OriginalTreasure_Base.CarryOffsetZ = 100  -- 手持原始宝物相对角色原点的竖直偏移（厘米），独立于成品手持高度。

-- 普通放下和受击时先查脚下，不合适再平移射线起点。单位均为 cm。
BP_OriginalTreasure_Base.DropSearchRadius = 50
BP_OriginalTreasure_Base.DropTraceDepth = 300  -- 从候选点向下探测地面的基础深度（厘米）。过小可能漏掉低处地面。
BP_OriginalTreasure_Base.DropMaxHeightDelta = 150  -- 候选地面相对脚底允许的高度差（厘米）。调大可接受更大的落差。
local DropMinNormalZ = math.cos(math.rad(DropMaxSlope)) - 1e-6  -- 容忍坡度边界的浮点误差
local DropDirections = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}}

-- 复制属性（服务端与客户端都需要初始值）
BP_OriginalTreasure_Base.OriginalTreasureState = BP_OriginalTreasure_Base.STATE_FREE
-- 同步服务器世界时间下的截止点和加速结束点，晚加入也能直接计算进度。
BP_OriginalTreasure_Base.IncubateClock = {}

-- 持有该原始宝物的玩家 Key（0 = 无人持有）；同步给客户端，用于判断“我是否已持有原始宝物”
BP_OriginalTreasure_Base.HolderKey = 0
-- 持有者变更通知走全局消息广播（见 NotifyHolderKeyChanged）

-- 鉴定者（领地主人）的玩家 Key（0 = 未知）：服务端用于给鉴定后生成的宝物记录归属，
-- 同步给客户端后交互按钮据此判断「我是不是这件原始宝物的鉴定者」（只有主人能完成鉴定）
BP_OriginalTreasure_Base.IncubateOwnerKey = 0
-- 鉴定期间固定的世界位置和旋转，空表表示尚未收到服务端数据。
BP_OriginalTreasure_Base.AppraisalLocation = {}
BP_OriginalTreasure_Base.DropLocation = {}

-- 生成点 Actor 供引导、死亡和离线回收使用。手摆宝物没有生成点。
BP_OriginalTreasure_Base.OriginalTreasureSpawnArea = nil

-- 生成时的世界坐标。附近没有合适的落点时优先回到这里。
BP_OriginalTreasure_Base.OriginalTreasureSpawnLocation = nil

-- 鉴定进度标牌当前是否可见（仅客户端；用于幂等，避免每帧重复设置组件可见性）
BP_OriginalTreasure_Base.bProgressWidgetVisible = nil

-- 鉴定前只复制类型，Hidden 仅保留在服务端。
BP_OriginalTreasure_Base.OriginalTreasureAppearanceTypeID = 0

-- 原始宝物的外观缩放（由服务端从尺寸表抽取，XYZ 统一）：Actor 缩放同样不参与网络复制，
-- 数值走复制属性，客户端在 OnRep_OriginalTreasureScale 里各自应用
BP_OriginalTreasure_Base.OriginalTreasureScale = 1

--- 引擎回调：服务端读宝物表配置并置为 Free 状态；客户端补一次网格与缩放（初始复制不一定触发 OnRep）
--- 执行端：双端可用
function BP_OriginalTreasure_Base:ReceiveBeginPlay()
    BP_OriginalTreasure_Base.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        self.Config = nil
        -- TypeID 为 0 说明是运行时生成（点位生成后才写入类型），等 InitOriginalTreasureType 再读配置
        if (tonumber(self.TypeID) or 0) > 0 or (tonumber(self.CoffinID) or 0) > 0 then
            self:LoadConfig()
        end
        self:SetState(self.STATE_FREE)
        UGCActorComponentUtility.SetActorTickEnabled(self, false)
    else
        -- 客户端：初始复制不一定会触发 OnRep，这里补一次网格与缩放（关卡里手摆的原始宝物靠这个）
        self:ApplyOriginalTreasureMesh()
        self:ApplyOriginalTreasureScale()
        local Holder = tonumber(self.HolderKey) or 0
        if Holder > 0 and self.LastHolderKey ~= Holder then
            self:OnRep_HolderKey()
        end
    end

    self.bProgressWidgetVisible = nil
    self:RefreshStatePresentation()
    self:TryRegisterTreasure()
end

-- 预摆宝物可能先于 GameState 就绪。只在启动阶段重试，成功后由本局列表维护。
--- 向当前对局注册实例，未就绪时延迟重试。
--- 执行端：双端可用
function BP_OriginalTreasure_Base:TryRegisterTreasure()
    local State = UGCGameSystem.GetGameState()
    if UE.IsValid(State) and State.RegisterOriginalTreasure then
        self.TreasureState = State
        State:RegisterOriginalTreasure(self)
        if self:IsIncubating() then State:SetAppraisalActive(self, true) end
        return
    end
    self.RegistrationRetry = UGCTimerUtility.CreateLuaTimer(GameData.TreasureRegistryRetry, function()
        if not UE.IsValid(self) or not self.RegistrationRetry then return end
        self.RegistrationRetry = nil
        self:TryRegisterTreasure()
    end, false)
end

--- 服务端切换状态、客户端初始复制和后续同步共用。
--- 执行端：双端可用
function BP_OriginalTreasure_Base:RefreshStatePresentation()
    if not UGCGameSystem.IsServer() then
        if self:IsFree() then self:QueueDropLocation() else self:ApplyAppraisalLocation() end
        if self.RefreshCoffinMotion then self:RefreshCoffinMotion() end
    end
    -- 展演相机和收包交互依赖此 Actor，只隐藏模型，不传播给子组件。
    if UE.IsValid(self.StaticMesh) then
        self.StaticMesh:SetHiddenInGame(self:IsShowcase(), false)
    end

    self.NextDistanceCheck = nil
    if UE.IsValid(self.TreasureState) then
        self.TreasureState:SetAppraisalActive(self, self:IsIncubating())
    end
    self:SetProgressWidgetVisible(false)
end

--- 销毁前停止鉴定和展演，清理持有状态及围观教授。
--- 执行端：双端可用
function BP_OriginalTreasure_Base:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() and self.StopCoffinMotion then self:StopCoffinMotion() end
    if self.DropLocationTimer then
        UGCTimerUtility.RemoveLuaTimer(self.DropLocationTimer)
        self.DropLocationTimer = nil
    end
    if self.RegistrationRetry then
        UGCTimerUtility.RemoveLuaTimer(self.RegistrationRetry)
        self.RegistrationRetry = nil
    end
    if UE.IsValid(self.TreasureState) then self.TreasureState:UnregisterOriginalTreasure(self) end
    self.TreasureState = nil
    self.CachedProgressWidget = nil
    self:StopIncubateTimer()
    if UGCGameSystem.IsServer() then
        if UE.IsValid(self.AppraisalComponent) and self.AppraisalComponent.AppraisalActors then
            self.AppraisalComponent.AppraisalActors[self] = nil
        end
        if self.AppraisalEntry and self.AppraisalEntry.Actor == self then self.AppraisalEntry.Actor = nil end
        self:ReleaseBagSlot()
        if self.CompletedEntry then self:StoreShowcaseTreasure() end
        self:ResetShowcase()
    end
    self:SetHolderKey(0)
    -- 客户端上原始宝物被销毁时 HolderKey 不会再同步，持有者要靠这条消息退出搬运表现
    if not UGCGameSystem.IsServer() then
        local Prev = tonumber(self.HolderKey) or 0
        if Prev > 0 then
            self:NotifyHolderKeyChanged(0, Prev)
        end
    end
    if UGCGameSystem.IsServer() and self.OriginalTreasureSpawnArea then NewGuide.Notify("lost",self,self.OriginalTreasureSpawnArea) end
    -- 原始宝物在鉴定途中被销毁（清场 / 重开 / 玩家离开）：围观教授必须一并清掉，不能残留在场上
    self:ClearIncubateProfessers()
    BP_OriginalTreasure_Base.SuperClass.ReceiveEndPlay(self)
end

--- 声明需要网络复制的属性（服务端写、客户端收）
--- 执行端：双端可用（引擎在类注册时调用）
---@return string 同步属性名 OriginalTreasureState
---@return string 同步属性名 IncubateClock
---@return string 同步属性名 HolderKey
---@return string 同步属性名 OriginalTreasureAppearanceTypeID
---@return string 同步属性名 OriginalTreasureScale
---@return string 同步属性名 IncubateOwnerKey
---@return string 同步属性名 AppraisalLocation
---@return string 同步属性名 ShakeSeq
---@return string 同步属性名 bShowcaseActive
---@return string 同步属性名 DropLocation
function BP_OriginalTreasure_Base:GetReplicatedProperties()
    return "OriginalTreasureState", "IncubateClock", "HolderKey", "OriginalTreasureAppearanceTypeID", "OriginalTreasureScale",
        "IncubateOwnerKey", "AppraisalLocation", "ShakeSeq", "bShowcaseActive", "DropLocation"
end

-- ⭐ 表数据 ⭐
--- 新生成时随机尺寸，背包取出时恢复存档尺寸。
--- 执行端：仅服务端
---@param SavedScale number|nil 保存的尺寸倍率
---@param TypeID number 宝物类型编号
---@param SavedHidden number|nil 保存的隐藏款标志
---@param SavedTraitMask number|nil 保存的天然词条位掩码
---@return boolean|nil 服务端是否成功初始化，非服务端无返回值
function BP_OriginalTreasure_Base:LoadConfig(SavedScale, TypeID, SavedHidden, SavedTraitMask)
    if not UGCGameSystem.IsServer() then
        return
    end

    local Index = GameData.GetTreasureIndex(self.TreasureTablePath)
    if not Index then return end
    TypeID = tonumber(TypeID or self.TypeID)
    local Config = Index.ByType[TypeID]
    if not Config then
        ugcprint("[BP_OriginalTreasure_Base] 宝物表中未找到 TypeID=" .. tostring(TypeID))
        return false
    end

    -- 换抱时先确认新模型可用，失败则保留旧物品的类型、模型和大小。
    local bApplied = self:ApplyOriginalTreasureMesh(Config)
    if SavedScale and not bApplied then return false end
    self.TypeID = TypeID
    self.OriginalTreasureAppearanceTypeID = TypeID
    -- 取出和换抱时沿用服务端背包中的款式。
    if not SavedScale then
        SavedTraitMask = GameData.RollTreasureTraits()
        SavedScale, SavedHidden = GameData.RollTreasureAttributes(Config, self.TreasureSizeTablePath)
    end
    self.Hidden = SavedHidden
    self.TraitMask = SavedTraitMask or 0
    self.Config = Config
    self:SetOriginalTreasureScale(SavedScale)
    return true
end

--- 运行时生成的原始宝物用：先写入原始宝物类型 ID，再重新读一次表配置
--- 原始宝物的 BeginPlay 早于外部对 TypeID 的赋值，光靠 BeginPlay 里的 LoadConfig 读不到配置
--- 执行端：仅服务端
---@param TypeID number 原始宝物类型 ID（宝物表的 TypeID / ID）
---@param SavedScale number|nil 保存的尺寸倍率
---@param SavedHidden number|nil 保存的隐藏款标志
---@param SavedTraitMask number|nil 保存的天然词条位掩码
---@return boolean|nil 初始化结果，未执行时为空
function BP_OriginalTreasure_Base:InitOriginalTreasureType(TypeID, SavedScale, SavedHidden, SavedTraitMask)
    if not UGCGameSystem.IsServer() then
        return
    end

    return self:LoadConfig(SavedScale, TypeID, SavedHidden, SavedTraitMask)
end

--- 根据配置设置鉴定前的模型。
--- 执行端：双端可用
---@param Config table 宝物配置行
---@return boolean 是否成功应用网格
function BP_OriginalTreasure_Base:ApplyOriginalTreasureMesh(Config)
    if not Config then
        if (tonumber(self.OriginalTreasureAppearanceTypeID) or 0) <= 0 then return false end
        local Index = GameData.GetTreasureIndex(self.TreasureTablePath)
        Config = Index and Index.ByType[self.OriginalTreasureAppearanceTypeID]
    end
    local Mesh = GameData.ApplyTreasureAppearance(self.StaticMesh, Config, true)
    if not Mesh then return false end
    self:AlignMeshToPivot(Mesh)
    return true
end

-- 只读取模型本地包围盒，返回未乘实例缩放的半尺寸和原包围盒。
function BP_OriginalTreasure_Base:ReadMeshBounds(Mesh)
    if not UE.IsValid(Mesh) then return end
    local Box = Mesh:GetBoundingBox()
    if not Box or not Box.Min or not Box.Max then return end
    return Vector.New((Box.Max.X - Box.Min.X) * 0.5,
        (Box.Max.Y - Box.Min.Y) * 0.5, (Box.Max.Z - Box.Min.Z) * 0.5), Box
end

-- 通行尺寸仅取模型包围盒，排除标牌和交互组件。竖直通行取水平长边的一半。
function BP_OriginalTreasure_Base:GetPassageRadius(Axis)
    local Half = self.DropMeshHalfSize
    -- 表里未配模型时仍显示蓝图自带网格。只缓存通行尺寸，不改变落地碰撞和枢轴。
    if not Half and UE.IsValid(self.StaticMesh) then
        local Mesh = self.StaticMesh.StaticMesh
        if UE.IsValid(Mesh) then
            if self.PassageFallbackMesh ~= Mesh or not self.PassageFallbackHalf then
                self.PassageFallbackHalf = self:ReadMeshBounds(Mesh)
                self.PassageFallbackMesh = Mesh
            end
            Half = self.PassageFallbackHalf
        end
    end
    local Scale = self.OriginalTreasureScale
    if not Half or not Scale or Scale <= 0 then return end
    local Radius = Axis == 1 and math.max(Half.Y,Half.Z) or Axis == 2 and math.max(Half.X,Half.Z)
        or math.max(Half.X,Half.Y)
    if Radius > 0 then return Radius*Scale, 2*Half.Z*Scale end
end

--- 把网格的「底部中心」对到 Actor 原点
--- 执行端：双端可用
---@param Mesh UStaticMesh 已换上的静态网格
---@return boolean 是否完成对齐并记录掉落检测尺寸
function BP_OriginalTreasure_Base:AlignMeshToPivot(Mesh)
    if self.StaticMesh == nil then
        return false
    end

    local Half, Box = self:ReadMeshBounds(Mesh)
    if not Half then
        ugcprint("[BP_OriginalTreasure_Base] 取不到网格包围盒，跳过枢轴校正")
        return false
    end

    local OffsetX = -(Box.Min.X + Box.Max.X) * 0.5
    local OffsetY = -(Box.Min.Y + Box.Max.Y) * 0.5
    local OffsetZ = -Box.Min.Z

    -- 保留模型本身的半尺寸，落地时再应用本件宝物的实际缩放，不计入头顶标牌。
    self.DropMeshHalfSize = Half
    self.GroundMeshOffset = Vector.New(OffsetX, OffsetY, OffsetZ)
    if not UE.IsValid(self.HandPawn) then
        self.StaticMesh:K2_SetRelativeLocation(self.GroundMeshOffset, false, nil, true)
    end
    return true
end

--- 类型同步后应用原始外观
--- 执行端：仅客户端（复制属性回调）
function BP_OriginalTreasure_Base:OnRep_OriginalTreasureAppearanceTypeID()
    if UGCGameSystem.IsServer() then return end
    self:ApplyOriginalTreasureMesh()
    self:ApplyOriginalTreasureScale()
end

-- ⭐ 外观缩放：按抽取的尺寸做 XYZ 统一缩放 ⭐

--- 写入原始宝物的缩放值并立即在本端生效；表里没配或填了 0/负数按 1 处理
--- （缩放 0 会让原始宝物隐形、碰撞也退化，不能照搬）
--- 执行端：仅服务端
---@param Scale number 尺寸表抽取的缩放值
---@return boolean 是否成功设置缩放
function BP_OriginalTreasure_Base:SetOriginalTreasureScale(Scale)
    if not UGCGameSystem.IsServer() then
        return false
    end

    local S = tonumber(Scale)
    if S == nil or S <= 0 then
        S = 1
    end

    self.OriginalTreasureScale = S
    self:ApplyOriginalTreasureScale()
    -- 换抱会复用当前 Actor，持有者不变时也按宝物来源刷新移速。
    local Holder = tonumber(self.HolderKey) or 0
    if Holder > 0 then
        self:UpdateCarrySpeed(UGCGameSystem.GetPlayerControllerByPlayerKey(Holder), true)
    end

    return true
end

--- 应用 XYZ 统一缩放（服务端/客户端都会调用）
--- 用 Actor 缩放而不是网格组件的相对缩放：Actor 缩放会连带缩放网格的相对偏移，
--- 这样 AlignMeshToPivot 的「底部对齐原点」在任意缩放下依然成立
--- 执行端：双端可用
function BP_OriginalTreasure_Base:ApplyOriginalTreasureScale()
    local Scale = self.OriginalTreasureScale
    self:SetActorScale3D(Vector.New(Scale, Scale, Scale))
end

--- 缩放值同步过来后应用
--- 执行端：仅客户端（复制属性回调）
function BP_OriginalTreasure_Base:OnRep_OriginalTreasureScale()
    self:ApplyOriginalTreasureScale()
end

-- ⭐ 状态 ⭐
--- 切换原始宝物状态（Free / Held / Incubating），状态是同步属性，客户端会自动收到
--- 执行端：仅服务端
---@param NewState number 目标状态，取本类定义的 STATE_* 常量
function BP_OriginalTreasure_Base:SetState(NewState)
    if not UGCGameSystem.IsServer() then
        return
    end

    if self.OriginalTreasureState == NewState then return end
    self.OriginalTreasureState = NewState
    self:RefreshStatePresentation()
end

--- 原始宝物是否处于 Free 状态（在地上，任何玩家可拾取）
--- 执行端：双端可用
---@return boolean 宝物是否处于可自由拾取状态
function BP_OriginalTreasure_Base:IsFree()
    return self.OriginalTreasureState == self.STATE_FREE
end

--- 原始宝物是否处于 Held 状态（被玩家持有）
--- 执行端：双端可用
---@return boolean 宝物是否由玩家抱着
function BP_OriginalTreasure_Base:IsHeld()
    return self.OriginalTreasureState == self.STATE_HELD
end

--- 原始宝物是否处于 Incubating 状态（鉴定中，放下后不可取回）
--- 执行端：双端可用
---@return boolean 宝物是否正在鉴定
function BP_OriginalTreasure_Base:IsIncubating()
    return self.OriginalTreasureState == self.STATE_INCUBATING
end

--- 原始宝物是否处于 Hatched 状态（鉴定计时结束，等待主人点「完成鉴定」）
--- 该状态的原始宝物不会被拾取、不会被放下逻辑打回 Free，也不会再次进入鉴定
--- 执行端：双端可用
---@return boolean 倒计时是否结束且仍待玩家领取
function BP_OriginalTreasure_Base:IsHatched()
    return self.OriginalTreasureState == self.STATE_HATCHED
end

-- 倒计时结束后仍可变异。点击完成鉴定开始展演时，状态可能暂时仍是 Hatched。
--- 检查是否仍允许使用变异石。
--- 执行端：双端可用
---@return boolean 是否仍允许使用变异石
function BP_OriginalTreasure_Base:CanReceiveMutation()
    return not self.bShowcaseActive and (self:IsIncubating() or self:IsHatched())
end

--- 原始宝物是否处于 Showcase 状态（展演中：宝物已生成、原始宝物已隐藏，等玩家收进展馆）
--- 执行端：双端可用
---@return boolean 是否处于鉴定结果展演状态
function BP_OriginalTreasure_Base:IsShowcase()
    return self.OriginalTreasureState == self.STATE_SHOWCASE
end

-- ⭐ 属性同步回调 ⭐
--- 根据同步状态更新客户端表现。
--- 执行端：仅客户端
function BP_OriginalTreasure_Base:OnRep_OriginalTreasureState()
    if UGCGameSystem.IsServer() then return end
    self:RefreshStatePresentation()
end

-- 状态和落点可能分批到达。只修正根组件，手部动画仍由 Pawn 负责恢复模型。
--- 解除残留挂接并应用鉴定位置与朝向。
--- 执行端：仅客户端
function BP_OriginalTreasure_Base:ApplyAppraisalLocation()
    if UGCGameSystem.IsServer() then return end
    if not self:IsIncubating() and not self:IsHatched() and not self:IsShowcase() then return end
    local Pos = self.AppraisalLocation
    if not Pos or not Pos.X or not Pos.Y or not Pos.Z then return end
    if not Pos.Pitch or not Pos.Yaw or not Pos.Roll then return end
    local Root = UGCActorComponentUtility.GetRootComponent(self)
    if not UE.IsValid(Root) then return end
    if UE.IsValid(Root:GetAttachParent()) then
        local Keep = EDetachmentRule.KeepWorld
        Root:K2_DetachFromComponent(Keep, Keep, Keep, false)
        if UE.IsValid(Root:GetAttachParent()) then
            ugcprint("[BP_OriginalTreasure_Base] 鉴定解除挂接失败 TypeID=" .. tostring(self.TypeID))
            return
        end
    end
    self:K2_SetActorLocation(Vector.New(Pos.X, Pos.Y, Pos.Z), false, nil, true)
    local Rotation = Rotator.New(0, 0, 0)
    Rotation.Pitch, Rotation.Yaw, Rotation.Roll = Pos.Pitch, Pos.Yaw, Pos.Roll
    self:K2_SetActorRotation(Rotation, true)
end

--- 发布当前落点并递增落点序号。
function BP_OriginalTreasure_Base:SyncDropLocation()
    if not UGCGameSystem.IsServer() then return end
    local Pos = UGCActorComponentUtility.GetActorLocation(self)
    if not Pos then return end
    -- 连续回到同一生成点时，坐标相同也要通知客户端解除附着。
    self.DropSequence = (self.DropSequence or 0) + 1
    self.DropLocation = { X = Pos.X, Y = Pos.Y, Z = Pos.Z, Seq = self.DropSequence }
end

-- 同帧的落点、持有者和状态回调只安排一次，等本帧附着同步结束后再处理。
--- 将自由状态下的落点修正排到下一次回调。
function BP_OriginalTreasure_Base:QueueDropLocation()
    if UGCGameSystem.IsServer() then return end
    if self.DropLocationTimer or not self:IsFree() or self.HolderKey ~= 0 then return end
    local Pos = self.DropLocation
    if not Pos or not Pos.Seq or Pos.Seq == self.AppliedDropSequence then return end
    self.DropLocationTimer = UGCTimerUtility.CreateLuaTimer(-1, function()
        if not UE.IsValid(self) then return end
        self.DropLocationTimer = nil
        self:ApplyDropLocation()
    end, false)
end

--- 按最新同步落点修正自由宝物的位置。
function BP_OriginalTreasure_Base:ApplyDropLocation()
    if UGCGameSystem.IsServer() then return end
    if not self:IsFree() or self.HolderKey ~= 0 then return end
    local Pos = self.DropLocation
    if not Pos or not Pos.Seq or Pos.Seq == self.AppliedDropSequence then return end
    if not Pos.X or not Pos.Y or not Pos.Z then return end
    local Root = UGCActorComponentUtility.GetRootComponent(self)
    if not UE.IsValid(Root) then return end
    local Parent = Root:GetAttachParent()
    local Before = UGCActorComponentUtility.GetActorLocation(self)
    if UE.IsValid(Parent) then
        -- UGCActorComponentUtility.DetachFromParent 仅服务端生效。
        local Keep = EDetachmentRule.KeepWorld
        Root:K2_DetachFromComponent(Keep, Keep, Keep, false)
        if UE.IsValid(Root:GetAttachParent()) then
            ugcprint("[OriginalTreasureDrop] detach failed seq=" .. tostring(Pos.Seq))
            return
        end
    end
    local Moved = self:K2_SetActorLocation(Vector.New(Pos.X, Pos.Y, Pos.Z), false, nil, true)
    local Actual = UGCActorComponentUtility.GetActorLocation(self)
    if not Actual then return end
    local MeshPos = UE.IsValid(self.StaticMesh) and self.StaticMesh:K2_GetComponentLocation()
    --- 格式化三维坐标供落点日志使用。
    ---@param V FVector|nil 用于输出日志的坐标（厘米）
    ---@return string 保留两位小数的坐标，缺失时为 nil 文本
    local function XYZ(V)
        return V and string.format("(%.2f,%.2f,%.2f)", V.X, V.Y, V.Z) or "nil"
    end
    ugcprint(string.format("[OriginalTreasureDrop] seq=%s parent=%s->%s before=%s target=%s actual=%s mesh=%s",
        tostring(Pos.Seq), tostring(Parent), tostring(Root:GetAttachParent()), XYZ(Before), XYZ(Pos), XYZ(Actual), XYZ(MeshPos)))
    if Moved and not UE.IsValid(Root:GetAttachParent()) then self.AppliedDropSequence = Pos.Seq end
end

--- 收到落点更新后安排位置修正。
function BP_OriginalTreasure_Base:OnRep_DropLocation()
    if UGCGameSystem.IsServer() then return end
    self:QueueDropLocation()
end

--- 收到鉴定位置后更新模型并允许立即复查距离。
--- 执行端：仅客户端
function BP_OriginalTreasure_Base:OnRep_AppraisalLocation()
    if UGCGameSystem.IsServer() then return end
    self.NextDistanceCheck = nil
    self:ApplyAppraisalLocation()
end

local IncubateOwnerMessage

--- 客户端交互组件按同步的归属筛选可鉴定、可收取的宝物。
--- 执行端：仅客户端
function BP_OriginalTreasure_Base:OnRep_IncubateOwnerKey()
    if UGCGameSystem.IsServer() then return end
    IncubateOwnerMessage = IncubateOwnerMessage or UGCGenericMessageSystem.RegisterUserDefinedMessage("YX.OriginalTreasure.IncubateOwnerKeyChanged")
    if not IncubateOwnerMessage then return end
    UGCGenericMessageSystem.BroadcastUserDefinedGlobalMessage(IncubateOwnerMessage, self.IncubateOwnerKey, self)
end

--- 收到新计时数据后允许标牌立即复查距离。
--- 执行端：仅客户端
function BP_OriginalTreasure_Base:OnRep_IncubateClock()
    if UGCGameSystem.IsServer() then return end
    self.NextDistanceCheck = nil
end

--- 持有者变更回调（客户端）：只广播全局消息，使用方按自己的 Key 判断是否与自己有关
--- 执行端：仅客户端（复制属性回调）
function BP_OriginalTreasure_Base:OnRep_HolderKey()
    if UGCGameSystem.IsServer() then return end
    local New = tonumber(self.HolderKey) or 0
    local Prev = tonumber(self.LastHolderKey) or 0
    self.LastHolderKey = New
    if New == 0 then self:QueueDropLocation() end
    if New > 0 then self:ApplyOriginalTreasureScale() end
    self:NotifyHolderKeyChanged(New, Prev)
end

--- 摇晃播次同步过来：本端播一次演出（StartPlay 不参与网络复制，只能各端自己播）
--- 执行端：仅客户端（复制属性回调）
function BP_OriginalTreasure_Base:OnRep_ShakeSeq()
    self:PlayShakeAnim()
end

--- 是否被指定玩家持有
--- 执行端：双端可用
---@param PlayerKey number 玩家 PlayerKey
---@return boolean 指定玩家是否持有本件宝物
function BP_OriginalTreasure_Base:IsHeldByKey(PlayerKey)
    local Holder = tonumber(self.HolderKey) or 0

    return Holder ~= 0 and Holder == tonumber(PlayerKey)
end

--- 是否已被某玩家占用（有持有者）；用于拾取判定的加固
--- 执行端：双端可用
---@return boolean 是否已记录非零持有者
function BP_OriginalTreasure_Base:IsOccupied()
    return (tonumber(self.HolderKey) or 0) ~= 0
end

-- 屏幕空间标牌只在鉴定中显示，按角色距离（厘米）限制可见范围。
local DefaultWidgetShowDistance = 500
BP_OriginalTreasure_Base.WidgetShowDistance = DefaultWidgetShowDistance

-- 鉴定期间固定在同步落点；落点尚未同步时临时读取实际位置。
--- 按角色与鉴定落点的三维距离判断标牌可见范围。
--- 执行端：双端可用
---@param PawnLocation FVector 角色世界坐标（厘米）
---@return boolean 角色是否在标牌显示范围内
function BP_OriginalTreasure_Base:IsLocalPawnNearOriginalTreasure(PawnLocation)
    if not PawnLocation then return false end
    local OriginalTreasureLocation = self.AppraisalLocation
    if not OriginalTreasureLocation or not OriginalTreasureLocation.X
        or not OriginalTreasureLocation.Y or not OriginalTreasureLocation.Z then
        OriginalTreasureLocation = UGCActorComponentUtility.GetActorLocation(self)
    end
    if not OriginalTreasureLocation then return false end

    local DX = PawnLocation.X - OriginalTreasureLocation.X
    local DY = PawnLocation.Y - OriginalTreasureLocation.Y
    local DZ = PawnLocation.Z - OriginalTreasureLocation.Z
    local MaxDistance = tonumber(self.WidgetShowDistance) or DefaultWidgetShowDistance

    return (DX * DX + DY * DY + DZ * DZ) <= (MaxDistance * MaxDistance)
end

--- 显示/隐藏鉴定进度标牌（幂等：状态没变不重复设置）
--- 仅由本地标牌更新流程调用。
--- 执行端：双端可用
---@param bVisible boolean true = 显示标牌
function BP_OriginalTreasure_Base:SetProgressWidgetVisible(bVisible)
    if self.bProgressWidgetVisible == bVisible or not UE.IsValid(self.Widget) then
        return
    end

    self.bProgressWidgetVisible = bVisible
    UGCActorComponentUtility.SetComponentVisible(self.Widget, bVisible)
end

--- 把剩余时间与总时长推给标牌 UI（BPWidget_AuthenticateProgress:SetIncubateProgress）
--- 供客户端和主机的本地标牌使用。
--- 执行端：双端可用
---@param Remain number 剩余秒数
---@param Total number 鉴定总时长（秒）
function BP_OriginalTreasure_Base:RefreshProgressWidget(Remain, Total)
    if not UE.IsValid(self.Widget) then
        return
    end

    local UserWidget = self.CachedProgressWidget
    if not UE.IsValid(UserWidget) then
        UserWidget = UGCWidgetUtility.GetWidgetComponentUserWidget(self.Widget)
        if not UE.IsValid(UserWidget) then return end
        self.CachedProgressWidget = UserWidget
    end

    -- 展示逻辑（进度条填充、倒计时文本格式）都在 UI 侧，这里只推数值
    UserWidget:SetIncubateProgress(Remain, Total)
end

-- 远处降低距离复查频率，始终按服务端时间计算，不累积本地计时误差。
--- 根据共享的玩家位置和服务器时间刷新鉴定标牌。
--- 执行端：双端可用（客户端和主机刷新本地标牌）
---@param Origin FVector 观察者世界坐标（厘米）
---@param Now number 当前时间（秒）
function BP_OriginalTreasure_Base:TickIncubateWidget(Origin, Now)
    -- 挂接复制可能晚于鉴定状态，保持原来的纠偏频率。
    if not UGCGameSystem.IsServer() and UE.IsValid(self:GetAttachParentActor()) then
        self:ApplyAppraisalLocation()
    end
    if self.NextDistanceCheck and Now < self.NextDistanceCheck then return end
    local Clock = self.IncubateClock
    if not Clock or not Clock.FinishAt or not Clock.Total or not Origin then
        self:SetProgressWidgetVisible(false)
        return
    end
    if not self:IsLocalPawnNearOriginalTreasure(Origin) then
        self.NextDistanceCheck = Now + FarCheckInterval
        self:SetProgressWidgetVisible(false)
        return
    end
    self.NextDistanceCheck = nil
    self:SetProgressWidgetVisible(true)
    local Remain = GameData.AppraisalWork(Clock.FinishAt, Clock.NightEnd, Now)
    self:RefreshProgressWidget(Remain, Clock.Total)
end

--- 广播持有者变更供搬运动画使用。
--- 执行端：双端可用
---@param NewHolderKey number 新持有者的玩家标识，0 表示无人持有
---@param PreviousHolderKey number 上一位持有者的玩家标识
function BP_OriginalTreasure_Base:NotifyHolderKeyChanged(NewHolderKey, PreviousHolderKey)
    UGCGenericMessageSystem.BroadcastUserDefinedGlobalMessage("YX.OriginalTreasure.HolderKeyChanged", NewHolderKey, PreviousHolderKey)
end
-- ⭐ 拾取/放下（仅服务端） ⭐
-- 仅供本文件使用。拾取、换抱、归还背包、鉴定和销毁共用同一条移速更新路径。
--- 按野外宝物的负重调整或恢复移动速度。
---@param Controller UGCPlayerController_C 所属玩家控制器
---@param bHeld boolean 是否正在抱持宝物
function BP_OriginalTreasure_Base:UpdateCarrySpeed(Controller, bHeld)
    if not UGCGameSystem.IsServer() then return end
    local Runner = UE.IsValid(Controller) and Controller.YXRunningMachineComponent or nil
    if not UE.IsValid(Runner) then return end
    local bFieldTreasure = bHeld and not self.BagSlot and not self.bStoredInBag
    local AreaID = self.Config and self.Config.AreaID
    local LoadSize = GameData.IsCoffin(self.TypeID) and StealXConfig.OriginalTreasure.MaxSize or self.OriginalTreasureScale
    local Multiplier = bFieldTreasure and GameData.GetTreasureSpeedMultiplier(AreaID, LoadSize) or 1
    Runner:SetTreasureSpeedMultiplier(Multiplier)
end

-- 在写入实际持有者后，通知涉及的两个玩家重新读取宝物持有状态。
--- 更新持有者并处理新旧持有者的速度与表现。
--- 执行端：仅服务端
---@param NewHolderKey number 新持有者的玩家标识，0 表示无人持有
function BP_OriginalTreasure_Base:SetHolderKey(NewHolderKey)
    if not UGCGameSystem.IsServer() then return end
    local PreviousHolderKey = tonumber(self.HolderKey) or 0
    if PreviousHolderKey == NewHolderKey then return end
    self.HolderKey = NewHolderKey
    for _, PlayerKey in ipairs({PreviousHolderKey, NewHolderKey}) do
        if PlayerKey > 0 then
            local Controller = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
            self:UpdateCarrySpeed(Controller, PlayerKey == NewHolderKey)
            if UE.IsValid(Controller) and Controller.RefreshGuardianArrowOwnership then
                Controller:RefreshGuardianArrowOwnership()
            end
        end
    end
    self:NotifyHolderKeyChanged(NewHolderKey, PreviousHolderKey)
end

--- 拾取后由 HolderKey 驱动各客户端的手持表现。
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn 拾取者
---@return boolean 是否拾取成功
function BP_OriginalTreasure_Base:PickUpByPawn(Pawn)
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
    -- 否则会留下「状态是 Held、HolderKey 还是 0」的死原始宝物——谁都拾不起来
    local HolderKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)) or 0
    if HolderKey == 0 then
        ugcprint("[BP_OriginalTreasure_Base] 拾取失败：取不到拾取者的 PlayerKey")
        return false
    end

    -- 与宝物一致，先移到角色头顶，再保持世界变换附着。
    local Pos = UGCActorComponentUtility.GetActorLocation(Pawn)
    local OldPos = UGCActorComponentUtility.GetActorLocation(self)
    if not Pos or not OldPos then return false end
    UGCActorComponentUtility.SetActorLocation(self, Vector.New(Pos.X, Pos.Y, Pos.Z + self.CarryOffsetZ))
    local Keep = EAttachmentRule.KeepWorld
    UGCActorComponentUtility.AttachToActor(self, Pawn, Keep, Keep, Keep, "")
    if self:GetAttachParentActor() ~= Pawn then
        UGCActorComponentUtility.SetActorLocation(self, OldPos)
        ugcprint("[BP_OriginalTreasure_Base] 抱起失败，未附着到角色 PlayerKey=" .. tostring(HolderKey))
        return false
    end

    -- 关卡手摆的原始宝物没有生成点，查不到落点时退回上一次拾取位置。
    self.LastPickupLocation = OldPos
    self:ApplyOriginalTreasureScale()
    self.DropLocation = {}
    self:SetHolderKey(HolderKey)
    self:SetState(self.STATE_HELD)
    local Spawn = self.OriginalTreasureSpawnArea
    if UE.IsValid(Spawn) and UE.IsValid(Spawn.AreaActor) then
        Spawn.AreaActor:QueueGuardianTreasure(self)
    end
    NewGuide.Notify("originalTreasure",self,HolderKey)

    return true
end

-- 复用角色头顶携带的偏移和引擎附着同步，门卫不占用玩家 HolderKey。
--- 尝试让门卫携带原始宝物。
---@param Guardian BP_Guardian_Base_C 回收宝物的门卫
---@return boolean 门卫是否成功接管
function BP_OriginalTreasure_Base:CarryByGuardian(Guardian)
    if not UGCGameSystem.IsServer() then return false end
    if not self:IsFree() or self:IsOccupied() or not self.OriginalTreasureSpawnLocation then return false end
    local Old = self:K2_GetActorLocation()
    local Pos = Guardian:K2_GetActorLocation()
    UGCActorComponentUtility.SetActorLocation(self, Vector.New(Pos.X, Pos.Y, Pos.Z + self.CarryOffsetZ))
    local Keep = EAttachmentRule.KeepWorld
    UGCActorComponentUtility.AttachToActor(self, Guardian, Keep, Keep, Keep, "")
    if self:GetAttachParentActor() ~= Guardian then
        UGCActorComponentUtility.SetActorLocation(self, Old)
        return false
    end
    self.DropLocation = {}
    self:SetState(self.STATE_GUARDIAN)
    self:ApplyOriginalTreasureScale()
    return true
end

--- 在指定位置解除门卫携带并结算归还。
---@param Location FVector 目标世界坐标（厘米）
function BP_OriginalTreasure_Base:ReleaseFromGuardian(Location)
    if not UGCGameSystem.IsServer() then return end
    if self.OriginalTreasureState ~= self.STATE_GUARDIAN then return end
    UGCActorComponentUtility.DetachFromParent(UGCActorComponentUtility.GetRootComponent(self), true, false)
    if Location then UGCActorComponentUtility.SetActorLocation(self, Location) end
    self:SetState(self.STATE_FREE)
    self:SyncDropLocation()
end

-- 大厅写档后沿用当前附着和持有者，转为背包手持物。
--- 绑定从背包抱出的原始宝物与对应格子。
--- 执行端：仅服务端
---@param PC UGCPlayerController_C 所属玩家控制器
---@param Slot number 宝物背包槽位序号
function BP_OriginalTreasure_Base:BindStoredOriginalTreasure(PC, Slot)
    if not UGCGameSystem.IsServer() then return end
    self.BagController = PC
    self.BagSlot = Slot
    PC.HeldOriginalTreasureSlot = Slot
    self:UpdateCarrySpeed(PC, true)
    local SpawnArea = self.OriginalTreasureSpawnArea
    if UE.IsValid(SpawnArea) and UE.IsValid(SpawnArea.AreaActor) then
        SpawnArea.AreaActor:RemoveGuardianTask(self.GuardianTask)
        SpawnArea.AreaActor:OnOriginalTreasureHoldCheck()
    end
    self.OriginalTreasureSpawnArea = nil
    self.OriginalTreasureSpawnLocation = nil
    if SpawnArea then NewGuide.Notify("lost", self, SpawnArea) end
end

--- 解除本实例占用的手持背包格引用。
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:ReleaseBagSlot()
    if not UGCGameSystem.IsServer() then return end
    local PC = self.BagController
    if UE.IsValid(PC) and PC.HeldOriginalTreasureSlot == self.BagSlot then
        PC.HeldOriginalTreasureSlot = 0
    end
    self.BagController = nil
    self.BagSlot = nil
end

-- 背包手持物只在场景中临时展示，不允许落地成为可被他人拾取的物品。
--- 收回从背包取出的临时实例。
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:ReturnToBag()
    if not UGCGameSystem.IsServer() or not self.BagSlot then return end
    self.bStoredInBag = true
    self:ReleaseBagSlot()
    self:SetHolderKey(0)
    UGCActorComponentUtility.DestroyActor(self)
end

-- 仅供本文件使用。背包展示物和正在入包的宝物都不参与公开掉落。
--- 检查当前持有的原始宝物能否掉落到场景中。
---@return boolean 当前持有的原始宝物能否掉落到场景中
function BP_OriginalTreasure_Base:CanDropInWorld()
    if not UGCGameSystem.IsServer() then return false end
    return self:IsHeld() and not self.BagSlot and not self.bStoredInBag and not self.bStoringInBag
end

-- 仅供本文件使用。地面、侧向通路和容纳空间共用忽略列表，避免重叠玩家挡住全部候选点。
--- 搜索脚下、周边或绳底附近的安全落点。
---@param Pawn UGCPlayerPawn_C 目标玩家角色
---@param Origin FVector|nil 掉落搜索起点（厘米）
---@param RopeBottom FVector|nil 绳索下探终点（厘米）
---@return FVector|nil 落点世界坐标，找不到时尝试生成点或上次拾取位置
---@return number|nil 抬高模型前的地面高度，供守卫导航使用
function BP_OriginalTreasure_Base:FindDropLocation(Pawn, Origin, RopeBottom)
    if not UGCGameSystem.IsServer() then return end
    local Ignored = {Pawn, self}
    local NearbyRope
    -- if RopeBottom and UE.IsValid(Pawn.YXRopeClimbingComponent) then
    --     NearbyRope = Pawn.YXRopeClimbingComponent:GetCurrentRope()
    -- end
    -- if not UE.IsValid(NearbyRope) then
    --     local Best = Landing.LandingMinRopeDistance^2
    --     for _, Actor in Rope.ActiveRopes() do
    --         local Pos = Actor:K2_GetActorLocation()
    --         local Distance = (Origin.X - Pos.X)^2 + (Origin.Y - Pos.Y)^2
    --         if Distance <= Best and Actor.SdfRopeInfo then
    --             NearbyRope, Best = Actor, Distance
    --         end
    --     end
    -- end
    local Info = UE.IsValid(NearbyRope) and NearbyRope.SdfRopeInfo
    local Spawn = self.OriginalTreasureSpawnArea
    local Area = UE.IsValid(Spawn) and Spawn.AreaActor
    local Guardian = Info and UE.IsValid(Area) and Area:GetGuardian() or nil
    if Guardian then Ignored[#Ignored + 1] = Guardian end
    local Game = UGCGameSystem.GetGameState()
    local Volume = UE.IsValid(Game) and Game:GetSpecialBlockingVolume() or nil
    if UE.IsValid(Volume) then Ignored[#Ignored + 1] = Volume end
    for _, Player in pairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        if Player ~= Pawn and UE.IsValid(Player) then Ignored[#Ignored + 1] = Player end
    end
    local Capsule = Pawn.CapsuleComponent
    local HalfHeight = UE.IsValid(Capsule) and Capsule:GetScaledCapsuleHalfHeight()
        or UGCPawnAttrSystem.GetStandHalfHeight(Pawn) or FallbackPawnHalfHeight
    local Hit = UGCObjectUtility.NewStruct("HitResult")
    local PawnClass = UGCObjectUtility.FindClass("Pawn")
    local Channel = ECollisionChannel.ECC_Pawn
    local Rotation = UGCActorComponentUtility.GetActorRotation(self)
    local Yaw = Rotation and Rotation.Yaw or 0
    local Orientation = Rotator.New(0, Yaw, 0)
    local Cos, Sin = math.cos(math.rad(Yaw)), math.sin(math.rad(Yaw))
    local Size = self.DropMeshHalfSize or FallbackHalfSize
    local Scale = self.OriginalTreasureScale
    local Half = Vector.New(Size.X * Scale, Size.Y * Scale, Size.Z * Scale)

    local GuardCapsule = Guardian and Guardian.CapsuleComponent
    local Radius = UE.IsValid(GuardCapsule) and GuardCapsule:GetScaledCapsuleRadius()
    local GuardHalf = Radius and GuardCapsule:GetScaledCapsuleHalfHeight()
    local Walkable = Guardian and UE.IsValid(Guardian.CharacterMovement)
        and Guardian.CharacterMovement:K2_GetWalkableFloorZ() or DropMinNormalZ

    -- 中心射线可能只打到洞口窄边，检查门卫胶囊及脚下四周的支撑。
    local function CanRecover(X, Y, FloorZ, NormalZ, Z)
        if not Radius then return true end
        if NormalZ < Walkable then return false end
        local RestZ = FloorZ + GuardHalf - Radius + Radius / NormalZ
        local Ok, Contact = UGCSceneQueryUtility.QueryByCapsuleSingle(self,
            Vector.New(X, Y, RestZ + 10), Vector.New(X, Y, RestZ - 4),
            ESceneQueryType.Teleport, Radius, GuardHalf, Ignored, true)
        if not Landing.IsStandableHit(Ok, Contact, Walkable, PawnClass)
            or math.abs(Contact.Location.Z - GuardHalf - Z) > Guardian.ReturnHomeHeightTolerance then return false end
        for _, Dir in ipairs(DropDirections) do
            local PX, PY = X + Dir[1] * Radius, Y + Dir[2] * Radius
            local Supported = UGCSceneQueryUtility.QueryByLineWithChannel(Hit, self, Vector.New(PX, PY, FloorZ + Radius),
                Vector.New(PX, PY, FloorZ - Radius), Ignored, Channel)
            if not Landing.IsStandableHit(Supported, Hit, Walkable, PawnClass) then return false end
        end
        return true
    end

    --- 检查候选位置的坡度、高差、遮挡与容纳空间。
    ---@param From FVector 搜索起点的世界坐标（厘米）
    ---@param X number 候选落点的世界 X 坐标（厘米）
    ---@param Y number 候选落点的世界 Y 坐标（厘米）
    ---@param LowestZ number 可接受的最低世界高度（厘米）
    ---@param bOutside boolean 是否要求落点位于阻挡区外
    ---@return FVector|nil 通过全部检测的落地坐标
    local function Candidate(From, X, Y, LowestZ, bOutside)
        local Start = Vector.New(X, Y, From.Z)
        local Finish = Vector.New(X, Y, math.min(From.Z - self.DropTraceDepth, LowestZ - 1))
        if not UGCSceneQueryUtility.QueryByLineWithChannel(Hit, self, Start, Finish, Ignored, Channel)
            or not Hit.bBlockingHit or Hit.bStartPenetrating then return end
        local Normal = Hit.ImpactNormal
        if not Normal or Normal.Z < DropMinNormalZ or not Hit.ImpactPoint then return end
        if Hit.Actor and UE.IsValid(PawnClass) then
            local bResolved, Actor = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr, Hit.Actor)
            if not bResolved then Actor = Hit.Actor end
            if UE.IsValid(Actor) and UGCObjectUtility.IsA(Actor, PawnClass) then return end
        end
        local FloorZ, NormalZ = Hit.ImpactPoint.Z, Normal.Z
        if FloorZ < LowestZ or FloorZ > From.Z - HalfHeight + self.DropMaxHeightDelta then return end

        -- 网格底部中心已对齐原点。按斜面在底框四角的最大高差抬高，避免上坡侧陷地。
        local Rise = (math.abs(Normal.X * Cos + Normal.Y * Sin) * Half.X
            + math.abs(Normal.Y * Cos - Normal.X * Sin) * Half.Y) / Normal.Z
        local Z = FloorZ + Rise + self.DropGroundOffsetZ
        if Z > From.Z then return end
        local CenterZ = Z + Half.Z
        if bOutside then
            local Target = Vector.New(X, Y, math.min(From.Z, CenterZ))
            if UGCSceneQueryUtility.QueryByLineWithChannel(Hit, self, From, Target, Ignored, Channel) then return end
        end
        -- 从接触容差上方扫到容差边界，避免把承托地面当作障碍物。
        local CheckZ = CenterZ + DropContactGap
        local bBlocked = UGCSceneQueryUtility.QueryByBoxSingle(self, Vector.New(X, Y, CheckZ + 1),
            Vector.New(X, Y, CheckZ), ESceneQueryType.PlayerPawn, Half, Orientation, Ignored, true)
        if bBlocked or not CanRecover(X, Y, FloorZ, NormalZ, Z) then return end
        return Vector.New(X, Y, Z), FloorZ
    end

    --- 优先检查中心，再比较周边候选点的高差。
    ---@param From FVector 搜索起点的世界坐标（厘米）
    ---@param LowestZ number 可接受的最低世界高度（厘米）
    ---@return FVector|nil 当前搜索起点附近最合适的落点
    local function Search(From, LowestZ)
        local Center, CenterFloor = Candidate(From, From.X, From.Y, LowestZ, false)
        if Center then return Center, CenterFloor end
        local Best, BestDelta, BestFloor
        for _, Direction in ipairs(DropDirections) do
            local Point, FloorZ = Candidate(From, From.X + Direction[1] * self.DropSearchRadius,
                From.Y + Direction[2] * self.DropSearchRadius, LowestZ, true)
            if Point then
                local Delta = math.abs(Point.Z - (From.Z - HalfHeight))
                if not BestDelta or Delta < BestDelta then Best, BestDelta, BestFloor = Point, Delta, FloorZ end
            end
        end
        return Best, BestFloor
    end

    local Ground, GroundZ
    if RopeBottom then
        -- 生成绳时可能探到斜洞侧壁，优先使用门卫下降时的洞底判定。
        local BottomZ = RopeBottom.Z
        if Guardian then
            local FloorZ = Guardian:FindSdfRopeFloorZ(NearbyRope.SdfRopeTerrain, RopeBottom.X, RopeBottom.Y,
                Info.top, Info.minimum - Guardian.ropeFloorProbeRange, Pawn)
            if FloorZ then BottomZ = FloorZ end
        end
        if not Guardian or BottomZ < Info.top - Guardian.RopeClimbDepth then
            local Base = Vector.New(RopeBottom.X, RopeBottom.Y, BottomZ + HalfHeight)
            Ground, GroundZ = Search(Base, BottomZ - self.DropMaxHeightDelta)
        end
    end
    -- 绳底无安全位置时，避免把半空中的洞壁平台当成落点。
    local SurfaceLimit = Guardian and Info.top - Guardian.RopeClimbDepth
    local NearSurface = SurfaceLimit and Origin.Z >= SurfaceLimit
    if not Ground and (not RopeBottom or not Guardian or NearSurface) then
        local LowestZ = Origin.Z - HalfHeight - self.DropMaxHeightDelta
        if NearSurface then LowestZ = math.max(LowestZ, SurfaceLimit) end
        Ground, GroundZ = Search(Origin, LowestZ)
    end
    return Ground or self.OriginalTreasureSpawnLocation or self.LastPickupLocation, GroundZ
end

--- 普通放下和强制掉落传入位置快照。死亡、离线和鉴定保留原落点规则。
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn 放下者（无效时只脱离携带，不改位置）
---@param bForAppraisal boolean|nil 仅鉴定允许从背包移出，须先写档成功。
---@param DropOrigin FVector|nil 服务端在放下或受击时记录的角色中心。
---@param RopeBottom FVector|nil 受击时所在绳索的下探终点。
---@param bSettleByArea boolean|nil 主动放下或门卫命中时按落点决定是否由门卫回收。
---@return boolean 是否成功放下
function BP_OriginalTreasure_Base:DropByPawn(Pawn, bForAppraisal, DropOrigin, RopeBottom, bSettleByArea)
    if not UGCGameSystem.IsServer() then return false end
    if bForAppraisal then
        if not self:IsHeld() then return false end
        if not self.BagSlot then
            ugcprint("[BP_OriginalTreasure_Base] 拒绝鉴定未从背包取出的原始宝物 HolderKey=" .. tostring(self.HolderKey))
            return false
        end
    elseif not self:CanDropInWorld() then
        return false
    end
    local Ground, GroundZ
    if DropOrigin and not bForAppraisal then
        Ground, GroundZ = self:FindDropLocation(Pawn, DropOrigin, RopeBottom)
        if not Ground then return false end
    elseif UE.IsValid(Pawn) then
        local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
        if PawnLoc then
            local HalfHeight = UGCPawnAttrSystem.GetStandHalfHeight(Pawn) or FallbackPawnHalfHeight
            Ground = Vector.New(PawnLoc.X, PawnLoc.Y, PawnLoc.Z - HalfHeight + (tonumber(self.DropGroundOffsetZ) or 0))
        end
    end
    if bForAppraisal then
        local State = Ground and UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
        local PC = UE.IsValid(State) and UGCGameSystem.GetPlayerControllerByPlayerState(State) or nil
        local Component = UE.IsValid(PC) and PC.YXOriginalTreasureComponent or nil
        if not UE.IsValid(Component) or not Component:SaveAppraisalStart(State, self, Ground) then
            ugcprint("[BP_OriginalTreasure_Base] 鉴定写档失败，保留手持 TypeID=" .. tostring(self.TypeID))
            if UE.IsValid(PC) and UE.IsValid(PC.YXWidgetMangerComponent) then
                PC.YXWidgetMangerComponent:ShowTipsUI_Server("背包保存失败，请重试鉴定")
            end
            return false
        end
        self:ReleaseBagSlot()
    end
    local Root = UGCActorComponentUtility.GetRootComponent(self)
    if Root then
        UGCActorComponentUtility.DetachFromParent(Root, true, false)
    end

    if Ground then UGCActorComponentUtility.SetActorLocation(self, Ground) end
    self.GuardianPickupFloorZ = bSettleByArea and GroundZ or nil

    self:SetHolderKey(0)
    self:SetState(self.STATE_FREE)

    if not bForAppraisal and (not DropOrigin or bSettleByArea) then
        self:SettleDroppedOriginalTreasure(bSettleByArea)
    elseif self.GuardianTask and UE.IsValid(self.OriginalTreasureSpawnArea) then
        local Area = self.OriginalTreasureSpawnArea.AreaActor
        if UE.IsValid(Area) then
            Area:RemoveGuardianTask(self.GuardianTask)
            Area:OnOriginalTreasureHoldCheck()
        end
    end
    if not bForAppraisal then self:SyncDropLocation() end
    NewGuide.Notify(bForAppraisal and "lost" or "originalTreasure",self,bForAppraisal and self.OriginalTreasureSpawnArea or nil)
    return true
end

-- 由生成点按实际落点决定是否保留回收任务。
--- 根据生成区和落点处理原地保留或归还。
---@param bGuardianRecovery boolean|nil 是否由门卫回收触发
---@return boolean 生成区是否成功处理掉落
function BP_OriginalTreasure_Base:SettleDroppedOriginalTreasure(bGuardianRecovery)
    if not UGCGameSystem.IsServer() then
        return false
    end

    local SpawnArea = self.OriginalTreasureSpawnArea
    if SpawnArea == nil or not UGCObjectUtility.IsObjectValid(SpawnArea) then
        return false
    end

    return SpawnArea:ResolveDroppedOriginalTreasure(self, bGuardianRecovery) == true
end

--- 就地释放：脱离携带、清空持有者并回到 Free 状态（保持在当前位置）
--- 用于持有者异常离开（掉线/PC 销毁）且没有可用 Pawn 落脚的情形，避免原始宝物被“幽灵持有”而无人可拾
--- 落点同样按区域结算，按脱离附着时的当前坐标判（没有 Pawn 可落脚，不贴地面）
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:ReleaseInPlace()
    if not UGCGameSystem.IsServer() then
        return
    end

    if not self:IsHeld() then
        return
    end
    if self.BagSlot then
        self:ReturnToBag()
        return
    end

    local Root = UGCActorComponentUtility.GetRootComponent(self)
    if Root then
        UGCActorComponentUtility.DetachFromParent(Root, true, false)
    end

    self:SetHolderKey(0)
    self:SetState(self.STATE_FREE)

    -- 落点结算：同区域回生成点，跨区域留原地
    self:SettleDroppedOriginalTreasure()
    self:SyncDropLocation()
    NewGuide.Notify("originalTreasure",self)
end

-- ⭐ 鉴定时的围观教授（仅服务端）：鉴定开始时在原始宝物周围环绕生成，鉴定结束/原始宝物销毁时清理 ⭐
-- 本局按路径共享教授和成品类。失败不缓存，下次生成重试。
--- 按资源路径读取本局缓存的蓝图类。
--- 执行端：仅服务端
---@param Path string 资源路径
---@return UClass|nil 加载成功的蓝图类，失败时为空
function BP_OriginalTreasure_Base:GetAppraisalClass(Path)
    if not UGCGameSystem.IsServer() then return end
    local State = self.TreasureState
    local Classes
    if UE.IsValid(State) then
        State.AppraisalClasses = State.AppraisalClasses or {}
        Classes = State.AppraisalClasses
        if UE.IsValid(Classes[Path]) then return Classes[Path] end
    end
    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(Path))
    if not Class then
        ugcprint("[BP_OriginalTreasure_Base] 鉴定类加载失败 Path=" .. tostring(Path))
    elseif Classes then
        Classes[Path] = Class
    end
    return Class
end

--- 获取鉴定用教授蓝图类。
--- 执行端：仅服务端
---@return UClass|nil 教授类，加载失败时为空
function BP_OriginalTreasure_Base:GetProfesserClass()
    if not UGCGameSystem.IsServer() then return end
    return self:GetAppraisalClass(self.ProfesserClassPath)
end

--- 清掉这件原始宝物已生成的围观教授（鉴定完成、原始宝物被销毁时调用，幂等）
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:ClearIncubateProfessers()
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

--- 鉴定开始时在原始宝物周围环绕生成教授：等角度分布、与原始宝物同高、每个都面向原始宝物（模型正面 = 蓝图 +Y）
--- 环绕半径 = ProfesserRadius × sqrt(原始宝物当前 Actor 缩放)（开方衰减，大原始宝物不会离得太远）；教授自身缩放不跟原始宝物变
--- 起始角随机（ProfesserRandomAngle）：每次鉴定时教授站位不同，多个教授之间仍等角不重叠
--- 重复调用会先清掉上一轮的教授，不会越叠越多
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:SpawnIncubateProfessers()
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

    local OriginalTreasureLoc = UGCActorComponentUtility.GetActorLocation(self)
    if OriginalTreasureLoc == nil then
        ugcprint("[BP_OriginalTreasure_Base] 取不到原始宝物的位置，跳过生成围观教授")
        return
    end

    -- 原始宝物的实际缩放：优先读 Actor 缩放（关卡里手摆的原始宝物可能直接在编辑器里缩放过，OriginalTreasureScale 属性反映不出来），
    -- 读不到再退回 OriginalTreasureScale 属性；非正值一律按 1 处理（缩放 0 会让教授全部贴在原始宝物上）
    local OriginalTreasureScale = 1
    local ActorScale = UGCActorComponentUtility.GetActorScale(self)
    if ActorScale ~= nil and tonumber(ActorScale.X) ~= nil and tonumber(ActorScale.X) > 0 then
        OriginalTreasureScale = tonumber(ActorScale.X)
    elseif tonumber(self.OriginalTreasureScale) ~= nil and tonumber(self.OriginalTreasureScale) > 0 then
        OriginalTreasureScale = tonumber(self.OriginalTreasureScale)
    end

    -- 开方衰减：原始宝物缩放 1 → 基准半径；原始宝物缩放 4 → 只拉开到 2 倍（而不是 4 倍）
    local Radius = (tonumber(self.ProfesserRadius) or DefaultProfesserRadius) * math.sqrt(OriginalTreasureScale)
    -- 教授自身缩放不跟原始宝物变：他们是围观者，体型固定
    local Scale = tonumber(self.ProfesserScale) or 1
    local YawOffset = tonumber(self.ProfesserYawOffset) or 0
    -- 随机起始角：不加的话 Count=1 时 Angle 恒为 0，教授每次都落在原始宝物的 +X 侧同一位置
    local BaseAngle = 0
    if self.ProfesserRandomAngle then
        BaseAngle = (tonumber(UGCMathUtility.RandomFloat()) or 0) * 2 * math.pi
    end
    local Spawned = {}

    for i = 1, Count do
        local Angle = BaseAngle + (i - 1) * (2 * math.pi / Count)
        local OffsetX = math.cos(Angle) * Radius
        local OffsetY = math.sin(Angle) * Radius
        local Loc = Vector.New(OriginalTreasureLoc.X + OffsetX, OriginalTreasureLoc.Y + OffsetY, OriginalTreasureLoc.Z)
        -- 朝向原始宝物：模型正面是蓝图 +Y，Actor 的 +Y 在世界中的方向为 (-sinθ, cosθ)，
        -- 令其等于指回原始宝物的 (-cosA, -sinA) → θ = A + 90°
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
    if #Spawned < Count then
        ugcprint(string.format("[BP_OriginalTreasure_Base] 围观教授生成不足 %d/%d", #Spawned, Count))
    end
end

-- ⭐ 鉴定（仅服务端） ⭐
--- 由「在自家领地内放下原始宝物」触发（GM 指令为绕过领地限制的测试手段）
--- 到时后进入等待玩家完成鉴定的状态。
--- 执行端：仅服务端
---@param OwnerKey number 鉴定者（领地主人）的玩家 Key，用于给宝物记录归属
function BP_OriginalTreasure_Base:StartIncubate(OwnerKey)
    if not UGCGameSystem.IsServer() then
        return
    end

    -- 新鉴定和读档恢复都必须先绑定已保存的鉴定记录。
    if not self.AppraisalEntry or self.AppraisalEntry.Actor ~= self then return end
    -- 鉴定计时结束后只能调用 CompleteAuthentication，不可重复开始鉴定。
    if self:IsIncubating() or self:IsHatched() then
        return
    end

    -- 新鉴定和读档恢复均已完成定位，位置和旋转通过同一属性同步。
    local Pos = UGCActorComponentUtility.GetActorLocation(self)
    local Rotation = UGCActorComponentUtility.GetActorRotation(self)
    self.AppraisalLocation = {
        X = Pos.X, Y = Pos.Y, Z = Pos.Z,
        Pitch = Rotation.Pitch, Yaw = Rotation.Yaw, Roll = Rotation.Roll,
    }
    self.IncubateOwnerKey = tonumber(OwnerKey) or 0
    self:SetState(self.STATE_INCUBATING)
    self:ScheduleAppraisal(UGCTimeSystem.Now())
    if self:IsIncubating() then self:SpawnIncubateProfessers() end
end

-- 只重排计时，不重复生成教授或重置进度条。
--- 按存档截止时间更新进度时钟并重排完成回调。
--- 执行端：仅服务端
---@param Now number 当前时间（秒）
function BP_OriginalTreasure_Base:ScheduleAppraisal(Now)
    if not UGCGameSystem.IsServer() then return end
    if not self:IsIncubating() or not self.AppraisalEntry then return end
    self:StopIncubateTimer()
    local Entry = self.AppraisalEntry
    local IncubateTime = math.max(0, Entry.FinishAt - Now)
    local WorldTime = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    local Work = GameData.AppraisalWork(Entry.FinishAt, Entry.NightEnd, Now)
    self.IncubateClock = {
        Total = math.max(self.IncubateClock.Total or self:CalcIncubateTime(), Work),
        FinishAt = WorldTime + IncubateTime,
        NightEnd = WorldTime + math.max(0, (Entry.NightEnd or 0) - Now),
    }
    if IncubateTime <= 0 then
        self:FinishIncubate()
        return
    end
    self.IncubateTimerHandle = UGCTimerUtility.CreateLuaTimer(IncubateTime, function()
        if not UGCObjectUtility.IsObjectValid(self) then
            return
        end
        self.IncubateTimerHandle = nil   -- 一次性定时器已执行完，句柄作废（回调里不再 Remove 自己）
        self:FinishIncubate()
    end, false)
end

--- 停止鉴定计时器（原始宝物销毁、或重复开始鉴定前调用）
--- 执行端：双端可用（计时器只在服务端创建，客户端调用为空操作）
function BP_OriginalTreasure_Base:StopIncubateTimer()
    if self.IncubateTimerHandle ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.IncubateTimerHandle)
        self.IncubateTimerHandle = nil
    end
end

--- 按生成时的尺寸修正宝物表 AuthenticateTime，最多为基础时间的 20 倍。
--- 执行端：仅服务端
---@return number|nil 常速鉴定时长（秒），未折算夜间加速
function BP_OriginalTreasure_Base:CalcIncubateTime()
    if not UGCGameSystem.IsServer() then
        return
    end

    local BaseTime = self.Config and tonumber(self.Config.AuthenticateTime)
    if not BaseTime or BaseTime < 0 then
        ugcprint("[BP_OriginalTreasure_Base] AuthenticateTime 无效，基础时间按 " .. tostring(DefaultAppraisalTime) .. " 秒计算，TypeID=" .. tostring(self.TypeID))
        BaseTime = DefaultAppraisalTime
    end

    local Scale = tonumber(self.OriginalTreasureScale) or 1
    local Multiplier = 1
    local Curve = StealXConfig.OriginalTreasure
    if Scale > Curve.AppraisalLargeSize then
        Multiplier = Curve.LargeAppraisalBase * (Scale / Curve.AppraisalLargeSize) ^ Curve.LargeAppraisalExponent
    elseif Scale > Curve.AppraisalSmallSize then
        Multiplier = (Scale / Curve.AppraisalSmallSize) ^ Curve.AppraisalExponent
    end
    return BaseTime * math.min(Curve.MaxAppraisalMultiplier, Multiplier)
end

--- 鉴定到点：停计时器、清掉围观教授，并把原始宝物转成「鉴定完成」状态
--- 原始宝物不在这里销毁、宝物也不在这里生成：等鉴定者靠近点「完成鉴定」（见 CompleteAuthentication）再兑现
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:FinishIncubate()
    if not UGCGameSystem.IsServer() then
        return
    end

    -- 原始宝物可能在鉴定期间已被销毁（清场 / 重开）：对象失效时只清理，不再推进状态
    if not UGCObjectUtility.IsObjectValid(self) then
        self:StopIncubateTimer()
        self:ClearIncubateProfessers()
        ugcprint("[BP_OriginalTreasure_Base] 鉴定结束时原始宝物已失效，跳过完成处理")
        return
    end

    self:StopIncubateTimer()
    -- 围观教授在鉴定完成时立即消失（原始宝物留在原地等主人来领）
    self:ClearIncubateProfessers()
    self:SetState(self.STATE_HATCHED)
    ugcprint("[BP_OriginalTreasure_Base] 鉴定计时结束，等待玩家确认 TypeID=" .. tostring(self.TypeID)
        .. " OwnerKey=" .. tostring(self.IncubateOwnerKey))
end

--- 获取鉴定后成品宝物的蓝图类。
--- 执行端：仅服务端
---@return UClass|nil 成品类，加载失败时为空
function BP_OriginalTreasure_Base:GetTreasureClass()
    if not UGCGameSystem.IsServer() then return end
    return self:GetAppraisalClass(self.TreasureClassPath)
end

--- 生成宝物（类固定为 TreasureClassPath），并写入归属 OwnerKey
--- 网格换不上不影响生成：宝物蓝图自带默认网格，先保证原始宝物能被兑现
--- 执行端：仅服务端
---@return BP_Treasure_Base_C|nil 生成的成品，失败时为空
function BP_OriginalTreasure_Base:SpawnTreasure()
    if not UGCGameSystem.IsServer() then
        return
    end

    if self.Config == nil then
        ugcprint("[BP_OriginalTreasure_Base] 没有原始宝物配置，无法生成宝物 TypeID=" .. tostring(self.TypeID))
        return nil
    end

    local TreasureClass = self:GetTreasureClass()
    if TreasureClass == nil then
        return nil
    end

    local Loc = UGCActorComponentUtility.GetActorLocation(self)
    -- 宝物沿用这件原始宝物初始化时抽到的尺寸。
    local Scale = self.OriginalTreasureScale

    -- 成品沿用鉴定完成时原始宝物的世界旋转。
    local SpawnRot = UGCActorComponentUtility.GetActorRotation(self)

    local Treasure = UGCActorComponentUtility.SpawnActor(UGCGameSystem.GetGameState(), TreasureClass, Loc, SpawnRot, Vector.New(Scale, Scale, Scale), nil)
    if Treasure == nil then
        ugcprint("[BP_OriginalTreasure_Base] 生成宝物失败 TypeID=" .. tostring(self.TypeID))
        return nil
    end

    -- 记录宝物归属：鉴定者（领地主人）的玩家 Key
    Treasure.OwnerKey = tonumber(self.IncubateOwnerKey) or 0
    local MutationMask = self.AppraisalEntry and self.AppraisalEntry.MutationMask or 0
    Treasure.CoinsPerSecond = GameData.TreasureIncome(self.Config, Scale, self.TraitMask, MutationMask)

    -- 体型：Actor 缩放不参与网络复制，必须写进宝物的复制属性，客户端才能跟着变大变小
    if Treasure.SetTreasureScale ~= nil then
        Treasure:SetTreasureScale(Scale)
    end

    Treasure:SetTreasureAppearance(self.TypeID, self.Hidden, self.TraitMask, MutationMask)

    -- 先落档保护断线，展演结束前不允许从背包再次取出。
    local State = UGCGameSystem.GetPlayerStateByPlayerController(self.ShowcaseController)
    if not UE.IsValid(State) or not State:CompleteTreasureAppraisal(self, Treasure) then
        UGCActorComponentUtility.DestroyActor(Treasure)
        ugcprint("[BP_OriginalTreasure_Base] 成品写档失败，保留待领取记录 TypeID=" .. tostring(self.TypeID))
        return nil
    end

    -- 展演与领取共用同一个成品，离线时由组件统一清理。
    self.ShowcaseController.YXOriginalTreasureComponent:TrackAppraisalActor(Treasure)
    self.HatchedTreasure = Treasure

    return Treasure
end

-- ⭐ 完成鉴定演出（ActorSequence 组件 ShakeAnim）⭐
-- 摇晃时长（秒）：按 ShakeAnim 里序列的实际长度填（代码读不到序列长度），
-- 到点后才销毁原始宝物并展示宝物；填 0 表示不等待、当帧直接出宝物
BP_OriginalTreasure_Base.HatchShakeDuration = 1.2

-- 摇晃播次（复制属性）：服务端自增，客户端在 OnRep_ShakeSeq 里各自 StartPlay 一次
BP_OriginalTreasure_Base.ShakeSeq = 0

-- 完成鉴定进行中（仅服务端）：演出期间挡住重复点击，避免连点生成两个宝物
BP_OriginalTreasure_Base.bShowcaseActive = false

local ShowcaseMessage

--- 根据展演标志更新本机交互状态。
--- 执行端：仅客户端
function BP_OriginalTreasure_Base:OnRep_bShowcaseActive()
    if UGCGameSystem.IsServer() then return end
    ShowcaseMessage = ShowcaseMessage or UGCGenericMessageSystem.RegisterUserDefinedMessage("YX.OriginalTreasure.ShowcaseChanged")
    if not ShowcaseMessage then return end
    UGCGenericMessageSystem.BroadcastUserDefinedGlobalMessage(ShowcaseMessage, self.bShowcaseActive, self)
end

-- 展演相机：把鉴定者视角切到原始宝物上自带的 Camera 组件（原始宝物 Actor 作为 ViewTarget），线性切换时长（秒）
BP_OriginalTreasure_Base.ShowcaseBlendTime = 0.6

--- 在本端播放摇晃演出（ShakeAnim 组件的 StartPlay）
--- 每端各播一次：服务端在自增播次时直接调，客户端在 OnRep_ShakeSeq 里调
--- 执行端：双端可用
---@return boolean 是否成功启动动画
function BP_OriginalTreasure_Base:PlayShakeAnim()
    local Comp = self.ShakeAnim
    if Comp == nil or not UE.IsValid(Comp) then
        return false
    end

    -- 播放接口是 StartPlay：拿不到就跳过演出，不能因此中断完成鉴定流程
    if Comp.StartPlay == nil then
        ugcprint("[BP_OriginalTreasure_Base] ShakeAnim 上没有 StartPlay，跳过摇晃演出")
        return false
    end

    Comp:StartPlay(0, true)
    return true
end

--- 停止完成鉴定的演出计时器（原始宝物销毁 / 演出途中被清场时调用）
--- 执行端：双端可用（计时器只在服务端创建，客户端调用为空操作）
function BP_OriginalTreasure_Base:StopHatchTimer()
    if self.HatchTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.HatchTimer)
        self.HatchTimer = nil
    end
end

--- 完成鉴定：切相机 → 播摇晃演出 → 演出结束后隐藏原始宝物、生成宝物（原始宝物不销毁）
--- 原始宝物留给「收入背包」收尾：点击后视角归位，切换结束才销毁
--- 只有鉴定者会走到这里（交互按钮的可见性与服务端入口都按 IncubateOwnerKey 过滤）
--- 执行端：仅服务端
---@return boolean 是否成功启动揭晓流程
function BP_OriginalTreasure_Base:CompleteAuthentication()
    if not UGCGameSystem.IsServer() then
        return false
    end

    if not UGCObjectUtility.IsObjectValid(self) then
        return false
    end

    if not self:IsHatched() then
        ugcprint("[BP_OriginalTreasure_Base] 原始宝物鉴定计时尚未结束 OriginalTreasureState=" .. tostring(self.OriginalTreasureState))
        return false
    end

    if self.bShowcaseActive or not self:StartShowcaseView() then
        return false
    end

    local Blend = tonumber(self.ShowcaseBlendTime) or 0
    local Duration = tonumber(self.HatchShakeDuration) or 0
    self:StopHatchTimer()
    if Blend <= 0 then
        self:BeginHatchShake(Duration)
        return true
    end

    -- 等相机过渡结束：Blend 期间镜头还在飞，这时候抖起来看不清
    self.HatchTimer = UGCTimerUtility.CreateLuaTimer(Blend, function()
        if not UGCObjectUtility.IsObjectValid(self) then return end
        if not self.bShowcaseActive then return end
        self.HatchTimer = nil
        self:BeginHatchShake(Duration)
    end, false)
    if not self.HatchTimer then
        self:ResetShowcase()
        return false
    end
    return true
end

--- 开始摇晃：本端先播，再把播次同步给客户端各自播；播完（HatchShakeDuration）再收尾
--- 时长 <= 0 表示不等待，当帧直接收尾
--- 执行端：仅服务端
---@param Duration number 摇晃时长（秒）
function BP_OriginalTreasure_Base:BeginHatchShake(Duration)
    if not UGCGameSystem.IsServer() then
        return
    end

    self:PlayShakeAnim()
    self.ShakeSeq = (tonumber(self.ShakeSeq) or 0) + 1

    local Wait = tonumber(Duration) or 0
    if Wait <= 0 then
        self:FinishAuthenticationSequence()
        return
    end

    self:StopHatchTimer()
    self.HatchTimer = UGCTimerUtility.CreateLuaTimer(Wait, function()
        if not UGCObjectUtility.IsObjectValid(self) then return end
        if not self.bShowcaseActive then return end
        self.HatchTimer = nil
        self:FinishAuthenticationSequence()
    end, false)
    if not self.HatchTimer then self:ResetShowcase() end
end

--- 演出结束：生成宝物、隐藏原始宝物并进入展演状态（生成失败则还原视角保留原始宝物）
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:FinishAuthenticationSequence()
    if not UGCGameSystem.IsServer() then
        return
    end

    if not UGCObjectUtility.IsObjectValid(self) then
        return
    end

    if not self.bShowcaseActive then return end
    if not self:IsHatched() or not UE.IsValid(self.ShowcaseController)
        or not UE.IsValid(self.ShowcasePawn) or self.ShowcaseController:IsGameplayPawnDead(self.ShowcasePawn) then
        self:ResetShowcase()
        return
    end

    -- 先确认宝物能生成：生成失败就把视角与操作还回去，原始宝物留着可以重试
    if self:SpawnTreasure() == nil then
        ugcprint("[BP_OriginalTreasure_Base] 生成宝物失败，原始宝物保留等待重试 TypeID=" .. tostring(self.TypeID))
        self:ResetShowcase()
        return
    end

    -- 保留原始宝物作为镜头目标，等玩家收包、视角归位后再销毁。
    self:SetState(self.STATE_SHOWCASE)
    self.HatchedTreasure.TreasureState = self.HatchedTreasure.STATE_SHOWCASE
end

--- 服务端记录实际切镜头的角色和控制器，死亡或离开时不依赖按 Key 重新查找。
--- 执行端：仅服务端
---@return boolean 是否成功发起镜头切换
function BP_OriginalTreasure_Base:StartShowcaseView()
    if not UGCGameSystem.IsServer() then return false end
    local Key = tonumber(self.IncubateOwnerKey) or 0
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(Key)
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(Key)
    if not UE.IsValid(PC) or not UE.IsValid(Pawn) or PC:IsGameplayPawnDead(Pawn) then
        ugcprint("[BP_OriginalTreasure_Base] 展演角色不可用 OwnerKey=" .. tostring(Key))
        return false
    end
    local OriginalTreasures = PC.YXOriginalTreasureComponent
    if not UE.IsValid(OriginalTreasures) or UE.IsValid(OriginalTreasures.ActiveShowcaseOriginalTreasure) then return false end

    local State = UGCGameSystem.GetPlayerStateByPlayerController(PC)
    if not UE.IsValid(State) or not State:HasTreasureBagSpace(false) then return false end
    OriginalTreasures.ActiveShowcaseOriginalTreasure = self
    self.ShowcaseController = PC
    self.ShowcasePawn = Pawn
    self.bShowcaseActive = true
    UGCPlayerPawnSystem.SetUpSubViewTargetServer(Pawn, true, self, self.ShowcaseBlendTime)
    self:SetOwnerControlLock(true)
    return true
end

--- 切换鉴定玩家的操作锁定。
--- 执行端：仅服务端
---@param bLock boolean 是否锁定玩家操作
function BP_OriginalTreasure_Base:SetOwnerControlLock(bLock)
    if not UGCGameSystem.IsServer() then return end
    local PC = self.ShowcaseController
    local GameState = UGCGameSystem.GetGameState()
    if UE.IsValid(PC) and UE.IsValid(GameState) and UE.IsValid(GameState.YX_RPCComponent) then
        GameState.YX_RPCComponent:SendToClient(PC, "S2C_SetControlLock", bLock, "Showcase")
    end
end

--- 正常结束和异常中断共用。只释放本次展演持有的视角和输入锁。
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:ResetShowcase()
    if not UGCGameSystem.IsServer() then return end
    self:StopHatchTimer()
    self:StopShowcaseTimer()
    if not self.bShowcaseActive then return end

    self.bShowcaseActive = false
    local PC = self.ShowcaseController
    local OriginalTreasures = UE.IsValid(PC) and PC.YXOriginalTreasureComponent
    if OriginalTreasures and UE.IsValid(OriginalTreasures) and OriginalTreasures.ActiveShowcaseOriginalTreasure == self then
        OriginalTreasures.ActiveShowcaseOriginalTreasure = nil
    end
    self:SetOwnerControlLock(false)
    local Pawn = self.ShowcasePawn
    if UE.IsValid(Pawn) then
        UGCPlayerPawnSystem.SetUpSubViewTargetServer(Pawn, false, Pawn, 0)
    end
    self.ShowcaseController = nil
    self.ShowcasePawn = nil
end

-- 正常领取时直接抱起已写档的成品。中断或附着失败时只保留背包记录。
--- 尝试在展演结束时让玩家抱起成品。
--- 执行端：仅服务端
---@return boolean 是否成功抱起成品
function BP_OriginalTreasure_Base:TryCarryShowcaseTreasure()
    if not UGCGameSystem.IsServer() then return false end
    local PC, Pawn, Treasure = self.ShowcaseController, self.ShowcasePawn, self.HatchedTreasure
    if not UE.IsValid(PC) or not UE.IsValid(Pawn) or not UE.IsValid(Treasure)
        or PC:IsGameplayPawnDead(Pawn) or UGCGameSystem.GetPlayerPawnByPlayerController(PC) ~= Pawn
        or UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn) ~= self.IncubateOwnerKey
        or Treasure.ArchiveState ~= UGCGameSystem.GetPlayerStateByPlayerController(PC)
        or self.CompletedEntry.Actor ~= Treasure or Pawn.HeldTreasureCount > 0 then return false end

    local Originals = PC.YXOriginalTreasureComponent
    if not UE.IsValid(Originals) then return false end
    local Held = Originals:FindMyHeldOriginalTreasure()
    if Held then
        if not Held.BagSlot or Held.BagController ~= PC or Held:GetAttachParentActor() ~= Pawn then return false end
    elseif Pawn:NeedsCarryPose() then
        return false
    end
    if not Treasure:PickUpByPawn(Pawn) then return false end
    self.HatchedTreasure = nil
    if Held then Held:ReturnToBag() end
    return true
end

--- 保留背包记录并回收展演中的成品实例。
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:StoreShowcaseTreasure()
    if not UGCGameSystem.IsServer() then return end
    local Treasure = self.HatchedTreasure
    self.HatchedTreasure = nil
    if self.CompletedEntry and self.CompletedEntry.Actor == Treasure then
        self.CompletedEntry.Actor = nil
    end
    if UE.IsValid(Treasure) then UGCActorComponentUtility.DestroyActor(Treasure) end
end

-- 回镜、死亡、断线共用。成品尚未生成时仍保留待领取状态。
--- 完成展演收尾并清理原始宝物。
--- 执行端：仅服务端
function BP_OriginalTreasure_Base:FinishShowcase()
    if not UGCGameSystem.IsServer() then return end
    self:ResetShowcase()
    if self.CompletedEntry then
        self:StoreShowcaseTreasure()
        UGCActorComponentUtility.DestroyActor(self)
    end
end

--- 停止收尾计时器（视角归位后销毁原始宝物用）
--- 执行端：双端可用（计时器只在服务端创建）
function BP_OriginalTreasure_Base:StopShowcaseTimer()
    if self.ShowcaseTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ShowcaseTimer)
        self.ShowcaseTimer = nil
    end
end

--- 点击收入背包后抱起成品，回镜完成后释放操作。
--- 执行端：仅服务端
---@return boolean 是否成功受理结束请求
function BP_OriginalTreasure_Base:EndShowcase()
    if not UGCGameSystem.IsServer() then return false end
    if not UE.IsValid(self) or not self:IsShowcase() or not self.CompletedEntry or self.bStoredInBag then return false end
    self.bStoredInBag = true
    if not self:TryCarryShowcaseTreasure() then
        self:StoreShowcaseTreasure()
        local PC = self.ShowcaseController
        if UE.IsValid(PC) and UE.IsValid(PC.YXWidgetMangerComponent) then
            PC.YXWidgetMangerComponent:ShowTipsUI_Server("无法抱起，鉴定宝物已存入背包")
        end
    end
    local Pawn = self.ShowcasePawn
    local Blend = tonumber(self.ShowcaseBlendTime) or 0
    if self.bShowcaseActive and UE.IsValid(Pawn) and Blend > 0 then
        UGCPlayerPawnSystem.SetUpSubViewTargetServer(Pawn, true, Pawn, Blend)
        self.ShowcaseTimer = UGCTimerUtility.CreateLuaTimer(Blend, function()
            if not UE.IsValid(self) then return end
            self.ShowcaseTimer = nil
            self:FinishShowcase()
        end, false)
        if self.ShowcaseTimer then return true end
    end
    self:FinishShowcase()
    return true
end

return BP_OriginalTreasure_Base
