---@class YXRunningMachineComponent_C:ActorComponent
--Edit Below--
-- 跑步机组件（挂在 PlayerController 上，每个玩家一份）
-- 作用：永久增加玩家速度。玩家踏上跑步机后按配置间隔累加，离开（或死亡）时把累计的速度倍率一次性结算到 Pawn 的属性上。
-- 规则：
--   1. 同一时刻只允许一台跑步机累计，踩上新的跑步机时先结算原来那台；
--   2. 永久速度挂在 Pawn 上，玩家死亡后随旧 Pawn 丢失，复活得到新 Pawn 时自动补回。
local YXRunningMachineComponent = {}

-- 跑步机配置表路径
local RunningMachineTablePath = 'Asset/Data/Table/YX_RunningMachineTable.YX_RunningMachineTable'

-- 表数据为进程内只读：用模块级变量缓存，同一进程里所有玩家的组件实例共用一份（服务器、客户端各自缓存）
local RunningMachineConfig = nil
local ConfigByID = nil
local ConfigLoadFailedLog = false

-- 复活后检测新 Pawn 的轮询间隔（秒）
local NewPawnCheckInterval = 0.5

-- 死亡状态标签（首次使用时获取并缓存）
local DeadTag = nil

function YXRunningMachineComponent:ReceiveBeginPlay()
    YXRunningMachineComponent.SuperClass.ReceiveBeginPlay(self)
    -- 注意：必须初始化为实例级表（不能放类定义处，否则所有玩家实例共享一份数据会互相污染）

    -- 当前在累计的那台跑步机及其状态
    self.ActiveMachine = nil       -- 当前在累计的跑步机
    self.ActivePawn = nil          -- 踏上这台跑步机的玩家Pawn
    self.ActiveAttrName = nil      -- 这台跑步机结算的属性名
    self.ActiveTimer = nil         -- 累加用的循环计时器句柄
    self.AccumSpeedScale = 0       -- 本台已累计的速度倍率
    self.AccumSpeed = 0            -- 本台已累计的速度（用于刷新PlayerCurSpeed）
    self.BaseSpeed = 0             -- 踏上时的PlayerCurSpeed

    -- 玩家Pawn与各跑步机的重叠情况：同一Pawn的多个组件（胶囊体、Mesh等）会各触发一次Overlap，按组件计数
    self.OverlapCount = {}         -- [Machine] = 仍在重叠的组件数，nil 表示已完全离开

    -- 永久速度的结算记录，用于玩家死亡复活后补回
    self.GrantedSpeedScale = {}    -- [AttrName] = 已结算的速度倍率累计值
    self.PendingSpeedScale = {}    -- [AttrName] = 结算时Pawn已死亡而未能加上的速度倍率，等新Pawn可用后补发
    self.BaseAttrValue = {}        -- [AttrName] = 首次结算前的属性初始值
    self.DeadPawn = nil            -- 最近一次死亡的Pawn，用于识别复活后的新Pawn
    self.NewPawnCheckTimer = nil   -- 等待复活后新Pawn的轮询计时器句柄
end

-- function YXRunningMachineComponent:ReceiveTick(DeltaTime)
--     YXRunningMachineComponent.SuperClass.ReceiveTick(self, DeltaTime)
-- end

function YXRunningMachineComponent:ReceiveEndPlay()
    -- 清理计时器
    self:StopMachineTimer()
    self:StopNewPawnCheck()
    self.OverlapCount = {}
    YXRunningMachineComponent.SuperClass.ReceiveEndPlay(self)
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

-- 配置行是否可用：累加间隔必须大于0（否则计时器会每帧执行），累加值与属性名必须已配置
function YXRunningMachineComponent:IsValidConfig(Cfg)
    if Cfg == nil then
        return false
    end

    local AddInterval = tonumber(Cfg.AddInterval)
    local AddSpeedScale = tonumber(Cfg.AddSpeedScale)
    local AddSpeed = tonumber(Cfg.AddSpeed)
    local AttrName = Cfg.AttrName

    if AddInterval == nil or AddInterval <= 0 then
        ugcprint("[YXRunningMachineComponent] 配置错误, AddInterval必须大于0: " .. tostring(Cfg.AddInterval))
        return false
    end
    if AddSpeedScale == nil or AddSpeed == nil then
        ugcprint("[YXRunningMachineComponent] 配置错误, AddSpeedScale/AddSpeed未配置为数值")
        return false
    end
    if AttrName == nil or (type(AttrName) == "string" and AttrName == "") then
        ugcprint("[YXRunningMachineComponent] 配置错误, AttrName未配置")
        return false
    end

    return true
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 跑步机逻辑相关（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 玩家踏上跑步机（Machine:跑步机Actor, PlayerPawn:踏上的玩家Pawn）：开始在这台上累计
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

    ugcprint("[YXRunningMachineComponent] OnPawnEnter PlayerKey=" .. tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(PlayerPawn))
        .. ", MachineID=" .. tostring(Machine.RunningMachineID))

    -- 复活检测没等到新Pawn时的兜底：踩上跑步机时先检查并补回永久速度
    self:RestoreSpeedScale(PlayerPawn)

    -- 已死亡的Pawn（如尸体被挪到跑步机上）不累计
    if not self:IsPawnUsable(PlayerPawn) then
        return
    end

    self:TryActivate(Machine, PlayerPawn)
end

-- 玩家离开跑步机：停表并按累计值一次性结算属性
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

    ugcprint("[YXRunningMachineComponent] OnPawnLeave")

    if self.ActiveMachine == Machine then
        self:SettleActive()
    end

    -- 离开后若还站在另一台跑步机的范围内（两台范围有重叠时会出现），接续那台的累计
    local NextMachine = next(self.OverlapCount)
    if NextMachine ~= nil and NextMachine ~= self.ActiveMachine and self:IsPawnUsable(Pawn) then
        self:TryActivate(NextMachine, Pawn)
    end
end

-- 让玩家开始在指定跑步机上累计（不处理Overlap计数）
function YXRunningMachineComponent:TryActivate(Machine, Pawn)
    -- 已经在这台上累计：不重复起计时器
    if self.ActiveMachine == Machine then
        return
    end

    local Cfg = self:GetConfigByID(Machine.RunningMachineID)
    if not self:IsValidConfig(Cfg) then
        return
    end

    -- 同一时刻只允许一台跑步机累计：先结算正在累计的那台
    if self.ActiveMachine ~= nil and self.ActiveMachine ~= Machine then
        self:SettleActive()
    end

    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    if PlayerState == nil then
        return
    end

    local AddInterval = tonumber(Cfg.AddInterval)
    local AddSpeedScale = tonumber(Cfg.AddSpeedScale)
    local AddSpeed = tonumber(Cfg.AddSpeed)

    self.ActiveMachine = Machine
    self.ActivePawn = Pawn
    self.ActiveAttrName = Cfg.AttrName
    self.AccumSpeedScale = 0
    self.AccumSpeed = 0
    self.BaseSpeed = tonumber(PlayerState.PlayerCurSpeed) or 0

    -- 踏上时创建循环计时器，记录句柄
    self.ActiveTimer = UGCTimerUtility.CreateLuaTimer(AddInterval, function()
        -- 累计期间Pawn已死亡/失效：立即停止累计并结算，避免给已死亡的玩家持续累加
        self:CheckActivePawnUsable()
        if self.ActiveMachine == nil then
            return
        end

        -- 每AddInterval秒累加一次
        self.AccumSpeedScale = self.AccumSpeedScale + AddSpeedScale
        self.AccumSpeed = self.AccumSpeed + AddSpeed
        PlayerState.PlayerCurSpeed = self.BaseSpeed + self.AccumSpeed
    end, true)
end

-- 当前正在累计的Pawn已死亡/失效时，停止累计并结算
function YXRunningMachineComponent:CheckActivePawnUsable()
    if self.ActiveMachine == nil or self:IsPawnUsable(self.ActivePawn) then
        return
    end

    ugcprint("[YXRunningMachineComponent] 累计中的Pawn已死亡/失效，停止累计并结算")
    self:SettleActive()
end

-- 停表并把本台累计的速度倍率一次性结算到玩家属性上
function YXRunningMachineComponent:SettleActive()
    if self.ActiveMachine == nil then
        return
    end

    self:StopMachineTimer()

    local Pawn = self.ActivePawn
    local AttrName = self.ActiveAttrName
    local AddSpeedScale = self.AccumSpeedScale

    self.ActiveMachine = nil
    self.ActivePawn = nil
    self.ActiveAttrName = nil
    self.AccumSpeedScale = 0
    self.AccumSpeed = 0

    self:GrantSpeedScale(Pawn, AttrName, AddSpeedScale)
    ugcprint("[YXRunningMachineComponent] 结算AddSpeedScale: " .. tostring(AddSpeedScale) .. ", AttrName: " .. tostring(AttrName))

    -- 打印结算后的当前属性值
    if self:IsPawnUsable(Pawn) then
        local CurValue = UGCAttributeSystem.GetGameAttributeValue(Pawn, AttrName)
        ugcprint("[YXRunningMachineComponent] 当前属性(" .. tostring(AttrName) .. "): " .. tostring(CurValue))
    end
end

-- 停掉并清理累加计时器
function YXRunningMachineComponent:StopMachineTimer()
    if self.ActiveTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ActiveTimer)
        self.ActiveTimer = nil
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

-- 玩家死亡时由UGCPlayerPawn调用：停止累计并结算，随后轮询等待复活后的新Pawn以补回永久速度
function YXRunningMachineComponent:OnOwnerPawnDead(DeadPawn)
    if not UGCGameSystem.IsServer() then
        return
    end

    self.DeadPawn = DeadPawn
    self:CheckActivePawnUsable()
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
