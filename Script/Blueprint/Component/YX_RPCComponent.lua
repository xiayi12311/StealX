---@class YX_RPCComponent_C:ActorComponent
--Edit Below--
local YX_RPCComponent = {}

-- 调试打印开关
local bNetDebug = true

-- 动作压制的轮询间隔（秒）：服务端的状态禁用同步到客户端有延迟，
-- 锁移动期间本地再压一道，保证按下蹲/开火会被立刻打断
local ActionGuardInterval = 0.1

-- 跑步机「原地跑」表现（纯客户端）：玩家在跑步机上被锁了移动、实际速度是 0，
-- 动画蓝图只会播 Idle；这里把身体 Mesh 切到单节点循环播放奔跑序列，停止时切回动画蓝图
-- 候选路径按顺序尝试：优先冲刺（Sprint，动作幅度大、更接近真奔跑），失败退回普通跑（Run）
local RunAnimAssetPaths = {
    "/Game/Arts_Player/Characters/Animation/Shared_Anim/WeaponType_Anim/Unarmed/Stand/Unarmed_Stand_Sprint_F.Unarmed_Stand_Sprint_F",
    "/Game/Arts_Player/Characters/Animation/Shared_Anim/WeaponType_Anim/Unarmed/Stand/Unarmed_Stand_Run_F.Unarmed_Stand_Run_F",
}
-- 核心速度倍率属性（与 BPWidget_CurSpeed 用的是同一个）
local MoveSpeedAttrName = "UGCGeneralMoveSpeedScale"
-- 播放速率区间：倍率低于下限不放慢，高于上限不再加速（上限越高腿摆越快，过高会鬼畜）
local RunAnimRateMin = 1.0
local RunAnimRateMax = 4.0
-- 播放速率跟随倍率的刷新间隔（秒）：倍率每步都在涨，每步刷会一顿一顿
local RunAnimRefreshInterval = 5.0
-- 服务端「正在跑的玩家列表」快照的广播间隔（秒）：给中途加入或漏收即时广播的客户端补播
local RunningSnapshotInterval = 5.0

-- 奔跑动画资产缓存：nil 未加载 / false 已尝试且失败（失败不再重试，避免刷日志）
local RunAnimAsset = nil
-- 本端正在播原地跑的角色：Pawn -> { Timer = 速率刷新定时器 }
local RunAnimStates = {}

local function NetLog(Msg)
    if bNetDebug then
        ugcprint("[YXNet] " .. tostring(Msg))
    end
end

-- 可变参数打包 / 解包：... 只能整体放在参数列表末尾，要在末尾追加 Key 就必须先打包
local TableUnpack = table.unpack or unpack

local function PackArgs(...)
    return { n = select("#", ...), ... }
end

function YX_RPCComponent:ReceiveBeginPlay()
    YX_RPCComponent.SuperClass.ReceiveBeginPlay(self)
    NetLog("ReceiveBeginPlay IsServer=" .. tostring(UGCGameSystem.IsServer()))
    -- 服务端周期性广播「正在跑的玩家列表」：补播中途加入 / 漏收即时广播的客户端
    if UGCGameSystem.IsServer() then
        self.RunningSnapshotTimer = UGCTimerUtility.CreateLuaTimer(RunningSnapshotInterval, function()
            self:OnRunningSnapshotTick()
        end, true)
    end
end

--[[
function YX_RPCComponent:ReceiveTick(DeltaTime)
    YX_RPCComponent.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

function YX_RPCComponent:ReceiveEndPlay()
    self:StopActionGuard()
    self:StopAllRunningAnims()
    if self.RunningSnapshotTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.RunningSnapshotTimer)
        self.RunningSnapshotTimer = nil
    end
    YX_RPCComponent.SuperClass.ReceiveEndPlay(self)
end

-- 发送封装：调用方不直接碰 UnrealNetwork。组件挂在 GameState 上，S2C 与广播的 TargetObject 用 self，C2S 传本机 PC
-- C2S 可靠
function YX_RPCComponent:SendToServer(FuncName, ...)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local PC = UGCGameSystem.GetLocalPlayerController()
    if PC == nil then
        NetLog("SendToServer 取不到本机 PC: " .. tostring(FuncName))
        return
    end
    UnrealNetwork.CallUnrealRPC(PC, self, FuncName, ...)
end

-- C2S 不可靠（纯表现）
function YX_RPCComponent:SendToServerUnreliable(FuncName, ...)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local PC = UGCGameSystem.GetLocalPlayerController()
    if PC == nil then
        NetLog("SendToServerUnreliable 取不到本机 PC: " .. tostring(FuncName))
        return
    end
    UnrealNetwork.CallUnrealRPC_Unreliable(PC, self, FuncName, ...)
end

-- C2S 带发送者 Key：客户端发包时把本机 PlayerKey 追加到参数末尾
-- 组件挂在 GameState 上，服务端无法从 self 推断发送者，业务 C2S 一律走这里
-- 主机（Listen Server）既是服务端又是客户端：直接执行本地处理函数，保持迁移前 HasAuthority 分支的行为
function YX_RPCComponent:SendToServerWithKey(FuncName, ...)
    local Args = PackArgs(...)
    Args[Args.n + 1] = UGCGameSystem.GetLocalPlayerKey()
    Args.n = Args.n + 1

    if UGCGameSystem.IsServer() then
        local Handler = self[FuncName]
        if Handler == nil then
            NetLog("SendToServerWithKey 找不到本地处理函数: " .. tostring(FuncName))
            return
        end
        Handler(self, TableUnpack(Args, 1, Args.n))
        return
    end

    self:SendToServer(FuncName, TableUnpack(Args, 1, Args.n))
end

-- S2C 可靠单播：TargetPC 为接收方 PC
function YX_RPCComponent:SendToClient(TargetPC, FuncName, ...)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    if TargetPC == nil then
        NetLog("SendToClient TargetPC 为空: " .. tostring(FuncName))
        return
    end
    UnrealNetwork.CallUnrealRPC(TargetPC, self, FuncName, ...)
end

-- S2C 不可靠单播（纯表现）
function YX_RPCComponent:SendToClientUnreliable(TargetPC, FuncName, ...)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    if TargetPC == nil then
        NetLog("SendToClientUnreliable TargetPC 为空: " .. tostring(FuncName))
        return
    end
    UnrealNetwork.CallUnrealRPC_Unreliable(TargetPC, self, FuncName, ...)
end

-- 可靠广播：TargetObject 需所有客户端都有副本，本组件可直接传 self
function YX_RPCComponent:Multicast(TargetObject, FuncName, ...)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    if TargetObject == nil then
        NetLog("Multicast TargetObject 为空: " .. tostring(FuncName))
        return
    end
    UnrealNetwork.CallUnrealRPC_Multicast(TargetObject, FuncName, ...)
end

-- 不可靠广播（纯表现）
function YX_RPCComponent:MulticastUnreliable(TargetObject, FuncName, ...)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    if TargetObject == nil then
        NetLog("MulticastUnreliable TargetObject 为空: " .. tostring(FuncName))
        return
    end
    UnrealNetwork.CallUnrealRPC_Multicast_Unreliable(TargetObject, FuncName, ...)
end

-- S2C：显示 Tips（纯表现 → 不可靠），单播与广播共用
function YX_RPCComponent:S2C_ShowTipsUI(InString)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local PC = UGCGameSystem.GetLocalPlayerController()
    if PC == nil or PC.YXWidgetMangerComponent == nil then
        NetLog("S2C_ShowTipsUI 取不到 YXWidgetMangerComponent")
        return
    end
    PC.YXWidgetMangerComponent:ShowTipsUI(InString)
end

-- 取 C2S 发送者 PC：PlayerKey 无效时打日志并返回 nil
function YX_RPCComponent:GetSenderPC(InSenderKey)
    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(InSenderKey)
    if PC == nil or not UGCObjectUtility.IsObjectValid(PC) then
        NetLog("GetSenderPC 无效 PlayerKey=" .. tostring(InSenderKey))
        return nil
    end
    return PC
end

-- 示例：演示 C2S 显式传 PlayerKey（服务端靠它找回发送者 PC），无业务调用点，可删
-- 客户端调用：Net:SendToServerWithKey("C2S_Example", "hello")  -- Key 由封装自动补
function YX_RPCComponent:C2S_Example(InString, InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local SenderPC = UGCGameSystem.GetPlayerControllerByPlayerKey(InSenderKey)
    NetLog("C2S_Example 收到: " .. tostring(InString) .. " 发送者Key=" .. tostring(InSenderKey) .. " PC有效=" .. tostring(UGCObjectUtility.IsObjectValid(SenderPC)))
end

-- C2S：请求拾取最近的蛋（服务端执行）
function YX_RPCComponent:C2S_PickEgg(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXEggComponent == nil then
        NetLog("C2S_PickEgg 发送者 PC 上没有 YXEggComponent")
        return
    end
    PC.YXEggComponent:TryPickEgg()
end

-- C2S：请求放下持有的蛋（服务端执行）
function YX_RPCComponent:C2S_DropEgg(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXEggComponent == nil then
        NetLog("C2S_DropEgg 发送者 PC 上没有 YXEggComponent")
        return
    end
    PC.YXEggComponent:TryDropEgg()
end

-- C2S：请求在自家领地内孵化（服务端执行）
function YX_RPCComponent:C2S_IncubateEgg(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXEggComponent == nil then
        NetLog("C2S_IncubateEgg 发送者 PC 上没有 YXEggComponent")
        return
    end
    PC.YXEggComponent:TryIncubateEggInTerritory()
end

-- C2S：请求完成鉴定（把已孵化完成的蛋兑现成宠物，服务端执行）
function YX_RPCComponent:C2S_FinishHatchEgg(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXEggComponent == nil then
        NetLog("C2S_FinishHatchEgg 发送者 PC 上没有 YXEggComponent")
        return
    end
    PC.YXEggComponent:TryFinishHatchEgg()
end

-- C2S：请求收入展馆（把视角切回角色并在切换结束后销毁展演蛋，服务端执行）
function YX_RPCComponent:C2S_EndHatchShowcase(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXEggComponent == nil then
        NetLog("C2S_EndHatchShowcase 发送者 PC 上没有 YXEggComponent")
        return
    end
    PC.YXEggComponent:TryEndHatchShowcase()
end

-- C2S：请求把抱着的产物摆到脚下的展台（服务端执行）
function YX_RPCComponent:C2S_DisplayTreasure(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXEggComponent == nil then
        NetLog("C2S_DisplayTreasure 发送者 PC 上没有 YXEggComponent")
        return
    end
    PC.YXEggComponent:TryDisplayTreasure()
end

-- C2S：请求从脚下的展台拿起产物（服务端执行）
function YX_RPCComponent:C2S_TakeFromTable(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXEggComponent == nil then
        NetLog("C2S_TakeFromTable 发送者 PC 上没有 YXEggComponent")
        return
    end
    PC.YXEggComponent:TryTakeFromTable()
end

-- C2S：请求切换第一/第三人称视角（服务端执行）
function YX_RPCComponent:C2S_SetViewMode(IsFPP, InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if PlayerPawn == nil then
        NetLog("C2S_SetViewMode 取不到发送者的 Pawn")
        return
    end
    if IsFPP then
        UGCPlayerPawnSystem.SetIsFPP(PlayerPawn, true, true)
    else
        UGCPlayerPawnSystem.SetIsTPP(PlayerPawn, true, true)
    end
end

-- C2S：请求在自己领地的跑步机上开始跑步（服务端执行并做范围/归属/存活校验）
function YX_RPCComponent:C2S_StartRunning(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXRunningMachineComponent == nil then
        NetLog("C2S_StartRunning 发送者 PC 上没有 YXRunningMachineComponent")
        return
    end
    PC.YXRunningMachineComponent:TryStartRunning()
end

-- C2S：请求停止跑步（服务端执行）：唯一的离开入口，客户端 UI 按钮接入时调它
function YX_RPCComponent:C2S_StopRunning(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXRunningMachineComponent == nil then
        NetLog("C2S_StopRunning 发送者 PC 上没有 YXRunningMachineComponent")
        return
    end
    PC.YXRunningMachineComponent:TryStopRunning()
end

-- S2C：每走一步（纯表现 → 不可靠）：把本步增加的面板速度广播给本机 UI
function YX_RPCComponent:S2C_RunningStep(StepPanelSpeed)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState == nil or PlayerState.RunningMachineStepDelegate == nil then
        return
    end
    PlayerState.RunningMachineStepDelegate:Broadcast(StepPanelSpeed)
end

-- S2C：开始/停止跑步状态变化（可靠）：供 UI 切换按钮状态
function YX_RPCComponent:S2C_RunningState(bRunning)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState == nil or PlayerState.RunningMachineStateDelegate == nil then
        return
    end
    PlayerState.RunningMachineStateDelegate:Broadcast(bRunning)
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 跑步机原地跑表现（仅客户端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 加载奔跑动画资产：按候选路径依次尝试，进程内只加载一次，全部失败后不再重试
--- 执行端：仅客户端
---@return UAnimationAsset|nil 奔跑动画资产，加载失败返回 nil
function YX_RPCComponent:GetRunAnimAsset()
    if RunAnimAsset == nil then
        RunAnimAsset = false
        for _, Path in ipairs(RunAnimAssetPaths) do
            local Asset = UE.LoadObject(Path)
            if Asset ~= nil then
                RunAnimAsset = Asset
                break
            end
        end

        if RunAnimAsset == false then
            NetLog("奔跑动画加载失败，候选路径全部无效")
        end
    end
    return RunAnimAsset or nil
end

--- 取角色身体骨骼网格组件：原地跑动画挂在它上面
--- 执行端：双端可用
---@param Pawn UGCPlayerPawn 目标角色
---@return USkeletalMeshComponent|nil 身体 Mesh，角色无效或取不到返回 nil
local function GetPawnBodyMesh(Pawn)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return nil
    end

    local Mesh = Pawn.Mesh
    if Mesh == nil or not UGCObjectUtility.IsObjectValid(Mesh) then
        return nil
    end
    return Mesh
end

--- 按速度倍率换算动画播放速率：倍率越高腿摆越快，越界按上下限兜底
--- 执行端：仅客户端
---@param Pawn UGCPlayerPawn 目标角色
---@return number 播放速率（RunAnimRateMin ~ RunAnimRateMax）
local function CalcRunAnimRate(Pawn)
    local Scale = 1.0
    if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
        Scale = tonumber(UGCAttributeSystem.GetGameAttributeValue(Pawn, MoveSpeedAttrName)) or 1.0
    end

    if Scale < RunAnimRateMin then
        return RunAnimRateMin
    elseif Scale > RunAnimRateMax then
        return RunAnimRateMax
    end
    return Scale
end

--- 本端是否需要播放表现：客户端一律要；服务端只有存在本地玩家（Listen Server 主机）才要，纯 DS 跳过
--- 服务端不能调 GetLocalPlayerController（客户端专属，会刷环境错误警告），用 IsLocalController 遍历找主机玩家
--- 执行端：双端可用
---@return boolean 本端需要播放表现为 true
local function ShouldPlayAnimOnThisEnd()
    if not UGCGameSystem.IsServer() then
        return true
    end

    for _, PC in pairs(UGCGameSystem.GetAllPlayerController() or {}) do
        if UGCPlayerControllerSystem.IsLocalController(PC) then
            return true
        end
    end
    return false
end

--- 在本端播放/停止某角色的原地跑表现（幂等：重复调用不会重播，主机与广播重复触发也安全）
--- PlayAnimation 会把 Mesh 切到单节点动画模式（动画蓝图停摆），停止时切回动画蓝图
--- 执行端：双端可用（主机玩家由服务端直接调用，远程客户端由 MC_RunningAnim 调用）
---@param Pawn UGCPlayerPawn 目标角色
---@param bRunning boolean true 播放原地跑，false 还原动画蓝图
function YX_RPCComponent:ApplyRunningAnim(Pawn, bRunning)
    local State = nil
    if Pawn ~= nil then
        State = RunAnimStates[Pawn]
    end

    if bRunning then
        -- 已经在播：幂等早退，避免重复 PlayAnimation 把步伐重置回第一帧
        if State ~= nil then
            return
        end

        local Mesh = GetPawnBodyMesh(Pawn)
        local Asset = self:GetRunAnimAsset()
        if Mesh == nil or Asset == nil then
            return
        end

        Mesh:PlayAnimation(Asset, true)
        Mesh:SetPlayRate(CalcRunAnimRate(Pawn))

        State = {}
        RunAnimStates[Pawn] = State

        -- 倍率每步都在涨：低频跟随刷新播放速率
        State.Timer = UGCTimerUtility.CreateLuaTimer(RunAnimRefreshInterval, function()
            if not UGCObjectUtility.IsObjectValid(Pawn) then
                -- 角色已销毁：自清定时器与状态，避免空转
                if State.Timer ~= nil then
                    UGCTimerUtility.RemoveLuaTimer(State.Timer)
                    State.Timer = nil
                end
                RunAnimStates[Pawn] = nil
                return
            end

            local BodyMesh = GetPawnBodyMesh(Pawn)
            if BodyMesh ~= nil then
                BodyMesh:SetPlayRate(CalcRunAnimRate(Pawn))
            end
        end, true)
        return
    end

    -- 没在播：什么都不用恢复（重复停止 / 从没开始过都走这里，避免误切动画模式）
    if State == nil then
        return
    end

    -- 先清定时器（角色已销毁也要清，不能因为 Mesh 判空漏掉）
    if State.Timer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(State.Timer)
        State.Timer = nil
    end
    RunAnimStates[Pawn] = nil

    local Mesh = GetPawnBodyMesh(Pawn)
    if Mesh ~= nil then
        Mesh:SetAnimationMode((EAnimationMode and EAnimationMode.AnimationBlueprint) or 0)
    end
end

--- MC：所有客户端统一执行「原地跑表现」广播（远程角色的表现只能各端自己播）
--- 执行端：双端可用（客户端必执行；服务端只有 Listen Server 主机才执行，纯 DS 跳过）
---@param PlayerKey number 目标玩家 Key
---@param bRunning boolean true 播放原地跑，false 还原
function YX_RPCComponent:MC_RunningAnim(PlayerKey, bRunning)
    if not ShouldPlayAnimOnThisEnd() then
        return
    end

    -- 必须按 Key 直接取 Pawn：PlayerController 只复制给属主，客户端拿不到其他玩家的 PC
    -- （GetAllPlayerController / GetPlayerControllerByPlayerKey 在客户端都只能命中自己，
    --   旧实现就是卡在这里，表现为「只能看到自己在跑」）
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(PlayerKey)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        NetLog("MC_RunningAnim 找不到玩家 Pawn, Key=" .. tostring(PlayerKey))
        return
    end

    self:ApplyRunningAnim(Pawn, bRunning)
end

--- 服务端：收集当前正在跑步机上跑的玩家 Key（逗号分隔文本）
--- 执行端：仅服务端
---@return string Key 列表文本，没有玩家在跑时返回空串
function YX_RPCComponent:CollectRunningPlayerKeys()
    local Keys = {}
    for _, PC in pairs(UGCGameSystem.GetAllPlayerController() or {}) do
        local Comp = PC.YXRunningMachineComponent
        if Comp ~= nil and Comp.ActiveMachine ~= nil then
            local Key = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
            if Key ~= nil and Key ~= -1 then
                Keys[#Keys + 1] = tostring(Key)
            end
        end
    end
    return table.concat(Keys, ",")
end

--- 服务端：周期性广播「正在跑的玩家列表」，给中途加入或漏收即时广播的客户端补播
--- 执行端：仅服务端
function YX_RPCComponent:OnRunningSnapshotTick()
    local KeysText = self:CollectRunningPlayerKeys()
    if KeysText == "" then
        -- 没有玩家在跑就不发：快照只负责补播，停止由可靠的即时广播负责
        return
    end
    -- 必须走可靠广播：与停止用的 MC_RunningAnim 同一个通道，可靠 RPC 保序，
    -- 快照晚生成也一定排在对应的停止广播之后，不会把已经停下的人又播起来
    self:Multicast(self, "MC_RunningAnimSnapshot", KeysText)
end

--- MC：收到「正在跑的玩家列表」快照，对列表内的玩家补播原地跑（幂等，已在播不会重播）
--- 只补播、不补停：停止由可靠的 MC_RunningAnim 负责，快照早到不会把刚开播的动画误停
--- 执行端：双端可用（客户端必执行；服务端只有 Listen Server 主机才执行，纯 DS 跳过）
---@param KeysText string 逗号分隔的 PlayerKey 文本
function YX_RPCComponent:MC_RunningAnimSnapshot(KeysText)
    if not ShouldPlayAnimOnThisEnd() then
        return
    end
    if KeysText == nil or KeysText == "" then
        return
    end

    for KeyText in string.gmatch(tostring(KeysText), "(-?%d+)") do
        local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(tonumber(KeyText))
        if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
            self:ApplyRunningAnim(Pawn, true)
        end
    end
end

--- 服务端：把「原地跑表现」广播给所有客户端；主机（Listen Server）玩家本机直接播，
--- 不依赖广播在本端是否执行（本端若也收到广播，ApplyRunningAnim 的幂等会挡住重复播放）
--- 执行端：仅服务端
---@param PC UGCPlayerController 目标玩家控制器
---@param bRunning boolean true 播放原地跑，false 还原
function YX_RPCComponent:NotifyRunningAnim(PC, bRunning)
    if not UGCGameSystem.IsServer() then
        return
    end
    if PC == nil then
        return
    end

    local PlayerKey = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    if PlayerKey == nil then
        return
    end

    if UGCPlayerControllerSystem.IsLocalController(PC) then
        self:ApplyRunningAnim(UGCGameSystem.GetPlayerPawnByPlayerController(PC), bRunning)
    end

    self:Multicast(self, "MC_RunningAnim", PlayerKey, bRunning)
end

--- 清掉本端所有原地跑表现与速率定时器（组件销毁 / 结束对局时兜底，避免残留定时器）
--- 执行端：双端可用
function YX_RPCComponent:StopAllRunningAnims()
    for Pawn, State in pairs(RunAnimStates) do
        if State.Timer ~= nil then
            UGCTimerUtility.RemoveLuaTimer(State.Timer)
            State.Timer = nil
        end

        local Mesh = GetPawnBodyMesh(Pawn)
        if Mesh ~= nil then
            Mesh:SetAnimationMode((EAnimationMode and EAnimationMode.AnimationBlueprint) or 0)
        end
    end
    RunAnimStates = {}
end

-- S2C：锁定/解锁本机玩家的控制（移动输入 + 本地动作压制，跑步机吸附后锁定）
-- SetIgnoreMoveInput 只对本端生效，服务端锁不住客户端的输入，必须由客户端自己锁
function YX_RPCComponent:S2C_SetControlLock(bLock)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local PC = UGCGameSystem.GetLocalPlayerController()
    if PC == nil then
        return
    end
    if bLock then
        -- 锁输入只屏蔽操作，不会让已经跑起来的角色停下：先清零速度（惯性），
        -- 否则传送吸附完成后角色仍带着入射速度继续冲，表现为「吸附后偏出中心」。
        -- 玩家位置由客户端驱动，清速度必须在这个客户端做，服务端清会被移动预测覆盖
        local Pawn = UGCGameSystem.GetLocalPlayerPawn()
        if Pawn ~= nil and UE.IsValid(Pawn) then
            local Movement = Pawn.STCharacterMovement
            if Movement ~= nil and UE.IsValid(Movement) then
                Movement:StopMovementImmediately()
            end
        end
        PC:SetIgnoreMoveInput(true)
        self:StartActionGuard()
    else
        PC:ResetIgnoreMoveInput()
        self:StopActionGuard()
    end
end

-- 本机动作压制：锁移动期间不允许蹲下 / 开火
-- 服务端已经用 PawnState 禁用做了权威限制，这里是本地兜底：
-- 状态禁用要等同步到客户端才生效，这之前按下的蹲/开火在本地先打断掉
function YX_RPCComponent:StartActionGuard()
    self:StopActionGuard()
    self.ActionGuardTimer = UGCTimerUtility.CreateLuaTimer(ActionGuardInterval, function()
        self:OnActionGuardTick()
    end, true)
end

function YX_RPCComponent:StopActionGuard()
    if self.ActionGuardTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ActionGuardTimer)
        self.ActionGuardTimer = nil
    end
end

function YX_RPCComponent:OnActionGuardTick()
    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    if Pawn == nil or not UE.IsValid(Pawn) then
        self:StopActionGuard()
        return
    end

    -- 蹲下：直接站起来（NavAgentProps.bCanCrouch 在 Lua 层写不了，只能事后纠正）
    if Pawn.bIsCrouched then
        Pawn:UnCrouch()
    end

    -- 开火：当前武器强制停火（StopFire 只在客户端生效）
    local Weapon = UGCWeaponManagerSystem.GetCurrentWeapon(Pawn)
    if Weapon ~= nil and UE.IsValid(Weapon) then
        UGCGunSystem.StopFire(Weapon)
    end
end

-- C2S 白名单：示例 C2S_Example；迁移的 C2S 在此登记
function YX_RPCComponent:GetAvailableServerRPCs()
    return
    "C2S_Example",
    "C2S_PickEgg",
    "C2S_DropEgg",
    "C2S_IncubateEgg",
    "C2S_FinishHatchEgg",
    "C2S_EndHatchShowcase",
    "C2S_DisplayTreasure",
    "C2S_TakeFromTable",
    "C2S_SetViewMode",
    "C2S_StartRunning",
    "C2S_StopRunning"
end

return YX_RPCComponent
