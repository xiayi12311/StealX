---@class YX_DayNightComponent_C:ActorComponent
--Edit Below--
local YX_DayNightComponent = {}
local TerrainRuntime = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainRuntime")
local DayDuration, NightDuration, BlendDuration = 300, 12, 2
local WeatherNightStart = 120 -- 天气资产中的渐暗起点，独立于玩法计时
local function PhaseDuration(Phase)
    return Phase == "Night" and NightDuration or DayDuration
end

local Delegate = require("common.Delegate")
local AreaBase = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")

-- 阶段变化委托（Phase, RemainSeconds）：双端都会广播
YX_DayNightComponent.PhaseChangedDelegate = Delegate.New()

-- ⭐ 生命周期 ⭐
function YX_DayNightComponent:ReceiveBeginPlay()
    YX_DayNightComponent.SuperClass.ReceiveBeginPlay(self)
    -- 自定义全局消息必须先注册，否则监听与广播都找不到
    UGCGenericMessageSystem.RegisterUserDefinedMessage("YX.DayNight.PhaseChanged")
    if UGCGameSystem.IsServer() then
        self.Phase = "Day"
        self.bRunning = false
        self.Timer = UGCTimerUtility.CreateLuaTimer(0.1, function()
            if UE.IsValid(self) then self:OnServerTick() end
        end, true)
        self.PlayerEnterMessage = UGCGenericMessageSystem.Messages.UGC.Player.PlayerEnter
        self.PlayerEnterListener = UGCGameSystem.GetGameState()
        if UE.IsValid(self.PlayerEnterListener) then
            UGCGenericMessageSystem.ListenGlobalMessage(self.PlayerEnterListener, self.PlayerEnterMessage,
                self.PlayerEnterListener, function(...) self:OnPlayerEntered(...) end)
        end
        return
    end
    self.Phase = "Day"
    self.PhaseEndTime = nil
    self.Timer = UGCTimerUtility.CreateLuaTimer(1, function()
        if UE.IsValid(self) then self:OnClientTick() end
    end, true)
    -- 补中途加入：等服务端单播当前阶段
    UGCTimerUtility.CreateLuaTimer(1, function()
        if not UE.IsValid(self) then return end
        local GameState = UGCGameSystem.GetGameState()
        if UE.IsValid(GameState) and UE.IsValid(GameState.YX_RPCComponent) then
            GameState.YX_RPCComponent:SendToServerWithKey("C2S_RequestPhase")
        end
    end, false)
end

function YX_DayNightComponent:ReceiveEndPlay()
    if self.Timer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.Timer)
        self.Timer = nil
    end
    if self.PlayerEnterMessage ~= nil then
        UGCGenericMessageSystem.UnListenMessage(self.PlayerEnterListener, self.PlayerEnterMessage)
        self.PlayerEnterMessage = nil
        self.PlayerEnterListener = nil
    end
    YX_DayNightComponent.SuperClass.ReceiveEndPlay(self)
end

-- ⭐ 阶段计时（服务端） ⭐
-- 按时间戳差值推进，定时器只负责唤醒，避免累计漂移
function YX_DayNightComponent:OnServerTick()
    if not UGCGameSystem.IsServer() then return end
    if self.bRunning and self:GetRemainSeconds() <= 0 then
        self:ApplyPhase(self.Phase == "Night" and "Day" or "Night", false)
    end
end

-- 进入阶段：Reset 与 Day 同一帧完成，不能延后
function YX_DayNightComponent:ApplyPhase(Phase, bInitial)
    self.Phase = Phase
    self.bInitialDay = bInitial
    self.PhaseEndTime = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds() + PhaseDuration(Phase)
    if Phase == "Night" then
        self:HandleNight()
    elseif not bInitial then
        self:HandleDayReset()
    end
    self:BroadcastPhase()
end

-- 首个玩家进场才开始计时，保证开局一定是白天
function YX_DayNightComponent:EnsureStarted()
    if self.bRunning then return end
    self.bRunning = true
    self:ApplyPhase("Day", true)
end

-- 开局直接天亮，后续白天的前两秒走序列末尾的夜转昼过渡。
function YX_DayNightComponent:GetSequenceTime()
    if not self.PhaseEndTime then return 0 end
    local Elapsed = PhaseDuration(self.Phase) - self:GetRemainSeconds()
    if self.Phase == "Night" then return WeatherNightStart + Elapsed end
    if not self.bInitialDay and Elapsed < BlendDuration then
        return WeatherNightStart + NightDuration + Elapsed
    end
    -- 只循环晴天段，给两次客户端校时之间的自然播放留出余量。
    return math.max(0, Elapsed - BlendDuration) % (WeatherNightStart - BlendDuration)
end

function YX_DayNightComponent:BroadcastPhase()
    local Remain = self:GetRemainSeconds()
    local GameState = UGCGameSystem.GetGameState()
    if UE.IsValid(GameState) and UE.IsValid(GameState.YX_RPCComponent) then
        GameState.YX_RPCComponent:Multicast(GameState.YX_RPCComponent, "S2C_DayNightChanged", self.Phase, self.PhaseEndTime, self.bInitialDay)
    end
    -- 主机与纯服务端自己也走一遍：门卫的碰撞墙服务端也要切
    self:NotifyPhaseChanged(self.Phase, Remain)
end

function YX_DayNightComponent:NotifyPhaseChanged(Phase, Remain)
    UGCGenericMessageSystem.BroadcastUserDefinedGlobalMessage("YX.DayNight.PhaseChanged", Phase, Remain)
    YX_DayNightComponent.PhaseChangedDelegate:Broadcast(Phase, Remain)
end

-- ⭐ 夜晚处理（服务端） ⭐
function YX_DayNightComponent:HandleNight()
    if not UGCGameSystem.IsServer() then return end
    local GuardiansToReset = {}
    for _, Area in ipairs(AreaBase:GetFieldAreaList()) do
        local Guardian = Area:GetGuardian()
        if UE.IsValid(Guardian) and (Guardian:GetChaseTargetKey() > 0
            or Guardian:IsReturningHome() or Guardian.bReturnHomeFlag) then
            GuardiansToReset[#GuardiansToReset + 1] = Guardian
        end
    end

    local StartClass = UE.LoadClass("/Script/Engine.PlayerStart")
    local Starts = StartClass and UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), StartClass) or nil
    local NightStart, FallbackStart
    for _, Start in ipairs(Starts or {}) do
        if UE.IsValid(Start) then
            local Class = UGCObjectUtility.GetObjectClass(Start)
            if UE.IsValid(Class) and UGCObjectUtility.GetObjectName(Class) == "BP_STPlayerStart_C" then
                NightStart = Start
                break
            end
            FallbackStart = FallbackStart or Start
        end
    end

    for _, PC in ipairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if UE.IsValid(PC) then
            local State = UGCGameSystem.GetPlayerStateByPlayerController(PC)
            if UE.IsValid(State) then State:RefreshAppraisalNight() end
            self:SendPlayerHome(PC, NightStart, FallbackStart)
        end
    end

    for _, Guardian in ipairs(GuardiansToReset) do
        if UE.IsValid(Guardian) then Guardian:ReturnToSleepAtNight() end
    end
    for _, Terrain in ipairs(TerrainRuntime.GetTerrains() or {}) do
        if UE.IsValid(Terrain) and not AreaBase:IsInLobby(UGCActorComponentUtility.GetActorLocation(Terrain)) then
            Terrain:ResetAtNight()
        end
    end
end

-- 大厅外即使尚未配置野外区域，也要在天黑时送回。
function YX_DayNightComponent:SendPlayerHome(PC, NightStart, FallbackStart)
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if not UE.IsValid(Pawn) then return end
    local Location = UGCActorComponentUtility.GetActorLocation(Pawn)
    if Location == nil or AreaBase:IsInLobby(Location) then return end

    local PlayerKey = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    -- 传送不触发重叠结束事件，区域侧的门卫箭头记录要手动清
    for _, Area in ipairs(AreaBase:GetFieldAreaList()) do
        if UE.IsValid(Area) then Area:OnPlayerLeave(PlayerKey, Pawn, Pawn.CapsuleComponent) end
    end

    local bLost = self:LoseHeldOriginalTreasure(PC)
    local Target = UE.IsValid(NightStart) and UGCActorComponentUtility.GetActorLocation(NightStart)
        or self:GetHomeLocation(PC, FallbackStart)
    if Target ~= nil then
        -- 返程绳逻辑关闭，保留旧代码。
        -- local Rope = Pawn.YXRopeClimbingComponent
        -- if UE.IsValid(Rope) then Rope:DetachForTrap() end
        Pawn:EndTrapHold()
        Pawn:EndShovelStagger()
        UGCPlayerControllerSystem.TeleportTo(PC, Target.X, Target.Y, Target.Z)
        local Trap = PC.YXTrapComponent
        if UE.IsValid(Trap) then Trap:OnSurfaceRestored(PlayerKey) end
    end
    if bLost then
        local GameState = UGCGameSystem.GetGameState()
        if UE.IsValid(GameState) and UE.IsValid(GameState.YX_RPCComponent) then
            GameState.YX_RPCComponent:SendToClientUnreliable(PC, "S2C_ShowTipsUI", "宝物已遗失在墓中")
        end
    end
    ugcprint("[DayNight] 夜晚送回 Key=" .. tostring(PlayerKey)
        .. " 丢宝=" .. tostring(bLost) .. " 传送=" .. tostring(Target ~= nil))
end

-- 只有野外偷来、还没进背包的原始宝物会被销毁；背包抱出的收回背包
function YX_DayNightComponent:LoseHeldOriginalTreasure(PC)
    local Component = PC.YXOriginalTreasureComponent
    if not UE.IsValid(Component) then return false end
    local OriginalTreasure = Component:FindMyHeldOriginalTreasure()
    if not UE.IsValid(OriginalTreasure) then return false end
    if OriginalTreasure.BagSlot then
        OriginalTreasure:ReturnToBag()
        return false
    end
    OriginalTreasure:ReleaseInPlace()
    UGCActorComponentUtility.DestroyActor(OriginalTreasure)
    return true
end

-- 场景缺少 BP_STPlayerStart 时沿用原有落点顺序。
function YX_DayNightComponent:GetHomeLocation(PC, FallbackStart)
    local TerritoryComponent = PC.YXTerritoryComponent
    local Territory = UE.IsValid(TerritoryComponent) and TerritoryComponent:GetMyTerritory() or nil
    if UE.IsValid(Territory) and UE.IsValid(Territory.Box) then
        local Center = UGCMathUtility.BreakTransform(UGCActorComponentUtility.GetSceneComponentWorldTransform(Territory.Box))
        if Center ~= nil then return Center end
    end

    if UE.IsValid(FallbackStart) then
        return UGCActorComponentUtility.GetActorLocation(FallbackStart)
    end

    for _, Area in ipairs(AreaBase:GetLobbyAreaList()) do
        if UE.IsValid(Area.Box) then
            local Center = UGCMathUtility.BreakTransform(UGCActorComponentUtility.GetSceneComponentWorldTransform(Area.Box))
            if Center ~= nil then
                ugcprint("[DayNight] 关卡里没有 PlayerStart，改传大厅中心")
                return Center
            end
        end
    end
    return nil
end

-- ⭐ 天空（服务端） ⭐
-- 服务端只负责加载序列；对齐必须由客户端本地 Seek，服务端调用无效
function YX_DayNightComponent:ApplyWeather(PC)
    self.LoadedWeatherPCs = self.LoadedWeatherPCs or {}
    local PlayerKey = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    local Sequence = YX_Res.Get("Weather", "DayNight")
    if not UGCObjectUtility.IsObjectValid(Sequence) then return end
    if self.LoadedWeatherPCs[PlayerKey] then return end
    UGCWeatherSystem.LoadWeatherSequence(PC, Sequence, 0)
    self.LoadedWeatherPCs[PlayerKey] = true
end

-- GMP 回调首参会被丢弃，真正的参数从第二个开始
function YX_DayNightComponent:OnPlayerEntered(_, PlayerKey)
    if not UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(PlayerKey)
    if not UE.IsValid(PC) then return end
    self:EnsureStarted()
    self:ApplyWeather(PC)
    self:SendPhaseTo(PC)
end

function YX_DayNightComponent:SendPhaseTo(PC)
    local GameState = UGCGameSystem.GetGameState()
    if UE.IsValid(GameState) and UE.IsValid(GameState.YX_RPCComponent) then
        GameState.YX_RPCComponent:SendToClient(PC, "S2C_DayNightChanged", self.Phase, self.PhaseEndTime, self.bInitialDay)
    end
end

-- C2S 转调入口（由 YX_RPCComponent 调用）
function YX_DayNightComponent:OnRequestPhase(PC)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(PC) then return end
    self:EnsureStarted()
    self:ApplyWeather(PC)
    self:SendPhaseTo(PC)
end

-- ⭐ 区域刷新（服务端） ⭐
function YX_DayNightComponent:HandleDayReset()
    for _, Area in ipairs(AreaBase:GetAreaList()) do
        if UE.IsValid(Area) then Area:OnDayReset() end
    end
end

-- ⭐ 客户端 ⭐
-- 每秒把序列对齐到阶段时间：服务端 Seek 无效，只有本地调用才生效
function YX_DayNightComponent:SyncWeather()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    local Sequence = YX_Res.Get("Weather", "DayNight")
    if not UGCObjectUtility.IsObjectValid(Sequence) then return end
    -- 序列由服务端加载，客户端尚未收到时不重复加载，等下一次同步
    if not UGCObjectUtility.IsObjectValid(UGCWeatherSystem.GetCurrentWeatherSequence(PC)) then return end
    local Time = self:GetSequenceTime()
    -- 公开包装只传三个参数，底层第四个 bReplicate 取不到默认值会报错；显式传 false 走本地校时
    if UAEClosure_PlayerStaticFunction ~= nil then
        UAEClosure_PlayerStaticFunction.SeekWeatherSequence(PC, Sequence, Time, false)
    else
        UGCWeatherSystem.SeekWeatherSequence(PC, Sequence, Time)
    end
end

function YX_DayNightComponent:OnClientTick()
    if UGCGameSystem.IsServer() then return end
    self:SyncWeather()
end

-- S2C 转调入口（由 YX_RPCComponent 调用）
function YX_DayNightComponent:OnPhaseBroadcast(Phase, PhaseEndTime, bInitialDay)
    if UGCGameSystem.IsServer() then return end
    self.Phase = Phase
    self.PhaseEndTime = PhaseEndTime
    self.bInitialDay = bInitialDay
    self:NotifyPhaseChanged(self.Phase, self:GetRemainSeconds())
    self:SyncWeather()
end

-- ⭐ 对外 ⭐
function YX_DayNightComponent:GetPhase()
    return self.Phase or "Day"
end

function YX_DayNightComponent:GetRemainSeconds()
    local Duration = PhaseDuration(self.Phase)
    if not self.PhaseEndTime then return Duration end
    local Now = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    return math.max(0, math.min(Duration, self.PhaseEndTime - Now))
end

function YX_DayNightComponent:IsDay()
    return self:GetPhase() == "Day"
end

return YX_DayNightComponent
