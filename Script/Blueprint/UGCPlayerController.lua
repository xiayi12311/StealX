---@class UGCPlayerController_C:BP_UGCPlayerController_C
---@field YXWidgetMangerComponent YXWidgetMangerComponent_C
---@field YXTerritoryComponent YXTerritoryComponent_C
---@field YXEggComponent YXEggComponent_C
---@field YXFloatTextComponent YXFloatTextComponent_C
---@field YXRunningMachineComponent YXRunningMachineComponent_C
--Edit Below--
local UGCPlayerController = {}
local Delegate = require("common.Delegate")
local Rope = UGCGameSystem.UGCRequire("Script.Common.SdfRope")
local RopeGuardianArrow = UGCGameSystem.UGCRequire("Script.UI.RopeGuardianArrow")
local arrivalCheckInterval = 0.1
local ropeRiseSpeed = 300
local ropeRiseMargin = 2
local DeadTag = nil

-- 离开跑步机委托
UGCPlayerController.LeaveRunningMachineDelegate = Delegate.New()

function UGCPlayerController:ReceiveBeginPlay()
    UGCPlayerController.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        self.SdfGuardianArrowState = 0
        -- 背包 V2 组件由 GamePart 在玩家进场时动态创建，早于它发物品必然取不到组件
        ugcprint("[YXBackpack] 注册背包 GamePart 就绪监听")
        UGCGenericMessageSystem.ListenGlobalMessage(self, UGCGenericMessageSystem.Messages.UGC.GamePart.GamePartLoadedForPlayer, self,
            function(...) self:OnBackpackGamePartLoaded(...) end)
    else
        RopeGuardianArrow.Apply(self, self.SdfGuardianArrowState)
        local arrowChanged = Delegate.New()
        arrowChanged:Add(RopeGuardianArrow.Apply, self)
        self.GuardianArrowChanged = arrowChanged
    end
    UGCTimerUtility.CreateLuaTimer(3,
        function ()
        if UGCGameSystem.IsEnableGM(self) then
            -- 注册GM指令
            self:RegisterDefaultGMCommands()
        end
    end, false)
end

function UGCPlayerController:ReceiveTick(DeltaTime)
    UGCPlayerController.SuperClass.ReceiveTick(self, DeltaTime)
end

function UGCPlayerController:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        UGCGenericMessageSystem.UnListenMessage(self, UGCGenericMessageSystem.Messages.UGC.GamePart.GamePartLoadedForPlayer)
    end
    self:ClearSdfRopeArrival()
    self:ClearSdfRopeRise()
    if not UGCGameSystem.IsServer() then
        if self.GuardianArrowChanged then self.GuardianArrowChanged:Remove(RopeGuardianArrow.Apply, self) end
        self.GuardianArrowChanged = nil
        RopeGuardianArrow.Clear(self)
    end
    self.GuardianArrowPawn = nil
    UGCPlayerController.SuperClass.ReceiveEndPlay(self)
end

function UGCPlayerController:GetReplicatedProperties()
    return "SdfGuardianArrowState"
end

function UGCPlayerController:OnRep_SdfGuardianArrowState()
    if UGCGameSystem.IsServer() then return end
    if self.GuardianArrowChanged then self.GuardianArrowChanged:Broadcast(self.SdfGuardianArrowState) end
end

-- 服务端记录一次有效的下落入场，序号区分同一玩家的多次入洞。
function UGCPlayerController:BeginSdfGuardianArrow(pawn)
    if not UGCGameSystem.IsServer() then return end
    self.GuardianArrowPawn = pawn
    self.GuardianArrowSerial = (self.GuardianArrowSerial or 0) + 1
    self.SdfGuardianArrowState = self.GuardianArrowSerial * 2
end

-- 拾取成功后只推进当前入洞提示一次。
function UGCPlayerController:AdvanceSdfGuardianArrow()
    if not UGCGameSystem.IsServer() then return end
    local state, pawn = self.SdfGuardianArrowState, self.GuardianArrowPawn
    if not state or state < 2 or state % 2 ~= 0 or not UE.IsValid(pawn)
        or pawn ~= UGCGameSystem.GetPlayerPawnByPlayerController(self) then return end
    self.SdfGuardianArrowState = state + 1
end

function UGCPlayerController:GetAvailableServerRPCs()
    return "GM_Function", "RPC_SdfRopeHold", "RPC_RequestSdfHistory"
end

-- C2S 客户端只请求缺失的权威历史，服务端校验地形并限制每玩家的补齐速率。
function UGCPlayerController:RPC_RequestSdfHistory(terrain, first, offset)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(terrain) or not terrain.GetSdfHistoryPage then return end
    local now = UGCGameSystem.GetTimeSeconds(self)
    if now < (self.SdfHistoryResponseAt or 0) then return end
    self.SdfHistoryResponseAt = now + 0.1
    local packet = terrain:GetSdfHistoryPage(first, offset)
    if packet then UnrealNetwork.CallUnrealRPC(self,self,"RPC_ReceiveSdfHistoryPage",terrain,packet) end
end

-- S2C 只把收到的页缓存到指定地形。地形在自己的更新循环内按序回放。
function UGCPlayerController:RPC_ReceiveSdfHistoryPage(terrain, packet)
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(terrain) and terrain.ReceiveSdfHistoryPage then terrain:ReceiveSdfHistoryPage(packet) end
end

-- 仅供返程交互使用，记录开始、结束或失败的原因。
function UGCPlayerController:ReportSdfRopeHold(serial,result)
    if not UGCGameSystem.IsServer() then return end
    print(string.format("[SdfRopeHold] serial=%s result=%s",tostring(serial),result))
end

-- 仅供返程交互使用，按 serial 取当前有效的绳。
function UGCPlayerController:GetSdfRopeActor(serial)
    local game = UGCGameSystem.GetGameState()
    local ropes = UE.IsValid(game) and game.SdfActiveRopes
    local actor = ropes and ropes[serial]
    if UE.IsValid(actor) and actor.SdfRopeInfo and actor.SdfRopeInfo.serial == serial then return actor end
end

-- C2S：校验绳子与距离后开始返程，arrived / release 为上升阶段上报。
function UGCPlayerController:RPC_SdfRopeHold(action,serial,attempt)
    if not UGCGameSystem.IsServer() then return end
    if type(serial) ~= "number" or serial ~= serial then return end
    local arrival = self.SdfRopeArrival
    if action == "arrived" then
        if arrival and arrival.serial == serial and arrival.attempt == attempt then
            self:CompleteSdfRopeArrival(arrival,"client_arrived")
        end
        return
    end
    if action == "release" then
        if arrival and arrival.serial == serial then
            self:AbortSdfRopeArrival(arrival,"released")
        end
        return
    end
    if arrival or action ~= "begin" then return end
    local actor = self:GetSdfRopeActor(serial)
    if not actor then
        self:ReportSdfRopeHold(serial,"rope_unavailable")
        return
    end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not Rope.DistanceIfReachable(actor,pawn) then
        self:ReportSdfRopeHold(serial,"out_of_range")
        return
    end
    local landing, reason = Rope.FindLanding(actor,pawn)
    if not landing then
        self:ReportSdfRopeHold(serial,reason)
        local widgetManager = self.YXWidgetMangerComponent
        if UE.IsValid(widgetManager) then
            local message = reason == "collision_pending" and "地形正在更新，请稍后再试"
                or "返程范围内没有安全落点"
            widgetManager:ShowTipsUI_Server(message)
        end
        return
    end
    self:ReportSdfRopeHold(serial,"begin")
    self:BeginSdfRopeArrival(serial,pawn,landing)
end

-- 仅供返程交互使用，客户端和专服分别释放本端的到达检查。
function UGCPlayerController:ClearSdfRopeArrival()
    if self.SdfRopeArrivalTimer then UGCGameSystem.ClearTimer(self,self.SdfRopeArrivalTimer) end
    self.SdfRopeArrival, self.SdfRopeArrivalTimer, self.SdfRopeArrivalDelegate = nil,nil,nil
end

-- 仅供返程交互使用。安排客户端竖直上升，到位后再传送到落点。
function UGCPlayerController:BeginSdfRopeArrival(serial,pawn,landing)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    self.SdfRopeAttempt = (self.SdfRopeAttempt or 0)+1
    local startZ = pawn:K2_GetActorLocation().Z
    local riseSeconds = math.max(0,landing.Z-startZ)/ropeRiseSpeed
    local arrival = {serial=serial,attempt=self.SdfRopeAttempt,
        pawn=pawn,landing=landing,deadline=game:GetServerWorldTimeSeconds()+riseSeconds+ropeRiseMargin}
    self.SdfRopeArrival = arrival
    self.SdfRopeArrivalTimer, self.SdfRopeArrivalDelegate = UGCGameSystem.SetTimer(self,function()
        self:UpdateSdfRopeArrival(arrival)
    end,arrivalCheckInterval,true)
    if not self.SdfRopeArrivalTimer then
        self:AbortSdfRopeArrival(arrival,"arrival_timer_unavailable")
        return
    end

    local movement = pawn.STCharacterMovement
    if UE.IsValid(movement) then movement:StopMovementImmediately() end
    self:ReportSdfRopeHold(arrival.serial,"awaiting_rise")
    -- 双端各自驱动上升，位置同步交给引擎。
    self:BeginSdfRopeRise(arrival.serial,arrival.attempt,landing.Z)
    if not self:IsLocalController() then
        UnrealNetwork.CallUnrealRPC(self,self,"S2C_BeginSdfRopeRise",arrival.serial,
            arrival.attempt,landing.Z)
    end
end

-- 仅供返程交互使用，检查打断与超时兜底。
function UGCPlayerController:UpdateSdfRopeArrival(arrival)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    local game = UGCGameSystem.GetGameState()
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if pawn ~= arrival.pawn or not self:GetSdfRopeActor(arrival.serial) or self:IsSdfRopePawnDead(pawn) then
        self:AbortSdfRopeArrival(arrival,"interrupted")
        return
    end
    if game:GetServerWorldTimeSeconds() < arrival.deadline then return end
    self:CompleteSdfRopeArrival(arrival,"rise_timeout")
end

-- 仅供返程交互使用，被打断时中止上升并恢复输入。
function UGCPlayerController:AbortSdfRopeArrival(arrival,reason)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    self:ClearSdfRopeArrival()
    self:NotifySdfRopeRiseEnd()
    self:ReportSdfRopeHold(arrival.serial,reason)
end

-- 仅供返程交互使用，到位或超时后传送并恢复输入；绳索保留到区域刷新。
function UGCPlayerController:CompleteSdfRopeArrival(arrival,reason)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    self:ClearSdfRopeArrival()
    local actor = self:GetSdfRopeActor(arrival.serial)
    local landing = arrival.landing
    UGCPlayerControllerSystem.TeleportTo(self,landing.X,landing.Y,landing.Z)
    self:NotifySdfRopeRiseEnd()
    local sound = UE.IsValid(actor) and actor.ReturnSound
    local soundPath = UE.IsValid(sound) and UGCObjectUtility.GetObjectPathName(sound)
    self:ReportSdfRopeHold(arrival.serial,reason)
    self.SdfGuardianArrowState, self.GuardianArrowPawn = 0, nil
    if soundPath then UnrealNetwork.CallUnrealRPC(self,self,"RPC_PlaySdfRopeReturnSound",soundPath) end
end

-- 仅供返程交互使用，通知本端结束上升并恢复移动输入。
function UGCPlayerController:NotifySdfRopeRiseEnd()
    if not UGCGameSystem.IsServer() then return end
    self:ClearSdfRopeRise()
    if not self:IsLocalController() then
        UnrealNetwork.CallUnrealRPC(self,self,"S2C_EndSdfRopeRise")
    end
end

-- 仅供返程交互使用，按项目现有写法用 PawnState.Dead 标签判断死亡。
function UGCPlayerController:IsSdfRopePawnDead(pawn)
    if not UE.IsValid(pawn) then return true end
    if DeadTag == nil then DeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead") end
    if DeadTag == nil or not UGCGameplayTagSystem.IsValidTag(DeadTag) then return false end
    return UGCPersistEffectSystem.HasDynamicState(pawn,DeadTag)
end

-- S2C：开始返程上升，由客户端锁定移动并驱动竖直位移。
function UGCPlayerController:S2C_BeginSdfRopeRise(serial,attempt,targetZ)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() then return end
    self:BeginSdfRopeRise(serial,attempt,targetZ)
end

-- S2C：结束返程上升，恢复移动输入。
function UGCPlayerController:S2C_EndSdfRopeRise()
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() then return end
    self:ClearSdfRopeRise()
end

-- 仅供返程交互使用，进入上升状态并锁定移动输入（双端各自驱动）。
function UGCPlayerController:BeginSdfRopeRise(serial,attempt,targetZ)
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not UE.IsValid(pawn) then return end
    local movement = pawn.STCharacterMovement
    if UE.IsValid(movement) then movement:StopMovementImmediately() end
    self.SdfRopeRise = {serial=serial,attempt=attempt,targetZ=targetZ,
        startZ=pawn:K2_GetActorLocation().Z,started=KismetSystemLibrary.GetGameTimeInSeconds(self)}
    if not self.bSdfRopeRiseLocked then
        self.bSdfRopeRiseLocked = true
        self:SetIgnoreMoveInput(true)
    end
end

-- 仅供返程交互使用，释放上升状态并恢复移动输入。
function UGCPlayerController:ClearSdfRopeRise()
    if not self.bSdfRopeRiseLocked then return end
    self.bSdfRopeRiseLocked, self.SdfRopeRise = false, nil
    self:ResetIgnoreMoveInput()
end

-- 仅供返程交互使用，由 Pawn 的 Tick 驱动，按固定速度把玩家竖直抬到目标高度。
function UGCPlayerController:UpdateSdfRopeRise()
    local rise = self.SdfRopeRise
    if not rise then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not UE.IsValid(pawn) then
        self:ClearSdfRopeRise()
        return
    end
    local elapsed = KismetSystemLibrary.GetGameTimeInSeconds(self)-rise.started
    local location = pawn:K2_GetActorLocation()
    local z = math.min(rise.startZ+ropeRiseSpeed*elapsed,rise.targetZ)
    pawn:K2_SetActorLocation(Vector.New(location.X,location.Y,z),false,nil,false)
    if z < rise.targetZ then return end
    self.SdfRopeRise = nil
    if UGCGameSystem.IsServer() then
        local arrival = self.SdfRopeArrival
        if arrival then self:CompleteSdfRopeArrival(arrival,"server_arrived") end
    else
        UnrealNetwork.CallUnrealRPC(self,self,"RPC_SdfRopeHold","arrived",rise.serial,rise.attempt)
    end
end

-- 仅供返程交互使用，客户端松手：停止上升、恢复输入并通知服务端中止。
function UGCPlayerController:ReleaseSdfRopeRise()
    local rise = self.SdfRopeRise
    if not rise then return end
    self:ClearSdfRopeRise()
    UnrealNetwork.CallUnrealRPC(self,self,"RPC_SdfRopeHold","release",rise.serial)
end

-- S2C：仅在完成传送的客户端播放音效。
function UGCPlayerController:RPC_PlaySdfRopeReturnSound(soundPath)
    if UGCGameSystem.IsServer() then return end
    local sound = UE.LoadObject(soundPath)
    if UE.IsValid(sound) then UGCSoundManagerSystem.PlaySound2D(sound) end
end

function UGCPlayerController:OnLeaveRunningMachine()
    self.LeaveRunningMachineDelegate:Broadcast()
end

-- ==================== 背包 V2 初始物品 ====================
-- 背包组件由 GamePart 在玩家进场时动态创建，早于它发物品必然取不到组件
function UGCPlayerController:OnBackpackGamePartLoaded(_, GamePartName, PlayerController)
    ugcprint("[YXBackpack] GamePart 就绪 GamePartName=" .. tostring(GamePartName) .. " PC=" .. tostring(PlayerController))
    if GamePartName ~= "BackpackV2" then return end
    if PlayerController == nil then return end
    if UGCGameSystem.GetPlayerKeyByPlayerController(self) ~= UGCGameSystem.GetPlayerKeyByPlayerController(PlayerController) then return end
    -- GamePart 就绪早于物品存档恢复完成，存档就绪后再发
    if UGCBackpackSystemV2.CheckInitPersistCompleted(self) then
        self:AddStarterBackpackItem()
        return
    end
    ugcprint("[YXBackpack] 物品存档未就绪，等待就绪后发放")
    UGCAsyncUtility.AsyncIfThen(
        function() return UGCBackpackSystemV2.CheckInitPersistCompleted(self) end,
        function() self:AddStarterBackpackItem() end,
        { Watched = self, Interval = 0.1, Timeout = 10 })
end

function UGCPlayerController:AddStarterBackpackItem()
    if self.bStarterItemGranted then return end
    self.bStarterItemGranted = true
    local Added = UGCBackpackSystemV2.AddItemV2(self, 8310001, 1)
    ugcprint("[YXBackpack] 初始物品发放结果=" .. tostring(Added))
end

-- ⭐ 蛋相关 GM 测试工具（仅服务端执行）⭐
-- 类路径与 YXEggComponent / BP_SpawnEggArea_Base 内的配置保持一致
UGCPlayerController.EggAreaClassPath = 'Asset/Blueprint/YXBlueprint/Egg/BP_SpawnEggArea_Base.BP_SpawnEggArea_Base_C'
UGCPlayerController.EggClassPath = 'Asset/Blueprint/YXBlueprint/Egg/BP_Egg_Base.BP_Egg_Base_C'
UGCPlayerController.EggTablePath = 'Asset/Data/Table/YX_EggTable.YX_EggTable'

-- 按类路径取场景内全部 Actor（类加载失败返回 nil）
local function GetAllActorsByClassPath(ClassPath)
    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(ClassPath))
    if Class == nil then
        ugcprint("[GM] 加载类失败: " .. ClassPath)
        return nil
    end

    return UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), Class)
end

-- GM：让所有蛋点位重新按 AreaID 生成一次蛋；AreaID 为空表示全部点位
-- 点位自身是刷新语义：生成新的同时清掉上一轮还留在点位上的蛋，重复执行不会叠加
function UGCPlayerController:GM_SpawnEggAreas(AreaID)
    if not UGCGameSystem.IsServer() then return end

    local Areas = GetAllActorsByClassPath(self.EggAreaClassPath)
    if Areas == nil then return end

    local FilterAreaID = tonumber(AreaID)
    local Count = 0
    for _, Area in ipairs(Areas) do
        if UGCObjectUtility.IsObjectValid(Area) then
            if FilterAreaID == nil or (tonumber(Area.AreaID) or 0) == FilterAreaID then
                if Area:SpawnEggByAreaID() ~= nil then
                    Count = Count + 1
                end
            end
        end
    end

    ugcprint("[GM] 蛋点位生成完成，共生成 " .. Count .. " 个蛋（AreaID=" .. tostring(FilterAreaID or "全部") .. "）")
end

-- GM：销毁场景内所有蛋（清场测试用）
function UGCPlayerController:GM_ClearEggs()
    if not UGCGameSystem.IsServer() then return end

    local Eggs = GetAllActorsByClassPath(self.EggClassPath)
    if Eggs == nil then return end

    local Count = 0
    for _, Egg in ipairs(Eggs) do
        if UGCObjectUtility.IsObjectValid(Egg) then
            UGCActorComponentUtility.DestroyActor(Egg)   -- EndPlay 里会自己清掉孵化计时器
            Count = Count + 1
        end
    end

    ugcprint("[GM] 已销毁蛋数量=" .. Count)
end

-- GM：打印蛋表全部行（排查点位 AreaID / 权重是否配置到位）
function UGCPlayerController:GM_DumpEggTable()
    if not UGCGameSystem.IsServer() then return end

    local TableData = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(self.EggTablePath))
    if TableData == nil then
        ugcprint("[GM] 加载蛋表失败: " .. self.EggTablePath)
        return
    end

    local RowCount = 0
    for RowName, Row in pairs(TableData) do
        RowCount = RowCount + 1
        ugcprint(string.format("[GM][蛋表] 行=%s AreaID=%s TypeID=%s DropWeight=%s Rarity=%s Weight=%s Name=%s PetClass=%s",
            tostring(RowName),
            tostring(Row.AreaID),
            tostring(Row.TypeID or Row.ID),
            tostring(Row.DropWeight),
            tostring(Row.Rarity),
            tostring(Row.Weight),
            tostring(Row.Name),
            tostring(Row.PetClass)))
    end

    ugcprint("[GM] 蛋表行数=" .. RowCount)
end

-- GM：销毁绳索；带 AreaID 只清该区域盒内的绳，不带参数清全部
function UGCPlayerController:GM_ClearRopes(AreaID)
    if not UGCGameSystem.IsServer() then return end

    local FilterAreaID = tonumber(AreaID)
    local Count = 0
    if FilterAreaID == nil then
        Count = Rope.DestroyAll()
    else
        local AreaBase = require("Script.Blueprint.YXBlueprint.Area.BP_Area_Base")
        for _, Area in ipairs(AreaBase.GetAreaList()) do
            if (tonumber(Area:GetAreaID()) or 0) == FilterAreaID then
                Count = Count + Rope.DestroyInArea(Area)
            end
        end
    end

    ugcprint("[GM] 已销毁绳索数量=" .. Count .. "（AreaID=" .. tostring(FilterAreaID or "全部") .. "）")
end

-- GM：直接把当前 Pawn 的 STCharacterMovement.MaxAcceleration 设成 Value（绝对值）
-- 属于临时覆盖：速度倍率一旦变化（跑步机每步、属性被改），Pawn 会按 8192 × 倍率 重新写回
-- 双端都可调用：客户端调用时先在本机应用（GM 的目标就是自己的 Pawn），再按需转服务端
function UGCPlayerController:GM_SetMaxAcceleration(Value)
    local Target = tonumber(Value)
    if Target == nil or Target < 0 then
        ugcprint("[GM] 无效的最大加速度: " .. tostring(Value) .. "（用法: GM_SetMaxAcceleration <加速度绝对值>）")
        return false
    end

    local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if PlayerPawn == nil or not UGCObjectUtility.IsObjectValid(PlayerPawn) then
        ugcprint("[GM] 设置最大加速度失败：取不到玩家 Pawn")
        return false
    end

    local Movement = PlayerPawn.STCharacterMovement
    if Movement == nil then
        ugcprint("[GM] 设置最大加速度失败：Pawn 上没有 STCharacterMovement")
        return false
    end

    Movement.MaxAcceleration = Target
    ugcprint("[GM] MaxAcceleration = " .. tostring(Movement.MaxAcceleration))
    return true
end

-- GM：按 key 写存档，Value 只收 number / string
function UGCPlayerController:GM_SetArchiveKey(Key, Value)
    if not UGCGameSystem.IsServer() then return end

    if type(Key) ~= "string" or Key == "" or (type(Value) ~= "number" and type(Value) ~= "string") then
        ugcprint("[YXArchive] GM 存 key 参数非法（用法: SetArchiveKey <Key> <number 或 字符串>）")
        return
    end

    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerController(self)
    if PlayerState == nil or PlayerState.SaveDataByKey == nil then
        ugcprint("[YXArchive] GM 存 key 失败：取不到 PlayerState")
        return
    end

    local bSuccess = PlayerState:SaveDataByKey(Key, Value)
    ugcprint("[YXArchive] GM 存 key " .. Key .. " = " .. tostring(Value) .. " 结果 " .. tostring(bSuccess))
end

-- GM：按 key 删存档；平台没有按 key 删除的接口，只能整表读出、置 nil 后写回
function UGCPlayerController:GM_DelArchiveKey(Key)
    if not UGCGameSystem.IsServer() then return end

    if type(Key) ~= "string" or Key == "" then
        ugcprint("[YXArchive] GM 删 key 参数非法（用法: DelArchiveKey <Key>）")
        return
    end

    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerController(self)
    if PlayerState == nil or PlayerState.SaveArchiveTable == nil or PlayerState.GetArchiveUID == nil then
        ugcprint("[YXArchive] GM 删 key 失败：取不到 PlayerState")
        return
    end

    local UID = PlayerState:GetArchiveUID()
    if UID == nil then
        ugcprint("[YXArchive] GM 删 key 失败：UID 未就绪")
        return
    end

    local Data = UGCPlayerStateSystem.GetPlayerArchiveData(UID)
    if type(Data) ~= "table" then
        ugcprint("[YXArchive] GM 删 key 失败：档案未就绪")
        return
    end
    if Data[Key] == nil then
        ugcprint("[YXArchive] GM 删 key：存档里没有 " .. Key)
        return
    end

    Data[Key] = nil
    local bSuccess = PlayerState:SaveArchiveTable(Data)
    ugcprint("[YXArchive] GM 删 key " .. Key .. " 结果 " .. tostring(bSuccess))
end

local GMCommandTable = {}
-- 已注册 GM 命令的原始名称（用于 GM 面板注册时补发提示）
local GMCommandNameList = {}
function UGCPlayerController:GM_Function(InFunctionName,InData)
    ugcprint("UGCPlayerController:GM_Function " .. InFunctionName .. " " ..tostring(InData))
    -- 将命令名转换为小写
    local lowerCommand = string.lower(InFunctionName)
    
    -- 查找命令表中对应的处理函数
    local commandFunc = GMCommandTable[lowerCommand]
    if commandFunc then
        -- 调用对应的处理函数
        commandFunc(self, InData)
    else
        -- 如果找不到对应的命令，输出错误信息
        ugcprint("UGCPlayerController:GM_Function Unknown command: "..InFunctionName)
    end
end

--解释器
function UGCPlayerController:ParseCommand(InString)
    local parts = {}
    for part in string.gmatch(InString, "%S+") do
        table.insert(parts, part)
    end
    
    local command = ""
    local param = {}
    
    if #parts > 0 then
        -- 第一个部分作为命令，转换为小写
        command = string.lower(parts[1])
        
        -- 剩余部分作为参数，用逗号连接
        if #parts > 1 then
            for i = 2, #parts do
                -- 自动类型转换函数
                local function autoConvertType(value)
                    -- 检查是否为数字
                    if tonumber(value) then
                        return tonumber(value)
                    -- 检查是否为布尔值 true
                    elseif value:lower() == "true" then
                        return true
                    -- 检查是否为布尔值 false
                    elseif value:lower() == "false" then
                        return false
                    -- 检查是否为nil
                    elseif value:lower() == "nil" then
                        return nil
                    -- 默认返回字符串
                    else
                        return value
                    end
                end
                
                -- 对每个参数进行自动类型转换
                local convertedValue = autoConvertType(parts[i])
                table.insert(param, convertedValue)
            end
        end
    end
    
    self:GM_Function(command,param)
end

-- 客户端注册 GM 面板：补发已注册的命令名，供输入提示
function UGCPlayerController:RegisterGMUI(GMUI)
    if UGCGameSystem.IsServer() then return end -- 仅客户端
    if GMUI == nil then return end
    self.GMUI = GMUI
    for _, CommandName in ipairs(GMCommandNameList) do
        GMUI:AddGMFunctionName(CommandName)
    end
end

-- 增强版注册函数：支持自定义命令名
function UGCPlayerController:RegisterGMCommandEx(CommandName, Function)
    if type(CommandName) == "function" then
        local functionName = ""
        local funcInfo = debug.getinfo(CommandName, "n")
        if funcInfo and funcInfo.name then
            functionName = funcInfo.name
        else
            local callerInfo = debug.getinfo(2, "n")
            if callerInfo and callerInfo.name then
                functionName = callerInfo.name
            else
                functionName = "UnknownFunction"
            end
        end        
        -- 将函数名转换为小写
        local lowerFunctionName = string.lower(functionName)        
        -- 存储到GM命令表
        GMCommandTable[lowerFunctionName] = CommandName        
        ugcprint("UGCPlayerController:RegisterGMCommand - 函数 "..functionName.." 已注册为GM命令: "..lowerFunctionName)
        return
    end
    
    -- 将命令名转换为小写
    local lowerCommandName = string.lower(CommandName)
    
    -- 存储到GM命令表
    GMCommandTable[lowerCommandName] = Function
    table.insert(GMCommandNameList, CommandName)

    if not self:HasAuthority() then
        if self.GMUI ~= nil and self.GMUI.AddGMFunctionName ~= nil then
            self.GMUI:AddGMFunctionName(CommandName)
        end
    end
    ugcprint("UGCPlayerController:RegisterGMCommandEx - 命令 "..CommandName.." 已注册为GM命令: "..lowerCommandName)
end


-- 示例：注册现有的GM函数
function UGCPlayerController:RegisterDefaultGMCommands()
    local function ShowFunction(InData)        
        local t1 = nil
        local t2 = nil
        if InData[1] == "GameMode" then
            t1 = UGCGameSystem.GetGameMode()
        elseif InData[1] == "GameState" then
            t1 = UGCGameSystem.GetGameState()
        elseif InData[1] == "PlayerController" then
            t1 = self
        elseif InData[1] == "PlayerState" then
            t1 = UGCGameSystem.GetPlayerStateByPlayerController(self)
        elseif InData[1] == "PlayerPawn" then
            t1 = UGCGameSystem.GetPlayerPawnByPlayerController(self)
        end

        t2 = t1[InData[2]]
        return UGCLog.Print(t2)
    end
    -- 注册GM_Function中定义的所有命令处理逻辑
    local defaultCommands = {
        ["SetGameAttributeValue"] = function(self, InData)
            if self:HasAuthority() then
                local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
                UGCAttributeSystem.SetGameAttributeValue(PlayerPawn, InData[1], InData[2])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SetGameAttributeValue",InData)
            end
        end,
        ["AddGameAttributeValue"] = function(self, InData)
            if self:HasAuthority() then
                local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
                UGCAttributeSystem.AddGameAttributeValue(PlayerPawn, InData[1], InData[2])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "AddGameAttributeValue", InData)
            end
        end,
        ["PickEgg"] = function(self, InData)
            if self:HasAuthority() then
                self.YXEggComponent:TryPickEgg()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "PickEgg", InData)
            end
        end,
        ["DropEgg"] = function(self, InData)
            if self:HasAuthority() then
                self.YXEggComponent:TryDropEgg()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DropEgg", InData)
            end
        end,
        ["IncubateEgg"] = function(self, InData)
            if self:HasAuthority() then
                self.YXEggComponent:TryIncubateEgg()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "IncubateEgg", InData)
            end
        end,
        -- 蛋点位生成测试：SpawnEggArea [AreaID]，不带参数刷全部点位
        ["SpawnEggArea"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_SpawnEggAreas(InData and InData[1])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SpawnEggArea", InData)
            end
        end,
        -- 蛋清场测试：销毁场景内所有蛋
        ["ClearEggs"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_ClearEggs()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "ClearEggs", InData)
            end
        end,
        -- 蛋表内容打印（排查配置用）
        ["DumpEggTable"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_DumpEggTable()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DumpEggTable", InData)
            end
        end,
        -- 绳索清场测试：ClearRopes [AreaID]，不带参数清全部
        ["ClearRopes"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_ClearRopes(InData and InData[1])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "ClearRopes", InData)
            end
        end,
        -- 纯客户端表现：服务端不处理
        ["ShowTips"] = function(self, InData)
            if self:HasAuthority() then
                return
            end
            local Text = "GM Tips 测试"
            if InData ~= nil and #InData > 0 then
                local Parts = {}
                for i = 1, #InData do
                    Parts[i] = tostring(InData[i])
                end
                Text = table.concat(Parts, " ")
            end
            if self.YXWidgetMangerComponent ~= nil then
                self.YXWidgetMangerComponent:ShowTipsUI(Text)
            else
                ugcprint("[UGCPlayerController:GM ShowTips] YXWidgetMangerComponent 不存在")
            end
        end,
        -- 最大加速度：GM_SetMaxAcceleration <绝对值>，直接写 STCharacterMovement.MaxAcceleration
        -- 参数非法时本机已拒绝，不再往服务端转发
        ["SetMaxAcceleration"] = function(self, InData)
            if self:GM_SetMaxAcceleration(InData and InData[1]) and not self:HasAuthority() then
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SetMaxAcceleration", InData)
            end
        end,
        -- 跑步机自测：直接走服务端开始逻辑（绕过 2D UI 按钮），仍会做范围/归属/存活校验
        ["StartRunning"] = function(self, InData)
            if self:HasAuthority() then
                if self.YXRunningMachineComponent ~= nil then
                    self.YXRunningMachineComponent:TryStartRunning()
                end
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "StartRunning", InData)
            end
        end,
        -- 跑步机自测：停止跑步
        ["StopRunning"] = function(self, InData)
            if self:HasAuthority() then
                if self.YXRunningMachineComponent ~= nil then
                    self.YXRunningMachineComponent:StopRunning("gm_command")
                end
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "StopRunning", InData)
            end
        end,
        -- 存档测试：SetArchiveKey <Key> <number 或 字符串>
        ["SetArchiveKey"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_SetArchiveKey(InData and InData[1], InData and InData[2])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SetArchiveKey", InData)
            end
        end,
        -- 存档测试：DelArchiveKey <Key>，只删这一个 key
        ["DelArchiveKey"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_DelArchiveKey(InData and InData[1])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DelArchiveKey", InData)
            end
        end,
    }


    for commandName, func in pairs(defaultCommands) do
        self:RegisterGMCommandEx(commandName, func)
    end

end

return UGCPlayerController