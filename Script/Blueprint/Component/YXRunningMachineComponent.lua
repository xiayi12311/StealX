---@class YXRunningMachineComponent_C:ActorComponent
--Edit Below--
-- 跑步机组件（挂在 PlayerController 上，每个玩家一份）
-- 作用：永久增加玩家速度。玩家碰到自己领地的跑步机后按步累加，每步立即生效。
-- 规则：
--   1. 碰到跑步机 Box 即自动开始：服务端三重校验（在范围内 / 机器在自己领地内 / Pawn 存活）；
--   2. 步频随玩家当前速度变化：速度倍率越高，步间隔越短（速度越快，获得速度越快）；
--   3. 每步获得的速度 = 跑步机加速度 ×（轨迹倍率 + 购买的训练速度倍率 + 活动道具增益），每步立即加到 Pawn 属性上；
--   4. 永久速度挂在 Pawn 上，玩家死亡后随旧 Pawn 丢失，复活得到新 Pawn 时自动补回；
--   5. 开始时把玩家吸附到机器中心（水平对齐，Z 与朝向不动）并永久锁定移动输入，玩家走不出去；
--      吸附时先清零入射速度并短时纠偏，避免高速进入时被惯性带偏；
--      跑步期间禁止跳跃、蹲下、开火与近战，全部限制统一由 `LockPawnControl` / `UnlockPawnControl` 管理；
--      停止只有一个入口：`C2S_StopRunning`（客户端 UI 按钮接入时调它）；GM 与死亡也会停止，
--      停止时解除全部限制、解锁移动，并沿入场方向把玩家移出 Box 范围。
local YXRunningMachineComponent = {}

-- 跑步机配置表路径
local RunningMachineTablePath = 'Asset/Data/Table/YX_RunningMachineTable.YX_RunningMachineTable'

-- 表数据为进程内只读：用模块级变量缓存，同一进程里所有玩家的组件实例共用一份（服务器、客户端各自缓存）
local RunningMachineConfig = nil
local ConfigByID = nil
local ConfigLoadFailedLog = false

-- 复活后检测新 Pawn 的轮询间隔（秒）
local NewPawnCheckInterval = 0.5

-- 外显速度监听的 Pawn 轮询间隔（秒）：Pawn 可能晚于组件生成，复活还会换新 Pawn
local SpeedWatchInterval = 0.5

-- 基础步间隔（秒）：速度倍率为 1 时走一步的时长。由角色冲刺动画折算而来：
-- Unarmed_Stand_Sprint_F 一个循环约 0.5s、含 2 步 → 单步 0.25s
local BaseStepInterval = 0.25

-- 单步间隔下限（秒）：速度倍率无限增长时，防止定时器退化成每帧触发
local MinStepInterval = 0.1

-- 停止时把玩家移出 Box 范围的安全余量（单位：世界坐标），在 Box 边缘外再多推一点
local ExitExtraMargin = 150

-- 传送后屏蔽 overlap 抖动的时长（秒）：传送会让 Pawn 位置突变，引擎可能把 EndOverlap
-- 排到下一帧甚至更晚，用一段时间窗口才能可靠罩住抖动，不会被误判为「玩家离开」
local SnapGuardDuration = 0.3

-- 吸附后纠偏窗口（秒）：锁输入的 RPC 有一个往返延迟，这期间客户端仍在跑，
-- 清速度解决不了这段位移，靠吸附后短时间内反复对齐中心把它压回来
local SnapPinDuration = 0.3

-- 纠偏轮询间隔（秒）
local SnapPinInterval = 0.05

-- 纠偏阈值：水平偏差超过这个距离（单位：世界坐标）才回拉，避免无意义的传送抖动
local SnapPinTolerance = 20

-- 控制锁定时禁用的动作状态（GameplayTag 名）：跳跃、下蹲、开火、近战
-- 用 SetDynamicStateDisabled 做禁用计数（+1 / -1 配对），不会干扰其他系统对同一状态的禁用；
-- bInterrupt 传 true 会连同「正在跳 / 正在蹲 / 正在开火」的当前状态一起打断
local BlockedStateTagNames = {
    "PawnState.Action.Jump",
    "PawnState.Pose.Crouch",
    "PawnState.Gun.GunFire",
    "PawnState.Action.MeleeAttack",
}

-- 解析后的 GameplayTag（全部取到才缓存；有缺失就下次再试，避免时机没到时把空表永久缓存住）
local BlockedStateTags = nil
local BlockedStateTagWarned = false

-- 核心速度倍率属性名：真正影响移动速度的唯一属性，外显速度由它换算
local CoreSpeedAttrName = "UGCGeneralMoveSpeedScale"

-- 外显速度基准值：外显速度 = DisplayBaseSpeed × 核心倍率
-- 倍率 1.0（初始）→ 100；倍率 1.5 → 150。改口径只改这一个数
local DisplayBaseSpeed = 100

-- 死亡状态标签（首次使用时获取并缓存）
local DeadTag = nil

--- 当前服务器世界时间（秒）：取不到 GameState 时返回 nil，调用方按「不屏蔽」降级
--- 执行端：双端可用（仅服务端调用）
---@return number|nil 服务器世界时间（秒），取不到返回 nil
local function GetServerTimeSeconds()
    local GameState = UGCGameSystem.GetGameState()
    if GameState == nil then
        return nil
    end
    return GameState:GetServerWorldTimeSeconds()
end

--- 取需要禁用的动作状态 Tag（全部取到才缓存；取不到的只警告一次，下次调用重试）
--- 执行端：双端可用（仅服务端调用）
---@return table GameplayTag 数组（可能不足 4 个）
local function GetBlockedStateTags()
    if BlockedStateTags ~= nil then
        return BlockedStateTags
    end

    local Tags = {}
    for _, TagName in ipairs(BlockedStateTagNames) do
        local Tag = UGCGameplayTagSystem.RequestGameplayTag(TagName)
        if Tag ~= nil and UGCGameplayTagSystem.IsValidTag(Tag) then
            Tags[#Tags + 1] = Tag
        elseif not BlockedStateTagWarned then
            BlockedStateTagWarned = true
            ugcprint("[YXRunningMachineComponent] 取不到动作状态Tag: " .. tostring(TagName))
        end
    end

    if #Tags == #BlockedStateTagNames then
        BlockedStateTags = Tags
    end
    return Tags
end

-- ⭐ 外显速度换算（纯函数，双端共用：服务端算 PlayerCurSpeed，客户端算飘字增量）⭐
--- 外显速度 = DisplayBaseSpeed × 核心倍率；倍率非正时按 0 兜底，避免算出负速度
--- 执行端：双端可用（纯函数，静态调用）
---@param Scale number 核心速度倍率
---@return number 外显速度（100 基准）
function YXRunningMachineComponent.CalcDisplaySpeed(Scale)
    local Value = tonumber(Scale) or 0
    if Value < 0 then
        Value = 0
    end
    return DisplayBaseSpeed * Value
end

--- 引擎回调：初始化本玩家跑步机的全部实例状态（当前机器、计时器、重叠计数、速度补回记录），服务端另起外显速度监听轮询
--- 执行端：双端可用（外显速度监听只在服务端）
function YXRunningMachineComponent:ReceiveBeginPlay()
    YXRunningMachineComponent.SuperClass.ReceiveBeginPlay(self)
    -- 注意：必须初始化为实例级表（不能放类定义处，否则所有玩家实例共享一份数据会互相污染）

    -- 当前正在跑的那台跑步机及其状态
    self.ActiveMachine = nil       -- 当前在跑的跑步机
    self.ActivePawn = nil          -- 在这台跑步机上的玩家Pawn
    self.ActiveAttrName = nil      -- 这台跑步机结算的属性名
    self.ActiveCfg = nil           -- 这台跑步机的配置行
    self.ActiveTimer = nil         -- 单步计时器句柄（单次定时器，回调里再排下一步）
    self.SnapGuardUntil = nil      -- 传送屏蔽期截止时间（服务器世界时间，秒）；nil 表示不在屏蔽期
    self.SnapPinTimer = nil        -- 吸附后纠偏定时器句柄
    self.SnapPinEndTime = nil      -- 吸附后纠偏截止时间（服务器世界时间，秒）
    self.bControlLocked = false    -- 是否已锁定玩家控制（移动 + 跳跃/蹲下/开火/近战），配对解除用
    self.EnterLocation = nil      -- 入场位置（停止时沿这个方向把玩家移出 Box）

    -- 外显速度同步：监听核心倍率属性变化，属性变了就重算 PlayerCurSpeed
    self.SpeedWatchPawn = nil      -- 当前已挂监听的 Pawn
    self.SpeedWatchDelegate = nil  -- 属性变化委托句柄

    -- 玩家Pawn与各跑步机的重叠情况：同一Pawn的多个组件（胶囊体、Mesh等）会各触发一次Overlap，按组件计数
    self.OverlapCount = {}         -- [Machine] = 仍在重叠的组件数，nil 表示已完全离开

    -- 永久速度的结算记录，用于玩家死亡复活后补回
    self.GrantedSpeedScale = {}    -- [AttrName] = 已结算的速度倍率累计值
    self.PendingSpeedScale = {}    -- [AttrName] = 结算时Pawn已死亡而未能加上的速度倍率，等新Pawn可用后补发
    self.BaseAttrValue = {}        -- [AttrName] = 首次结算前的属性初始值
    self.BaseAttrPawn = {}         -- [AttrName] = 初始值所在的那个 Pawn（区分「复活换 Pawn」与「外部改值」）
    self.DeadPawn = nil            -- 最近一次死亡的Pawn，用于识别复活后的新Pawn
    self.NewPawnCheckTimer = nil   -- 等待复活后新Pawn的轮询计时器句柄

    -- 外显速度：Pawn 可能晚于组件生成，且复活会换新 Pawn，用低频轮询保证监听始终挂在当前 Pawn 上
    if UGCGameSystem.IsServer() then
        self.SpeedWatchTimer = UGCTimerUtility.CreateLuaTimer(SpeedWatchInterval, function()
            self:BindSpeedWatch()
        end, true)
    end
end

-- function YXRunningMachineComponent:ReceiveTick(DeltaTime)
--     YXRunningMachineComponent.SuperClass.ReceiveTick(self, DeltaTime)
-- end

--- 引擎回调：清理全部计时器、兜底解除控制锁定并解绑外显速度监听
--- 执行端：双端可用
function YXRunningMachineComponent:ReceiveEndPlay()
    -- 清理计时器
    self:StopMachineTimer()
    self:StopNewPawnCheck()
    self:StopSnapPin()
    -- 兜底解除控制锁定：组件销毁（玩家退出等）时限制必须全部还原
    self:UnlockPawnControl(self.ActivePawn)
    if self.SpeedWatchTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.SpeedWatchTimer)
        self.SpeedWatchTimer = nil
    end
    self:UnbindSpeedWatch()
    self.OverlapCount = {}
    YXRunningMachineComponent.SuperClass.ReceiveEndPlay(self)
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 外显速度同步（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 重算外显速度并写入 PlayerState.PlayerCurSpeed（复制属性，UI 直接显示它）
--- 唯一写入点：别处不要再写 PlayerCurSpeed
--- 执行端：仅服务端
function YXRunningMachineComponent:SyncDisplaySpeed()
    if not UGCGameSystem.IsServer() then
        return
    end

    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner())
    if PlayerState == nil or not UGCObjectUtility.IsObjectValid(PlayerState) then
        return
    end

    local Pawn = self:GetOwnerPawn()
    local Scale = 0
    if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
        Scale = tonumber(UGCAttributeSystem.GetGameAttributeValue(Pawn, CoreSpeedAttrName)) or 0
    end

    PlayerState.PlayerCurSpeed = YXRunningMachineComponent.CalcDisplaySpeed(Scale)
end

--- 把核心倍率属性的变化监听挂到当前 Pawn 上（Pawn 换了要重挂），挂上后立即同步一次外显速度
--- 执行端：仅服务端
function YXRunningMachineComponent:BindSpeedWatch()
    if not UGCGameSystem.IsServer() then
        return
    end

    local Pawn = self:GetOwnerPawn()
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) or Pawn == self.SpeedWatchPawn then
        return
    end

    self:UnbindSpeedWatch()
    self.SpeedWatchPawn = Pawn
    self.SpeedWatchDelegate = UGCAttributeSystem.AddGameAttributeChangedDelegate(Pawn, CoreSpeedAttrName, function()
        -- 任何来源改属性（跑步机每步 / GM / 购买 / 道具 / 复活补回）都重算外显
        self:SyncDisplaySpeed()
    end)

    -- 挂上后立即同步一次，保证初始值正确
    self:SyncDisplaySpeed()
end

--- 解绑当前 Pawn 上的核心倍率属性监听，并清空监听记录
--- 执行端：仅服务端
function YXRunningMachineComponent:UnbindSpeedWatch()
    if self.SpeedWatchPawn ~= nil and self.SpeedWatchDelegate ~= nil
        and UGCObjectUtility.IsObjectValid(self.SpeedWatchPawn) then
        UGCAttributeSystem.RemoveGameAttributeChangedDelegate(self.SpeedWatchPawn, CoreSpeedAttrName, self.SpeedWatchDelegate)
    end
    self.SpeedWatchPawn = nil
    self.SpeedWatchDelegate = nil
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 配置加载与表数据访问相关 ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 加载跑步机配置表（进程内只加载一次，失败只打一次日志）
--- 执行端：双端可用
---@return table|nil 配置表数据，加载失败返回 nil
function YXRunningMachineComponent:GetRunningMachineConfig()
    if RunningMachineConfig == nil then
        RunningMachineConfig = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(RunningMachineTablePath))
        if RunningMachineConfig == nil and not ConfigLoadFailedLog then
            ConfigLoadFailedLog = true
            ugcprint("[YXRunningMachineComponent] 加载表失败: YX_RunningMachineTable")
        end
    end
    return RunningMachineConfig
end

--- 按 ID 取配置行（首次调用时建一次 ID → Row 索引，之后直接查表）
--- 执行端：双端可用
---@param InID number 跑步机 ID（机器 Actor 上的 RunningMachineID）
---@return table|nil 配置行，未配置返回 nil
function YXRunningMachineComponent:GetConfigByID(InID)
    local ID = tonumber(InID)
    if ID == nil then
        ugcprint("[YXRunningMachineComponent] 无效的跑步机ID: " .. tostring(InID))
        return nil
    end

    local TableData = self:GetRunningMachineConfig()
    if TableData == nil then
        return nil
    end

    -- 首次取行时建一次 ID -> Row 的索引，之后直接查表
    if ConfigByID == nil then
        ConfigByID = {}
        for _, Row in pairs(TableData) do
            local RowID = tonumber(Row.ID)
            if RowID ~= nil then
                ConfigByID[RowID] = Row
            end
        end
    end

    local Row = ConfigByID[ID]
    if Row == nil then
        -- 打印表内可用ID：跑步机ID没配（读到0）或配错时，一眼能看出该填什么
        ugcprint("[YXRunningMachineComponent] 表中未配置ID: " .. tostring(InID) .. ", 表内可用ID: " .. self:GetConfiguredIDText())
    end
    return Row
end

--- 表内已配置的 ID 列表文本（仅用于日志排查，最多列 20 个）
--- 执行端：双端可用
---@return string ID 列表文本
function YXRunningMachineComponent:GetConfiguredIDText()
    if ConfigByID == nil then
        return "(空)"
    end

    local Texts = {}
    for ID, _ in pairs(ConfigByID) do
        table.insert(Texts, tostring(ID))
    end
    if #Texts == 0 then
        return "(空)"
    end

    table.sort(Texts)
    if #Texts > 20 then
        return table.concat(Texts, ",", 1, 20) .. "..."
    end
    return table.concat(Texts, ",")
end

--- 配置行是否可用：
---   AddSpeedScale = 跑步机加速度（每步的基础速度增量），必须是数值
---   AttrName     = 结算到的 Pawn 属性名，必须已配置
--- 注意：基础步间隔已改为代码常量 BaseStepInterval，表里的 AddInterval 不再读取
--- 执行端：双端可用
---@param Cfg table|nil 配置行
---@return boolean 配置合法为 true
function YXRunningMachineComponent:IsValidConfig(Cfg)
    if Cfg == nil then
        return false
    end

    local AddSpeedScale = tonumber(Cfg.AddSpeedScale)
    local AttrName = Cfg.AttrName

    if AddSpeedScale == nil then
        ugcprint("[YXRunningMachineComponent] 配置错误, AddSpeedScale(跑步机加速度)未配置为数值")
        return false
    end
    if AttrName == nil or (type(AttrName) == "string" and AttrName == "") then
        ugcprint("[YXRunningMachineComponent] 配置错误, AttrName未配置")
        return false
    end

    return true
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 三个倍率（占位接口，后续接真实数据源只改这三个方法） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 三者的「无加成」默认值不一样：轨迹 / 活动是 0（额外增益），训练是 1（独立倍率）
-- 合成时先把轨迹、活动归到 1 的基准再乘训练，三者都无加成时结果正好是 1 倍

--- 轨迹倍率（占位接口：接真实数据源时改这里）
--- 执行端：双端可用
---@return number 轨迹额外加成（0 = 无加成）
function YXRunningMachineComponent:GetTrackScale()
    return 0
end

--- 购买的训练速度倍率（占位接口：接真实数据源时改这里）
--- 执行端：双端可用
---@return number 训练速度倍率（1 = 无加成）
function YXRunningMachineComponent:GetTrainScale()
    return 1
end

--- 活动道具增益（占位接口：接真实数据源时改这里）
--- 执行端：双端可用
---@return number 活动额外加成（0 = 无加成）
function YXRunningMachineComponent:GetActivityScale()
    return 0
end

--- 每步获得的速度 = 跑步机加速度 × [(1 + 轨迹 + 活动) × 训练]
--- 轨迹与活动是加算的额外增益（0 = 无），训练是独立倍率（1 = 无）；三者都无加成时结果正好是 1 倍
--- 执行端：双端可用
---@param Cfg table 跑步机配置行
---@return number 每步的速度倍率增量
function YXRunningMachineComponent:GetStepSpeed(Cfg)
    if Cfg == nil then
        return 0
    end

    local Accel = tonumber(Cfg.AddSpeedScale) or 0
    local Track = self:GetTrackScale() or 0
    local Train = self:GetTrainScale() or 1
    local Activity = self:GetActivityScale() or 0

    return Accel * (1 + Track + Activity) * Train
end

--- 下一步的间隔 = BaseStepInterval ÷ 当前速度倍率（速度越快，步频越快）；倍率取不到或非正时按基础间隔
--- 执行端：双端可用
---@param Cfg table 跑步机配置行（从 AttrName 读当前倍率）
---@param Pawn UGCPlayerPawn 当前玩家 Pawn（取当前速度倍率用）
---@return number 下一步间隔（秒），配置无效返回 0
function YXRunningMachineComponent:GetStepInterval(Cfg, Pawn)
    if Cfg == nil then
        return 0
    end

    local AttrName = Cfg.AttrName
    if Pawn == nil or AttrName == nil then
        return BaseStepInterval
    end

    local Scale = tonumber(UGCAttributeSystem.GetGameAttributeValue(Pawn, AttrName)) or 0
    if Scale <= 0 then
        return BaseStepInterval
    end

    local Interval = BaseStepInterval / Scale
    if Interval < MinStepInterval then
        Interval = MinStepInterval
    end
    return Interval
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 范围与归属校验（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 指定跑步机是否仍与玩家 Pawn 重叠（按组件重叠计数判断）
--- 执行端：双端可用（仅服务端调用）
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@return boolean 仍在重叠为 true
function YXRunningMachineComponent:IsMachineInRange(Machine)
    if Machine == nil then
        return false
    end
    local Count = self.OverlapCount[Machine]
    return Count ~= nil and Count > 0
end

--- 跑步机是否属于本玩家：机器上配置的 TerritoryID 与本玩家当前领地编号一致
--- 只看编号、不看位置：机器可以摆在地图任意位置，只要编号配对就归该玩家
--- 机器 TerritoryID 为 0 / 未配置时一律不可用（不回退按位置判定，配置漏了要立刻暴露）
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@return boolean 属于本玩家领地为 true
function YXRunningMachineComponent:IsMachineOwnedByMe(Machine)
    if Machine == nil or not UGCObjectUtility.IsObjectValid(Machine) then
        return false
    end

    local Owner = self:GetOwner()
    if Owner == nil then
        return false
    end

    -- 机器必须配了领地编号：0 或读不到都判不可用
    local MachineTerritoryID = tonumber(Machine.TerritoryID) or 0
    if MachineTerritoryID <= 0 then
        ugcprint("[YXRunningMachineComponent] 归属校验失败：跑步机未配置 TerritoryID（当前="
            .. tostring(Machine.TerritoryID) .. "）")
        return false
    end

    local TerritoryComp = Owner.YXTerritoryComponent
    if TerritoryComp == nil then
        ugcprint("[YXRunningMachineComponent] 归属校验失败：本玩家 PC 上没有 YXTerritoryComponent")
        return false
    end

    -- 还没认领到领地：一律不可用，等认领成功后再来
    local MyTerritory = TerritoryComp:GetMyTerritory()
    if MyTerritory == nil then
        ugcprint("[YXRunningMachineComponent] 归属校验失败：本地玩家尚未认领领地")
        return false
    end

    local MyTerritoryID = MyTerritory:GetTerritoryID()
    if MachineTerritoryID ~= MyTerritoryID then
        ugcprint(string.format(
            "[YXRunningMachineComponent] 归属校验失败：机器 TerritoryID=%s, 我的领地ID=%s",
            tostring(MachineTerritoryID), tostring(MyTerritoryID)))
        return false
    end

    return true
end

--- 找出范围内、且属于本玩家的跑步机
--- 执行端：仅服务端
---@return BP_RunningMachine_Base|nil 找到的跑步机，没有返回 nil
function YXRunningMachineComponent:FindMyMachineInRange()
    for Machine, Count in pairs(self.OverlapCount) do
        if Count ~= nil and Count > 0 and UGCObjectUtility.IsObjectValid(Machine) then
            if self:IsMachineOwnedByMe(Machine) then
                return Machine
            end
        end
    end
    return nil
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 开始 / 停止跑步（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 请求停止跑步（服务端入口，由 C2S_StopRunning / GM 调用）：停止、解锁并把玩家移出 Box
--- 客户端 UI 按钮接入时走 C2S_StopRunning 即可，这里是唯一的服务端停止入口
--- 执行端：仅服务端
---@return boolean 确实停止了为 true（当前没在跑步返回 false）
function YXRunningMachineComponent:TryStopRunning()
    if not UGCGameSystem.IsServer() then
        return false
    end

    if self.ActiveMachine == nil then
        return false
    end

    ugcprint("[YXRunningMachineComponent] 请求停止跑步，解锁并移出Box")
    self:StopRunning("client_request")
    return true
end

--- 交互请求开始跑步：服务端三重校验（在范围内 / 机器在自己领地内 / Pawn 存活）通过后才开始
--- 执行端：仅服务端
---@return boolean 开始成功为 true
function YXRunningMachineComponent:TryStartRunning()
    if not UGCGameSystem.IsServer() then
        return false
    end

    local Pawn = self:GetOwnerPawn()
    if not self:IsPawnUsable(Pawn) then
        ugcprint("[YXRunningMachineComponent] 开始跑步被拒绝：Pawn 不存在或已死亡")
        return false
    end

    local Machine = self:FindMyMachineInRange()
    if Machine == nil then
        -- 区分两种情况：范围内一台机器都没有 / 有机器但都不属于自己
        local InRangeCount = 0
        for _, Count in pairs(self.OverlapCount) do
            if Count ~= nil and Count > 0 then
                InRangeCount = InRangeCount + 1
            end
        end
        if InRangeCount == 0 then
            ugcprint("[YXRunningMachineComponent] 开始跑步被拒绝：范围内没有跑步机（请先走进跑步机的 Box 范围）")
        else
            ugcprint("[YXRunningMachineComponent] 开始跑步被拒绝：范围内有 " .. InRangeCount
                .. " 台跑步机，但都不在自己的领地内（详见上方归属校验失败日志）")
        end
        return false
    end

    local Cfg = self:GetConfigByID(Machine.RunningMachineID)
    if not self:IsValidConfig(Cfg) then
        return false
    end

    -- 已经在这台上跑：忽略重复请求
    if self.ActiveMachine == Machine then
        return true
    end

    -- 换台：先停掉正在跑的那台
    if self.ActiveMachine ~= nil then
        self:StopRunning("switch_machine")
    end

    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    if PlayerState == nil then
        ugcprint("[YXRunningMachineComponent] 开始跑步被拒绝：取不到 PlayerState")
        return false
    end

    self.ActiveMachine = Machine
    self.ActivePawn = Pawn
    self.ActiveAttrName = Cfg.AttrName
    self.ActiveCfg = Cfg

    -- 强制吸附：把玩家移到跑步机中心并锁定移动输入
    self:SnapPawnToMachine(Machine, Pawn)

    ugcprint("[YXRunningMachineComponent] 开始跑步 MachineID=" .. tostring(Machine.RunningMachineID)
        .. ", PlayerKey=" .. tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)))

    self:ScheduleNextStep()
    self:NotifyRunningState(true)
    return true
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 强制吸附与永久锁定 ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 开启传送屏蔽期：传送会让 Pawn 位置突变，引擎可能把 EndOverlap 排到下一帧甚至更晚
--- 用一段时间窗口罩住抖动，期间 OnPawnLeave 一律忽略，避免重叠计数被误清
--- 执行端：仅服务端
function YXRunningMachineComponent:BeginSnapGuard()
    local Now = GetServerTimeSeconds()
    self.SnapGuardUntil = (Now ~= nil) and (Now + SnapGuardDuration) or nil
end

--- 当前是否仍在传送屏蔽期内（屏蔽期内的 EndOverlap 一律忽略）
--- 执行端：仅服务端
---@return boolean 在屏蔽期内为 true
function YXRunningMachineComponent:IsSnapGuarded()
    if self.SnapGuardUntil == nil then
        return false
    end
    local Now = GetServerTimeSeconds()
    if Now == nil then
        return false
    end
    return Now < self.SnapGuardUntil
end

--- 清零玩家的移动速度（惯性）
--- 传送只改坐标、不清速度：角色会带着入射速度继续冲，表现为「吸附后仍偏出中心」，速度越快偏得越远
--- 玩家位置由客户端驱动，服务端清完会被移动预测覆盖回去，所以必须双端各清一次
--- （客户端那次在 YX_RPCComponent:S2C_SetControlLock 里）
--- 执行端：仅服务端（客户端由 RPC 处理器各清一次）
---@param Pawn UGCPlayerPawn 要清零速度的 Pawn
function YXRunningMachineComponent:StopPawnMovement(Pawn)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return
    end

    local Movement = Pawn.STCharacterMovement
    if Movement ~= nil and UE.IsValid(Movement) then
        Movement:StopMovementImmediately()
    end
end

-- ⭐ 吸附后短时纠偏 ⭐
--- 启动吸附后短时纠偏：清速度只能解决「锁输入后还在滑」，锁输入的 RPC 有一个往返延迟，
--- 这期间客户端仍在全速跑，那段位移只能靠吸附后短时间内反复把玩家拉回中心来兜住
--- 只在水平偏差超过阈值时才传送，正常情况下（客户端已被清速度）一次都不会触发
--- 执行端：仅服务端
function YXRunningMachineComponent:StartSnapPin()
    self:StopSnapPin()

    local Now = GetServerTimeSeconds()
    if Now == nil then
        return
    end
    self.SnapPinEndTime = Now + SnapPinDuration

    self.SnapPinTimer = UGCTimerUtility.CreateLuaTimer(SnapPinInterval, function()
        self:OnSnapPinTick()
    end, true)
end

--- 停止吸附后纠偏定时器并清空截止时间
--- 执行端：仅服务端
function YXRunningMachineComponent:StopSnapPin()
    if self.SnapPinTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.SnapPinTimer)
        self.SnapPinTimer = nil
    end
    self.SnapPinEndTime = nil
end

--- 纠偏一次：偏差超过阈值就把玩家拉回机器中心（水平对齐，Z 跟随当前值）
--- 执行端：仅服务端
function YXRunningMachineComponent:OnSnapPinTick()
    -- 跑步已停止 / Pawn 已失效：纠偏没有意义，直接收工
    if self.ActiveMachine == nil or not self:IsPawnUsable(self.ActivePawn) then
        self:StopSnapPin()
        return
    end

    local Now = GetServerTimeSeconds()
    if Now == nil or self.SnapPinEndTime == nil or Now >= self.SnapPinEndTime then
        self:StopSnapPin()
        return
    end

    local MachineLoc = UGCActorComponentUtility.GetActorLocation(self.ActiveMachine)
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(self.ActivePawn)
    if MachineLoc == nil or PawnLoc == nil then
        self:StopSnapPin()
        return
    end

    local DirX = (PawnLoc.X or 0) - (MachineLoc.X or 0)
    local DirY = (PawnLoc.Y or 0) - (MachineLoc.Y or 0)
    local Dist = math.sqrt(DirX * DirX + DirY * DirY)
    if Dist <= SnapPinTolerance then
        return
    end

    local PC = self:GetOwner()
    if PC == nil then
        self:StopSnapPin()
        return
    end

    -- 回拉也是传送：继续屏蔽 overlap 抖动，避免被误判为离开
    self:BeginSnapGuard()
    UGCPlayerControllerSystem.TeleportTo(PC, MachineLoc.X, MachineLoc.Y, PawnLoc.Z)
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 控制锁定（对外唯一入口） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 锁住玩家的移动与动作：移动输入 + 跳跃 / 下蹲 / 开火 / 近战
--- 逐项单独上锁容易漏解锁，所以对外只留这两个入口：进跑步机整体上锁，停止时整体解除
--- 执行端：仅服务端（客户端靠 S2C_SetControlLock 自己锁输入）
---@param Pawn UGCPlayerPawn 要锁的 Pawn
function YXRunningMachineComponent:LockPawnControl(Pawn)
    if Pawn == nil or not self:IsPawnUsable(Pawn) then
        return
    end
    if self.bControlLocked then
        return
    end
    self.bControlLocked = true

    -- 锁移动输入：只对本端生效（主机玩家即本端），远程客户端靠 S2C_SetControlLock 自己锁
    local PC = self:GetOwner()
    if PC ~= nil then
        PC:SetIgnoreMoveInput(true)
    end

    -- 禁用动作状态：计数 +1，bInterrupt 把正在进行的动作一起打断
    for _, Tag in ipairs(GetBlockedStateTags()) do
        UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Tag, true, true)
    end

    -- 通知客户端锁输入、清入射速度并启动本地动作压制
    self:NotifyControlLock(true)
end

--- 解除控制锁定：移动解锁 + 动作状态配对减计数
--- Pawn 已失效（死亡换 Pawn）时退回当前 Pawn：宁可多减一次计数，也不能让玩家永久被锁
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn 上锁时的 Pawn（失效时自动退回当前 Pawn）
function YXRunningMachineComponent:UnlockPawnControl(Pawn)
    if not self.bControlLocked then
        return
    end
    self.bControlLocked = nil

    local PC = self:GetOwner()
    if PC ~= nil then
        PC:ResetIgnoreMoveInput()
    end

    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        Pawn = self:GetOwnerPawn()
    end
    if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
        -- 配对减计数（bInterrupt 传 false）：只减回自己加的那一次，不动别的系统的禁用
        for _, Tag in ipairs(GetBlockedStateTags()) do
            UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Tag, false, false)
        end
    end

    self:NotifyControlLock(false)
end

--- 把玩家吸附到跑步机中心（水平对齐，Z 与朝向不动），并锁住移动与全部动作
--- 玩家只能靠离开接口停止（C2S_StopRunning / GM），停止时沿入场方向把玩家移出 Box 范围
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@param Pawn UGCPlayerPawn 要吸附的玩家 Pawn
function YXRunningMachineComponent:SnapPawnToMachine(Machine, Pawn)
    if Machine == nil or Pawn == nil then
        return
    end

    local MachineLoc = UGCActorComponentUtility.GetActorLocation(Machine)
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if MachineLoc == nil or PawnLoc == nil then
        ugcprint("[YXRunningMachineComponent] 吸附失败：取不到机器或玩家位置")
        return
    end

    -- 记录入场位置：停止时沿「机器中心 → 入场点」方向把玩家移出 Box
    self.EnterLocation = { X = PawnLoc.X, Y = PawnLoc.Y, Z = PawnLoc.Z }

    -- 传送会让 Pawn 位置突变，可能引发 Box 的 overlap 抖动事件：开屏蔽期罩住 OnPawnLeave
    self:BeginSnapGuard()

    -- 先清入射速度再传送：只改坐标不清速度的话，角色会带着惯性继续冲，吸附就会偏出中心
    self:StopPawnMovement(Pawn)

    -- 用 TeleportTo 而不是 SetActorLocation：玩家角色的位置由 CharacterMovement 驱动，
    -- 服务端直接 SetActorLocation 会被客户端的移动预测覆盖回去（表现为"没吸附"）
    local PC = self:GetOwner()
    if PC ~= nil then
        UGCPlayerControllerSystem.TeleportTo(PC, MachineLoc.X, MachineLoc.Y, PawnLoc.Z)
    end

    -- 一次性锁住移动与全部动作（跳跃 / 下蹲 / 开火 / 近战），只能通过离开接口解除
    self:LockPawnControl(Pawn)

    -- 锁输入的 RPC 往返期间客户端还会继续跑，吸附后短时反复对齐中心把这段偏差压回来
    self:StartSnapPin()

    ugcprint(string.format("[YXRunningMachineComponent] 吸附到跑步机中心 (%.0f,%.0f) 保持Z=%.0f，已锁定移动",
        MachineLoc.X or 0, MachineLoc.Y or 0, PawnLoc.Z or 0))
end

--- 停止时把玩家移出 Box 范围：沿「机器中心 → 入场点」方向推到 Box 边缘外
--- 执行端：仅服务端
function YXRunningMachineComponent:MovePawnOutOfBox()
    local Machine = self.ActiveMachine
    local PC = self:GetOwner()
    if Machine == nil or PC == nil then
        return
    end

    local MachineLoc = UGCActorComponentUtility.GetActorLocation(Machine)
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(self.ActivePawn)
    if MachineLoc == nil or PawnLoc == nil then
        return
    end

    -- 方向：机器中心 → 入场点；取不到入场点时退回用 Pawn 当前相对位置
    local DirX, DirY = 0, 0
    local Enter = self.EnterLocation
    if Enter ~= nil then
        DirX = (Enter.X or 0) - MachineLoc.X
        DirY = (Enter.Y or 0) - MachineLoc.Y
    else
        DirX = PawnLoc.X - MachineLoc.X
        DirY = PawnLoc.Y - MachineLoc.Y
    end

    local Len = math.sqrt(DirX * DirX + DirY * DirY)
    if Len < 1e-3 then
        -- 入场点正好在中心（几乎不可能）：默认往 +X 推
        DirX, DirY, Len = 1, 0, 1
    end
    DirX, DirY = DirX / Len, DirY / Len

    -- 距离：Box 在该方向上的半径 + 安全余量
    local Dist = self:GetBoxRadiusAlong(Machine, DirX, DirY) + ExitExtraMargin

    -- 传送会引发 overlap 抖动，开屏蔽期罩住 OnPawnLeave
    self:BeginSnapGuard()
    UGCPlayerControllerSystem.TeleportTo(PC,
        MachineLoc.X + DirX * Dist, MachineLoc.Y + DirY * Dist, PawnLoc.Z)

    ugcprint(string.format("[YXRunningMachineComponent] 移出Box 方向(%.2f,%.2f) 距离%.0f",
        DirX, DirY, Dist))
end

--- Box 沿指定水平方向的半径（世界坐标）：把方向转到 Box 局部空间取对应轴的半长
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@param DirX number 方向 X 分量（已归一化）
---@param DirY number 方向 Y 分量（已归一化）
---@return number 该方向上的 Box 半径
function YXRunningMachineComponent:GetBoxRadiusAlong(Machine, DirX, DirY)
    local Box = Machine.Box
    if Box == nil then
        return 0
    end

    local Extent = Box:GetScaledBoxExtent()
    if Extent == nil then
        return 0
    end

    -- Box 未旋转时，局部轴与世界轴对齐：按方向分量加权取半径
    -- 旋转过的 Box 会有误差，但足以保证移出范围
    local HX = Extent.X or 0
    local HY = Extent.Y or 0
    local AX = math.abs(DirX)
    local AY = math.abs(DirY)
    if AX < 1e-6 then
        return HY
    end
    if AY < 1e-6 then
        return HX
    end
    -- 斜向：射线与矩形边界的交点距离
    return math.min(HX / AX, HY / AY)
end

--- 通知客户端锁定/解锁控制（移动输入 + 本地动作压制；客户端的输入只能由客户端自己锁）
--- 主机玩家不发 RPC，直接在本端起停动作压制
--- 执行端：仅服务端
---@param bLock boolean true 上锁，false 解锁
function YXRunningMachineComponent:NotifyControlLock(bLock)
    local PC = self:GetOwner()
    if PC == nil then
        return
    end

    local GameState = UGCGameSystem.GetGameState()

    -- 主机（Listen Server）玩家：服务端已在本端锁过，不发 RPC；
    -- 但动作压制跑在客户端，本端也要起一份
    if UGCPlayerControllerSystem.IsLocalController(PC) then
        if GameState ~= nil and GameState.YX_RPCComponent ~= nil then
            if bLock then
                GameState.YX_RPCComponent:StartActionGuard()
            else
                GameState.YX_RPCComponent:StopActionGuard()
            end
        end
        return
    end

    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end
    -- 可靠：锁/解锁状态不能丢
    GameState.YX_RPCComponent:SendToClient(PC, "S2C_SetControlLock", bLock)
end

--- 停止跑步（Reason 仅用于日志）：主动请求、死亡、换台、GM 都会走这里
--- 停止时解除控制锁定并把玩家移出 Box 范围（死亡与换台除外：死亡后 Pawn 不可用，换台由新机器重新吸附）
--- 执行端：仅服务端
---@param Reason string 停止原因（client_request / pawn_dead / switch_machine 等，用于日志与分支）
function YXRunningMachineComponent:StopRunning(Reason)
    -- 纠偏定时器先停：它依赖 ActiveMachine / ActivePawn，状态清掉后再跑就没有意义了
    self:StopSnapPin()

    -- 解除控制锁定：放在早退之前兜底，状态异常时也不能让玩家永久被锁
    self:UnlockPawnControl(self.ActivePawn)

    if self.ActiveMachine == nil then
        return
    end

    ugcprint("[YXRunningMachineComponent] 停止跑步, 原因=" .. tostring(Reason))

    local Machine = self.ActiveMachine
    local bMoveOut = (Reason ~= "pawn_dead" and Reason ~= "switch_machine")

    self:StopMachineTimer()

    -- 先移出 Box 再清状态（MovePawnOutOfBox 依赖 ActiveMachine / ActivePawn）
    if bMoveOut then
        self:MovePawnOutOfBox()
        -- 移出传送期间 EndOverlap 被传送屏蔽期罩住了，这里手动清计数。
        -- 不清的话残留计数会让下次进入时 Count>1 早退，表现为「再次进入不吸附不开始」
        self.OverlapCount[Machine] = nil
    end

    self.ActiveMachine = nil
    self.ActivePawn = nil
    self.ActiveAttrName = nil
    self.ActiveCfg = nil
    self.EnterLocation = nil

    self:NotifyRunningState(false)
end

--- 排下一步：单次定时器，回调里再排下一步（步间隔随速度变化，不能用固定间隔的循环定时器）
--- 执行端：仅服务端
function YXRunningMachineComponent:ScheduleNextStep()
    if self.ActiveMachine == nil or self.ActiveCfg == nil then
        return
    end

    local Interval = self:GetStepInterval(self.ActiveCfg, self.ActivePawn)
    if Interval <= 0 then
        self:StopRunning("invalid_step_interval")
        return
    end

    self.ActiveTimer = UGCTimerUtility.CreateLuaTimer(Interval, function()
        self:OnStep()
    end, false)
end

--- 走一步：每步立即生效（永久），然后排下一步
--- 执行端：仅服务端
function YXRunningMachineComponent:OnStep()
    if self.ActiveMachine == nil then
        return
    end

    -- 跑步期间 Pawn 已死亡/失效：停止
    if not self:IsPawnUsable(self.ActivePawn) then
        self:StopRunning("pawn_dead")
        return
    end

    -- 不再按「是否在范围内」判停止：移动已永久锁定，只能通过离开接口停止

    local StepSpeed = self:GetStepSpeed(self.ActiveCfg)
    if StepSpeed ~= 0 then
        -- 每步立即加到 Pawn 属性上（永久），并记入补回记录
        -- 外显速度由属性变化委托自动重算，这里不直接写 PlayerCurSpeed
        self:GrantSpeedScale(self.ActivePawn, self.ActiveAttrName, StepSpeed)
    end

    self:NotifyStep(StepSpeed)
    self:ScheduleNextStep()
end

--- 停掉并清理单步计时器
--- 执行端：仅服务端
function YXRunningMachineComponent:StopMachineTimer()
    if self.ActiveTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ActiveTimer)
        self.ActiveTimer = nil
    end
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 表现同步（服务端 → 客户端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 在指定玩家的 PlayerState 上广播委托（主机 Listen Server 的本地表现路径）
--- 必须用 PC 取 PlayerState：GetLocalPlayerState/GetLocalPlayerKey/GetLocalPlayerController 都只在客户端生效，
--- 在 DS 上调用会刷「API 调用环境错误」警告
--- 执行端：仅服务端
---@param PC UGCPlayerController 目标玩家控制器
---@param DelegateName string PlayerState 上的委托字段名
---@param ... any 透传给委托的参数
local function BroadcastToPlayerState(PC, DelegateName, ...)
    if PC == nil then
        return
    end
    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerController(PC)
    if PlayerState == nil or not UGCObjectUtility.IsObjectValid(PlayerState) then
        return
    end
    local Delegate = PlayerState[DelegateName]
    if Delegate ~= nil then
        Delegate:Broadcast(...)
    end
end

--- 每步通知（纯表现 → 不可靠单播；主机玩家本机直接广播委托）
--- 执行端：仅服务端
---@param StepSpeed number 本步增加的速度倍率
function YXRunningMachineComponent:NotifyStep(StepSpeed)
    local PC = self:GetOwner()
    if PC == nil then
        return
    end

    -- IsLocalController 双端可用（不能用 GetLocalPlayerKey/GetLocalPlayerController：它们只在客户端生效，DS 上调用会刷环境错误）
    -- 主机（Listen Server）玩家：本机直接广播委托，不走 RPC
    if UGCPlayerControllerSystem.IsLocalController(PC) then
        BroadcastToPlayerState(PC, "RunningMachineStepDelegate", StepSpeed)
        return
    end

    local GameState = UGCGameSystem.GetGameState()
    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end
    GameState.YX_RPCComponent:SendToClientUnreliable(PC, "S2C_RunningStep", StepSpeed)
end

--- 开始/停止状态通知（写复制属性 bRunningMachine 供 UI 读，可靠单播通知客户端）
--- 执行端：仅服务端
---@param bRunning boolean 是否正在跑步
function YXRunningMachineComponent:NotifyRunningState(bRunning)
    local PC = self:GetOwner()
    if PC == nil then
        return
    end

    local GameState = UGCGameSystem.GetGameState()

    -- 复制属性：UI 读它决定「离开」按钮是否可见（UI 重建也能读到正确状态）
    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerController(PC)
    if PlayerState ~= nil and UGCObjectUtility.IsObjectValid(PlayerState) then
        PlayerState.bRunningMachine = bRunning
    end

    -- 原地跑表现：广播给所有客户端（主机本机由组件内部直接播），各端把该角色切到奔跑动画
    if GameState ~= nil and GameState.YX_RPCComponent ~= nil then
        GameState.YX_RPCComponent:NotifyRunningAnim(PC, bRunning)
    end
    -- 主机玩家（Listen Server）：本机直接广播委托，不走 RPC
    if UGCPlayerControllerSystem.IsLocalController(PC) then
        BroadcastToPlayerState(PC, "RunningMachineStateDelegate", bRunning)
        return
    end

    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end
    GameState.YX_RPCComponent:SendToClient(PC, "S2C_RunningState", bRunning)
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 范围重叠（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 玩家碰到跑步机范围：按组件计数维护重叠，首次进入时补回永久速度并自动开始跑步
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@param PlayerPawn UGCPlayerPawn 踏上的玩家 Pawn
function YXRunningMachineComponent:OnPawnEnter(Machine, PlayerPawn)
    if not UGCGameSystem.IsServer() then
        return
    end

    if Machine == nil or PlayerPawn == nil then
        return
    end

    -- 同一Pawn的多个组件（胶囊体、Mesh等）会各触发一次BeginOverlap：按组件计数，只在第一次进入时生效
    local Count = (self.OverlapCount[Machine] or 0) + 1
    self.OverlapCount[Machine] = Count
    if Count > 1 then
        return
    end

    -- 复活检测没等到新Pawn时的兜底：踩上跑步机时先检查并补回永久速度
    self:RestoreSpeedScale(PlayerPawn)

    -- 碰到即开始：校验通过后吸附到中心并开始跑步（不锁移动，玩家走出 Box 即停）
    self:TryStartRunning()
end

--- 玩家离开跑步机范围：只维护 overlap 计数，不作为停止条件
--- 移动已永久锁定，玩家正常走不出去；停止只由离开接口触发（C2S_StopRunning / GM / 死亡）
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@param Pawn UGCPlayerPawn 离开的玩家 Pawn
function YXRunningMachineComponent:OnPawnLeave(Machine, Pawn)
    if not UGCGameSystem.IsServer() then
        return
    end

    if Machine == nil or Pawn == nil then
        return
    end

    -- 吸附/移出传送引发的 overlap 抖动不算玩家离开（屏蔽期内的 EndOverlap 一律忽略）
    if self:IsSnapGuarded() then
        return
    end

    -- 计数必须始终维护，否则之后重新进入时计数错乱
    local Count = (self.OverlapCount[Machine] or 0) - 1
    if Count > 0 then
        self.OverlapCount[Machine] = Count
        return
    end
    self.OverlapCount[Machine] = nil
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 永久速度的结算、补发与复活补回（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 把速度倍率加到 Pawn 上：Pawn 可用则立即加上；已死亡/失效则记入待补发，等复活后的新 Pawn 可用再补
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn 目标 Pawn
---@param AttrName string 结算到的属性名
---@param Value number 本次要增加的速度倍率
function YXRunningMachineComponent:GrantSpeedScale(Pawn, AttrName, Value)
    if AttrName == nil or Value == 0 then
        return
    end

    self.GrantedSpeedScale[AttrName] = (self.GrantedSpeedScale[AttrName] or 0) + Value

    if not self:IsPawnUsable(Pawn) then
        self.PendingSpeedScale[AttrName] = (self.PendingSpeedScale[AttrName] or 0) + Value
        ugcprint("[YXRunningMachineComponent] Pawn已死亡/失效, 待补发AddSpeedScale: " .. tostring(Value))
        return
    end

    -- 记录首次结算前的属性初始值，用于之后判断已结算的永久速度是否随旧Pawn丢失
    if self.BaseAttrValue[AttrName] == nil then
        self.BaseAttrValue[AttrName] = UGCAttributeSystem.GetGameAttributeValue(Pawn, AttrName)
        self.BaseAttrPawn[AttrName] = Pawn
    end

    UGCAttributeSystem.AddGameAttributeValue(Pawn, AttrName, Value)
end

--- 把速度倍率补回到 Pawn 上（幂等，可重复调用）：
---   当前属性仍等于初始值，说明 Pawn 上没有任何永久速度（复活后的新 Pawn，或加成已丢失），按累计总值全量补回，
---   总值里已经包含待补发的部分；否则只补发待补发的部分
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn 目标 Pawn
---@return boolean 有补回/补发为 true
function YXRunningMachineComponent:RestoreSpeedScale(Pawn)
    if not self:IsPawnUsable(Pawn) then
        return false
    end

    local AttrNames = {}
    for AttrName, _ in pairs(self.GrantedSpeedScale) do
        AttrNames[AttrName] = true
    end
    for AttrName, _ in pairs(self.PendingSpeedScale) do
        AttrNames[AttrName] = true
    end

    local bRestored = false
    for AttrName, _ in pairs(AttrNames) do
        local Granted = self.GrantedSpeedScale[AttrName] or 0
        local AddValue = self.PendingSpeedScale[AttrName] or 0
        local CurValue = UGCAttributeSystem.GetGameAttributeValue(Pawn, AttrName)
        local BaseValue = self.BaseAttrValue[AttrName]
        if BaseValue == nil then
            -- 还没有成功加到过存活的Pawn上，当前值即初始值
            BaseValue = CurValue
            self.BaseAttrValue[AttrName] = BaseValue
            self.BaseAttrPawn[AttrName] = Pawn
        end

        -- 同一个 Pawn 上不判定「加成丢失」：GM/其他系统把值改回初始属于外部意图，
        -- 补回会把改值顶掉。只有 Pawn 换代（死亡复活）才需要补回永久速度
        local BasePawn = self.BaseAttrPawn[AttrName]
        local bSamePawn = BasePawn ~= nil and BasePawn == Pawn
        local bBonusLost = (not bSamePawn) and Granted ~= 0 and CurValue ~= nil and BaseValue ~= nil
            and math.abs(CurValue - BaseValue) < 1e-4
        if bBonusLost then
            AddValue = Granted
        end

        if AddValue ~= 0 then
            UGCAttributeSystem.AddGameAttributeValue(Pawn, AttrName, AddValue)
            bRestored = true
            -- 补回后把基准切到当前 Pawn，同一代角色后续不再重复判定
            self.BaseAttrPawn[AttrName] = Pawn
            ugcprint("[YXRunningMachineComponent] 补回/补发AddSpeedScale: " .. tostring(AddValue) .. ", AttrName: " .. tostring(AttrName))
        end
        self.PendingSpeedScale[AttrName] = nil
    end

    return bRestored
end

--- 玩家死亡时由 UGCPlayerPawn 调用：停止跑步，随后轮询等待复活后的新 Pawn 以补回永久速度
--- 执行端：仅服务端
---@param DeadPawn UGCPlayerPawn 死亡的 Pawn
function YXRunningMachineComponent:OnOwnerPawnDead(DeadPawn)
    if not UGCGameSystem.IsServer() then
        return
    end

    self.DeadPawn = DeadPawn
    self:StopRunning("pawn_dead")
    self:StartNewPawnCheck()
end

--- 取本组件所属玩家的当前 Pawn
--- 执行端：双端可用
---@return UGCPlayerPawn|nil 取不到返回 nil
function YXRunningMachineComponent:GetOwnerPawn()
    local Owner = self:GetOwner()
    if Owner == nil then
        return nil
    end
    return UGCGameSystem.GetPlayerPawnByPlayerController(Owner)
end

--- 启动「等待复活后新 Pawn」的轮询（有已结算/待补发的速度才轮询）
--- 执行端：仅服务端
function YXRunningMachineComponent:StartNewPawnCheck()
    if self.NewPawnCheckTimer ~= nil then
        return
    end

    -- 没有需要补回的永久速度时不轮询
    if next(self.GrantedSpeedScale) == nil and next(self.PendingSpeedScale) == nil then
        return
    end

    self.NewPawnCheckTimer = UGCTimerUtility.CreateLuaTimer(NewPawnCheckInterval, function()
        self:CheckNewPawn()
    end, true)
end

--- 停止「等待复活后新 Pawn」的轮询
--- 执行端：仅服务端
function YXRunningMachineComponent:StopNewPawnCheck()
    if self.NewPawnCheckTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.NewPawnCheckTimer)
        self.NewPawnCheckTimer = nil
    end
end

--- 轮询一次：新 Pawn 可用且不是刚死的那个时，补回永久速度并重挂外显监听
--- 执行端：仅服务端
function YXRunningMachineComponent:CheckNewPawn()
    local NewPawn = self:GetOwnerPawn()
    -- 还没有可用的（存活的）新Pawn：继续等
    if not self:IsPawnUsable(NewPawn) or NewPawn == self.DeadPawn then
        return
    end

    self.DeadPawn = nil
    self:RestoreSpeedScale(NewPawn)
    -- 新 Pawn 上补回属性后，监听要改挂到新 Pawn 并重算外显
    self:BindSpeedWatch()
    self:StopNewPawnCheck()
end

--- Pawn 是否可以承接属性加成：存在、有效且未死亡
--- 执行端：双端可用
---@param Pawn UGCPlayerPawn 待判定的 Pawn
---@return boolean 可用为 true
function YXRunningMachineComponent:IsPawnUsable(Pawn)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return false
    end

    if DeadTag == nil then
        DeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead")
    end
    if DeadTag ~= nil and UGCGameplayTagSystem.IsValidTag(DeadTag) then
        return not UGCPersistEffectSystem.HasDynamicState(Pawn, DeadTag)
    end
    return true
end

return YXRunningMachineComponent
