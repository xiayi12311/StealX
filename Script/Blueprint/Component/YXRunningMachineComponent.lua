---@class YXRunningMachineComponent_C:ActorComponent
--Edit Below--
-- 跑步机组件（挂在 PlayerController 上，每个玩家一份）
-- 作用：永久增加玩家速度。玩家在自己领地的跑步机上「交互开始」后按步累加，每步立即生效。
-- 规则：
--   1. 开始跑步需要交互触发（2D UI 按钮 → C2S），服务端做三重校验：在范围内、机器在自己领地内、Pawn 存活；
--   2. 步频随玩家当前速度变化：速度倍率越高，步间隔越短（速度越快，获得速度越快）；
--   3. 每步获得的速度 = 跑步机加速度 ×（轨迹倍率 + 购买的训练速度倍率 + 活动道具增益），每步立即加到 Pawn 属性上；
--   4. 永久速度挂在 Pawn 上，玩家死亡后随旧 Pawn 丢失，复活得到新 Pawn 时自动补回。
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

-- 单步间隔下限（秒）：速度倍率无限增长时，防止定时器退化成每帧触发
local MinStepInterval = 0.05

-- 核心速度倍率属性名：真正影响移动速度的唯一属性，外显速度由它换算
local CoreSpeedAttrName = "UGCGeneralMoveSpeedScale"

-- 外显速度基准值：外显速度 = DisplayBaseSpeed × 核心倍率
-- 倍率 1.0（初始）→ 100；倍率 1.5 → 150。改口径只改这一个数
local DisplayBaseSpeed = 100

-- 死亡状态标签（首次使用时获取并缓存）
local DeadTag = nil

-- ⭐ 外显速度换算（纯函数，双端共用：服务端算 PlayerCurSpeed，客户端算飘字增量）⭐
-- 外显速度 = DisplayBaseSpeed × 核心倍率；倍率非正时按 0 兜底，避免算出负速度
function YXRunningMachineComponent.CalcDisplaySpeed(Scale)
    local Value = tonumber(Scale) or 0
    if Value < 0 then
        Value = 0
    end
    return DisplayBaseSpeed * Value
end

function YXRunningMachineComponent:ReceiveBeginPlay()
    YXRunningMachineComponent.SuperClass.ReceiveBeginPlay(self)
    -- 注意：必须初始化为实例级表（不能放类定义处，否则所有玩家实例共享一份数据会互相污染）

    -- 当前正在跑的那台跑步机及其状态
    self.ActiveMachine = nil       -- 当前在跑的跑步机
    self.ActivePawn = nil          -- 在这台跑步机上的玩家Pawn
    self.ActiveAttrName = nil      -- 这台跑步机结算的属性名
    self.ActiveCfg = nil           -- 这台跑步机的配置行
    self.ActiveTimer = nil         -- 单步计时器句柄（单次定时器，回调里再排下一步）

    -- 外显速度同步：监听核心倍率属性变化，属性变了就重算 PlayerCurSpeed
    self.SpeedWatchPawn = nil      -- 当前已挂监听的 Pawn
    self.SpeedWatchDelegate = nil  -- 属性变化委托句柄

    -- 玩家Pawn与各跑步机的重叠情况：同一Pawn的多个组件（胶囊体、Mesh等）会各触发一次Overlap，按组件计数
    self.OverlapCount = {}         -- [Machine] = 仍在重叠的组件数，nil 表示已完全离开

    -- 永久速度的结算记录，用于玩家死亡复活后补回
    self.GrantedSpeedScale = {}    -- [AttrName] = 已结算的速度倍率累计值
    self.PendingSpeedScale = {}    -- [AttrName] = 结算时Pawn已死亡而未能加上的速度倍率，等新Pawn可用后补发
    self.BaseAttrValue = {}        -- [AttrName] = 首次结算前的属性初始值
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

function YXRunningMachineComponent:ReceiveEndPlay()
    -- 清理计时器
    self:StopMachineTimer()
    self:StopNewPawnCheck()
    if self.SpeedWatchTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.SpeedWatchTimer)
        self.SpeedWatchTimer = nil
    end
    self:UnbindSpeedWatch()
    self.OverlapCount = {}
    YXRunningMachineComponent.SuperClass.ReceiveEndPlay(self)
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 外显速度同步（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 重算外显速度并写入 PlayerState.PlayerCurSpeed（复制属性，UI 直接显示它）
-- 唯一写入点：别处不要再写 PlayerCurSpeed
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

-- 把属性变化监听挂到当前 Pawn 上（Pawn 换了要重挂）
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

function YXRunningMachineComponent:UnbindSpeedWatch()
    if self.SpeedWatchPawn ~= nil and self.SpeedWatchDelegate ~= nil
        and UGCObjectUtility.IsObjectValid(self.SpeedWatchPawn) then
        UGCAttributeSystem.RemoveGameAttributeChangedDelegate(self.SpeedWatchPawn, CoreSpeedAttrName, self.SpeedWatchDelegate)
    end
    self.SpeedWatchPawn = nil
    self.SpeedWatchDelegate = nil
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 配置加载与表数据访问相关 ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 加载跑步机配置表（进程内只加载一次）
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

-- 按ID取配置行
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

-- 表内已配置的ID列表（仅用于日志排查）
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

-- 配置行是否可用：
--   AddInterval  = 基础步间隔（速度倍率为 1 时的步间隔），必须大于 0
--   AddSpeedScale = 跑步机加速度（每步的基础速度增量），必须是数值
--   AttrName     = 结算到的 Pawn 属性名，必须已配置
function YXRunningMachineComponent:IsValidConfig(Cfg)
    if Cfg == nil then
        return false
    end

    local AddInterval = tonumber(Cfg.AddInterval)
    local AddSpeedScale = tonumber(Cfg.AddSpeedScale)
    local AttrName = Cfg.AttrName

    if AddInterval == nil or AddInterval <= 0 then
        ugcprint("[YXRunningMachineComponent] 配置错误, AddInterval(基础步间隔)必须大于0: " .. tostring(Cfg.AddInterval))
        return false
    end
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
-- 临时验证开关：为 true 时三个倍率都返回 1（和=3），仅用于验证链路能真正加速度
-- 接真实数据源后置回 false
local bTempScaleForVerify = true

-- 轨迹倍率
function YXRunningMachineComponent:GetTrackScale()
    if bTempScaleForVerify then
        return 1
    end
    return 0
end

-- 购买的训练速度倍率
function YXRunningMachineComponent:GetTrainScale()
    if bTempScaleForVerify then
        return 1
    end
    return 0
end

-- 活动道具增益
function YXRunningMachineComponent:GetActivityScale()
    if bTempScaleForVerify then
        return 1
    end
    return 0
end

-- 每步获得的速度 = 跑步机加速度 ×（轨迹倍率 + 购买的训练速度倍率 + 活动道具增益）
function YXRunningMachineComponent:GetStepSpeed(Cfg)
    if Cfg == nil then
        return 0
    end

    local Accel = tonumber(Cfg.AddSpeedScale) or 0
    local Multiplier = (self:GetTrackScale() or 0) + (self:GetTrainScale() or 0) + (self:GetActivityScale() or 0)
    return Accel * Multiplier
end

-- 下一步的间隔 = 基础步间隔 ÷ 当前速度倍率（速度越快，步频越快）；倍率取不到或非正时按基础间隔
function YXRunningMachineComponent:GetStepInterval(Cfg, Pawn)
    local BaseInterval = tonumber(Cfg and Cfg.AddInterval) or 0
    if BaseInterval <= 0 then
        return 0
    end

    local AttrName = Cfg.AttrName
    local Scale = 0
    if Pawn ~= nil and AttrName ~= nil then
        Scale = tonumber(UGCAttributeSystem.GetGameAttributeValue(Pawn, AttrName)) or 0
    end

    if Scale <= 0 then
        return BaseInterval
    end

    local Interval = BaseInterval / Scale
    if Interval < MinStepInterval then
        Interval = MinStepInterval
    end
    return Interval
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 范围与归属校验（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 指定跑步机是否仍与玩家 Pawn 重叠
function YXRunningMachineComponent:IsMachineInRange(Machine)
    if Machine == nil then
        return false
    end
    local Count = self.OverlapCount[Machine]
    return Count ~= nil and Count > 0
end

-- 跑步机是否属于本玩家：机器位置落在本玩家自己的领地范围内
function YXRunningMachineComponent:IsMachineOwnedByMe(Machine)
    if Machine == nil or not UGCObjectUtility.IsObjectValid(Machine) then
        return false
    end

    local Owner = self:GetOwner()
    if Owner == nil then
        return false
    end

    local TerritoryComp = Owner.YXTerritoryComponent
    if TerritoryComp == nil then
        ugcprint("[YXRunningMachineComponent] 归属校验失败：本玩家 PC 上没有 YXTerritoryComponent")
        return false
    end

    local MachineLoc = UGCActorComponentUtility.GetActorLocation(Machine)
    if MachineLoc == nil then
        ugcprint("[YXRunningMachineComponent] 归属校验失败：取不到跑步机位置")
        return false
    end

    local bOwned = TerritoryComp:IsPositionInMyTerritory(MachineLoc)
    if not bOwned then
        -- 排查用：机器坐标、我的领地编号与领地范围
        local MyTerritory = TerritoryComp:GetMyTerritory()
        local TerritoryID = "无（尚未认领到领地）"
        if MyTerritory ~= nil and UGCObjectUtility.IsObjectValid(MyTerritory) then
            TerritoryID = tostring(MyTerritory:GetTerritoryID())
        end
        ugcprint(string.format(
            "[YXRunningMachineComponent] 归属校验失败：机器不在我的领地内 MachineLoc=(%.0f,%.0f,%.0f) 我的领地ID=%s",
            MachineLoc.X or 0, MachineLoc.Y or 0, MachineLoc.Z or 0, TerritoryID))
    end
    return bOwned
end

-- 找出范围内、且属于本玩家的跑步机（没有则返回 nil）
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
-- 交互请求开始跑步：服务端三重校验（在范围内 / 机器在自己领地内 / Pawn 存活）通过后才开始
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

    ugcprint("[YXRunningMachineComponent] 开始跑步 MachineID=" .. tostring(Machine.RunningMachineID)
        .. ", PlayerKey=" .. tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)))

    self:ScheduleNextStep()
    self:NotifyRunningState(true)
    return true
end

-- 停止跑步（Reason 仅用于日志）：离开范围、死亡、换台、玩家主动停止都会走这里
function YXRunningMachineComponent:StopRunning(Reason)
    if self.ActiveMachine == nil then
        return
    end

    ugcprint("[YXRunningMachineComponent] 停止跑步, 原因=" .. tostring(Reason))

    self:StopMachineTimer()
    self.ActiveMachine = nil
    self.ActivePawn = nil
    self.ActiveAttrName = nil
    self.ActiveCfg = nil

    self:NotifyRunningState(false)
end

-- 排下一步：单次定时器，回调里再排下一步（步间隔随速度变化，不能用固定间隔的循环定时器）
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

-- 走一步：每步立即生效（永久），然后排下一步
function YXRunningMachineComponent:OnStep()
    if self.ActiveMachine == nil then
        return
    end

    -- 跑步期间 Pawn 已死亡/失效：停止
    if not self:IsPawnUsable(self.ActivePawn) then
        self:StopRunning("pawn_dead")
        return
    end

    -- 离开事件没触发时的兜底：已不在范围内就停
    if not self:IsMachineInRange(self.ActiveMachine) then
        self:StopRunning("out_of_range")
        return
    end

    local StepSpeed = self:GetStepSpeed(self.ActiveCfg)
    if StepSpeed ~= 0 then
        -- 每步立即加到 Pawn 属性上（永久），并记入补回记录
        -- 外显速度由属性变化委托自动重算，这里不直接写 PlayerCurSpeed
        self:GrantSpeedScale(self.ActivePawn, self.ActiveAttrName, StepSpeed)
    end

    self:NotifyStep(StepSpeed)
    self:ScheduleNextStep()
end

-- 停掉并清理单步计时器
function YXRunningMachineComponent:StopMachineTimer()
    if self.ActiveTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ActiveTimer)
        self.ActiveTimer = nil
    end
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 表现同步（服务端 → 客户端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 客户端表现统一挂在 PlayerState 的委托上：主机（Listen Server）玩家本机直接广播，其余玩家走 S2C RPC
-- 主机路径必须用 PC 取 PlayerState：GetLocalPlayerState/GetLocalPlayerKey/GetLocalPlayerController 都只在客户端生效，
-- 在 DS 上调用会刷「API 调用环境错误」警告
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

-- 每步通知（纯表现 → 不可靠单播）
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

-- 开始/停止状态通知（可靠单播）
function YXRunningMachineComponent:NotifyRunningState(bRunning)
    local PC = self:GetOwner()
    if PC == nil then
        return
    end

    if UGCPlayerControllerSystem.IsLocalController(PC) then
        BroadcastToPlayerState(PC, "RunningMachineStateDelegate", bRunning)
        return
    end

    local GameState = UGCGameSystem.GetGameState()
    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end
    GameState.YX_RPCComponent:SendToClient(PC, "S2C_RunningState", bRunning)
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 范围重叠（仅服务端，只做计数与离开停止） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 玩家踏上跑步机范围（Machine:跑步机Actor, PlayerPawn:踏上的玩家Pawn）：只记范围，不再自动开始跑步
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
end

-- 玩家离开跑步机范围：停止跑步
function YXRunningMachineComponent:OnPawnLeave(Machine, Pawn)
    if not UGCGameSystem.IsServer() then
        return
    end

    if Machine == nil or Pawn == nil then
        return
    end

    -- 仍有组件（胶囊体、Mesh等）与跑步机重叠时，玩家还没有真正离开
    local Count = (self.OverlapCount[Machine] or 0) - 1
    if Count > 0 then
        self.OverlapCount[Machine] = Count
        return
    end
    self.OverlapCount[Machine] = nil

    if self.ActiveMachine == Machine then
        self:StopRunning("leave_range")
    end
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 永久速度的结算、补发与复活补回（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 把速度倍率加到Pawn上：Pawn可用则立即加上；已死亡/失效则记入待补发，等复活后的新Pawn可用再补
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
    end

    UGCAttributeSystem.AddGameAttributeValue(Pawn, AttrName, Value)
end

-- 把速度倍率补回到Pawn上（幂等，可重复调用）：
--   当前属性仍等于初始值，说明 Pawn 上没有任何永久速度（复活后的新Pawn，或加成已丢失），按累计总值全量补回，
--   总值里已经包含待补发的部分；否则只补发待补发的部分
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
        end

        local bBonusLost = Granted ~= 0 and CurValue ~= nil and BaseValue ~= nil and math.abs(CurValue - BaseValue) < 1e-4
        if bBonusLost then
            AddValue = Granted
        end

        if AddValue ~= 0 then
            UGCAttributeSystem.AddGameAttributeValue(Pawn, AttrName, AddValue)
            bRestored = true
            ugcprint("[YXRunningMachineComponent] 补回/补发AddSpeedScale: " .. tostring(AddValue) .. ", AttrName: " .. tostring(AttrName))
        end
        self.PendingSpeedScale[AttrName] = nil
    end

    return bRestored
end

-- 玩家死亡时由UGCPlayerPawn调用：停止跑步，随后轮询等待复活后的新Pawn以补回永久速度
function YXRunningMachineComponent:OnOwnerPawnDead(DeadPawn)
    if not UGCGameSystem.IsServer() then
        return
    end

    self.DeadPawn = DeadPawn
    self:StopRunning("pawn_dead")
    self:StartNewPawnCheck()
end

function YXRunningMachineComponent:GetOwnerPawn()
    local Owner = self:GetOwner()
    if Owner == nil then
        return nil
    end
    return UGCGameSystem.GetPlayerPawnByPlayerController(Owner)
end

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

function YXRunningMachineComponent:StopNewPawnCheck()
    if self.NewPawnCheckTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.NewPawnCheckTimer)
        self.NewPawnCheckTimer = nil
    end
end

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

-- Pawn是否可以承接属性加成：存在、有效且未死亡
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
