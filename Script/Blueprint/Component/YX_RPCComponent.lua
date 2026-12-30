---@class YX_RPCComponent_C:ActorComponent
--Edit Below--
local YX_RPCComponent = {}

-- 调试打印开关
local bNetDebug = true

-- 动作压制的轮询间隔（秒）：服务端的状态禁用同步到客户端有延迟，
-- 锁移动期间本地再压一道，保证按下蹲/开火会被立刻打断
local ActionGuardInterval = 0.1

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
end

--[[
function YX_RPCComponent:ReceiveTick(DeltaTime)
    YX_RPCComponent.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

function YX_RPCComponent:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() and self.bTrapLocked then self:S2C_SetControlLock(false,"Trap") end
    if not UGCGameSystem.IsServer() and self.bShovelLocked then self:S2C_SetControlLock(false, "Shovel") end
    if not UGCGameSystem.IsServer() and self.bShowcaseLocked then
        self:S2C_SetControlLock(false, "Showcase")
    end
    if not UGCGameSystem.IsServer() and self.bShopLocked then self:S2C_SetControlLock(false, "Shop") end
    self:StopActionGuard()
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

-- C2S：仅转发长按表现，持有关系仍由拾取和鉴定请求决定。
--- 校验并转发原始宝物长按动作。
--- 执行端：仅服务端
---@param Key string 原始宝物交互动画键
---@param InSenderKey number 玩家标识
function YX_RPCComponent:C2S_OriginalTreasureHoldAnim(Key, InSenderKey)
    if not UGCGameSystem.IsServer() then return end
    if Key ~= "OriginalTreasurePickUp" and Key ~= "OriginalTreasurePutDown" and Key ~= "Stop" then return end
    local PC = self:GetSenderPC(InSenderKey)
    if not PC or (Key ~= "Stop" and PC:IsTrapped()) then return end
    self:MulticastUnreliable(self, "S2C_OriginalTreasureHoldAnim", Key, InSenderKey)
end

-- S2C：本机已在按下时播放，仅处理其他玩家。
--- 播放指定玩家的宝物长按动作。
--- 执行端：仅客户端
---@param Key string 原始宝物交互动画键
---@param PlayerKey number 玩家标识
function YX_RPCComponent:S2C_OriginalTreasureHoldAnim(Key, PlayerKey)
    if UGCGameSystem.IsServer() then return end
    if PlayerKey == UGCGameSystem.GetLocalPlayerKey() then return end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(PlayerKey)
    if not UE.IsValid(Pawn) then return end
    if Key == "Stop" then
        Pawn:StopOriginalTreasureHoldAnim()
        return
    end
    local OriginalTreasure
    if Key == "OriginalTreasurePutDown" then
        local PC = UGCGameSystem.GetLocalPlayerController()
        if UE.IsValid(PC) and UE.IsValid(PC.YXOriginalTreasureComponent) then
            OriginalTreasure = PC.YXOriginalTreasureComponent:FindHeldOriginalTreasureByKey(PlayerKey)
        end
    end
    Pawn:StartOriginalTreasureHoldAnim(Key, OriginalTreasure)
end

--- 根据长按状态请求宝物交互。
--- 执行端：仅客户端
---@param Pawn UGCPlayerPawn_C 目标玩家角色
---@param State string 原始宝物交互状态
function YX_RPCComponent:RequestOriginalTreasureHoldAction(Pawn, State)
    if UGCGameSystem.IsServer() then return end
    self.OriginalTreasureHoldSequence = (self.OriginalTreasureHoldSequence or 0) + 1
    if Pawn.OriginalTreasureHoldAnim then
        Pawn.OriginalTreasureHoldRequest = self.OriginalTreasureHoldSequence
    end
    local RPC = State == "Pick" and "C2S_PickOriginalTreasure" or "C2S_IncubateOriginalTreasure"
    self:SendToServerWithKey(RPC, self.OriginalTreasureHoldSequence)
end

-- C2S：成功由 HolderKey 确认，失败没有属性变化，需要单独回执。
--- 处理抱起原始宝物请求。
--- 执行端：仅服务端
---@param Request number 客户端请求序号
---@param InSenderKey number 玩家标识
function YX_RPCComponent:C2S_PickOriginalTreasure(Request, InSenderKey)
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXOriginalTreasureComponent == nil then
        NetLog("C2S_PickOriginalTreasure 发送者 PC 上没有 YXOriginalTreasureComponent")
    elseif PC.YXOriginalTreasureComponent:TryPickOriginalTreasure() then
        return
    end
    self:SendToClient(PC, "S2C_OriginalTreasureHoldFailed", Request)
end

-- S2C：迟到的失败回执不能打断下一次长按。
--- 通知客户端长按操作失败。
--- 执行端：仅客户端
---@param Request number 客户端请求序号
function YX_RPCComponent:S2C_OriginalTreasureHoldFailed(Request)
    if UGCGameSystem.IsServer() then return end
    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    if not UE.IsValid(Pawn) or not Request or Pawn.OriginalTreasureHoldRequest ~= Request then return end
    ugcprint("[OriginalTreasureAttach] 操作失败，恢复动作 " .. tostring(Request))
    Pawn:StopOriginalTreasureHoldAnim()
end

-- C2S：请求放下持有的原始宝物（服务端执行）
--- 处理放下原始宝物请求。
--- 执行端：仅服务端
---@param InSenderKey number 玩家标识
function YX_RPCComponent:C2S_DropOriginalTreasure(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil or PC:IsTrapped() then return end
    if PC.YXOriginalTreasureComponent == nil then
        NetLog("C2S_DropOriginalTreasure 发送者 PC 上没有 YXOriginalTreasureComponent")
        return
    end
    PC.YXOriginalTreasureComponent:TryDropOriginalTreasure()
end

-- C2S：请求在自家领地内鉴定（服务端执行）
--- 处理开始鉴定请求。
--- 执行端：仅服务端
---@param Request number 客户端请求序号
---@param InSenderKey number 玩家标识
function YX_RPCComponent:C2S_IncubateOriginalTreasure(Request, InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXOriginalTreasureComponent == nil then
        NetLog("C2S_IncubateOriginalTreasure 发送者 PC 上没有 YXOriginalTreasureComponent")
    elseif not PC:IsTrapped() and PC.YXOriginalTreasureComponent:TryIncubateOriginalTreasureInTerritory() then
        return
    end
    self:SendToClient(PC, "S2C_OriginalTreasureHoldFailed", Request)
end

-- C2S：请求完成鉴定（把鉴定计时结束的原始宝物兑现成宝物，服务端执行）
--- 处理完成鉴定请求。
--- 执行端：仅服务端
---@param InSenderKey number 玩家标识
function YX_RPCComponent:C2S_FinishHatchOriginalTreasure(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXOriginalTreasureComponent == nil then
        NetLog("C2S_FinishHatchOriginalTreasure 发送者 PC 上没有 YXOriginalTreasureComponent")
        return
    end
    PC.YXOriginalTreasureComponent:TryFinishHatchOriginalTreasure()
end

-- C2S：请求收入背包（结束展演并回镜，不自动抱起，服务端执行）
--- 处理结束鉴定演出请求。
--- 执行端：仅服务端
---@param InSenderKey number 玩家标识
function YX_RPCComponent:C2S_EndHatchShowcase(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YXOriginalTreasureComponent == nil then
        NetLog("C2S_EndHatchShowcase 发送者 PC 上没有 YXOriginalTreasureComponent")
        return
    end
    PC.YXOriginalTreasureComponent:TryEndHatchShowcase()
end

-- C2S：请求把抱着的宝物摆到脚下的展台（服务端执行）
--- 处理摆放成品请求。
--- 执行端：仅服务端
---@param InSenderKey number 玩家标识
function YX_RPCComponent:C2S_DisplayTreasure(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil or PC:IsTrapped() then return end
    if PC.YX_TreasureComponent == nil then
        NetLog("C2S_DisplayTreasure 发送者 PC 上没有 YX_TreasureComponent")
        return
    end
    PC.YX_TreasureComponent:TryDisplayTreasure()
end

-- C2S：请求从脚下的展台拿起宝物（服务端执行）
--- 处理取下展台宝物请求。
--- 执行端：仅服务端
---@param InSenderKey number 玩家标识
function YX_RPCComponent:C2S_TakeFromTable(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    if PC.YX_TreasureComponent == nil then
        NetLog("C2S_TakeFromTable 发送者 PC 上没有 YX_TreasureComponent")
        return
    end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(PC)
    if not UE.IsValid(Pawn) or Pawn:IsActionRestricted() then return end
    PC.YX_TreasureComponent:TryTakeFromTable()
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
--- 处理开始跑步请求。
--- 执行端：仅服务端
---@param InSenderKey number 玩家标识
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
--- 处理停止跑步请求。
--- 执行端：仅服务端
---@param InSenderKey number 玩家标识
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
--- 通知客户端单步速度增量。
--- 执行端：仅客户端
---@param StepPanelSpeed string|number 单步增加的面板速度
function YX_RPCComponent:S2C_RunningStep(StepPanelSpeed)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState == nil or PlayerState.RunningMachineStepDelegate == nil then
        return
    end
    PlayerState.RunningMachineStepDelegate:Broadcast(StepPanelSpeed)
end

-- S2C 每组力量训练结算的纯表现通知，复用训练步数委托。
--- 同步单次力量训练增量。
---@param Amount string|number 本次训练增加的面板速度或力量
function YX_RPCComponent:RPC_StrengthTrainingStep(Amount)
    if UGCGameSystem.IsServer() then return end
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if not UE.IsValid(PlayerState) or not PlayerState.RunningMachineStepDelegate then return end

    PlayerState.RunningMachineStepDelegate:Broadcast(Amount, true)
end

-- S2C：开始/停止跑步状态变化（可靠）：供 UI 切换按钮状态
--- 通知客户端跑步状态。
--- 执行端：仅客户端
---@param bRunning boolean 是否正在跑步
function YX_RPCComponent:S2C_RunningState(bRunning)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local PlayerState = UGCGameSystem.GetLocalPlayerState()
    if PlayerState == nil or PlayerState.RunningMachineStateDelegate == nil then
        return
    end
    PlayerState.RunningMachineStateDelegate:Broadcast(bRunning)
end

-- Listen Server 通过本地控制器识别主机，纯 DS 无本地玩家。
local function GetLocalPlayerController()
    if not UGCGameSystem.IsServer() then
        return UGCGameSystem.GetLocalPlayerController()
    end

    for _, PC in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if UGCPlayerControllerSystem.IsLocalController(PC) then
            return PC
        end
    end
    return nil
end

-- MC：所有客户端统一执行「原地跑表现」广播（远程角色的表现只能各端自己播）
--- 执行端：双端可用（客户端必执行；服务端只有 Listen Server 主机才执行，纯 DS 跳过）
--- 广播指定玩家的跑步动画状态。
---@param PlayerKey number 目标玩家 Key
---@param bRunning boolean true 播放原地跑，false 还原
function YX_RPCComponent:MC_RunningAnim(PlayerKey, bRunning)
    -- 只做通道：表现逻辑在 YXRunningMachineComponent（挂在 PC 上），转调本机 PC 的那份
    local PC = GetLocalPlayerController()
    local Comp = PC and PC.YXRunningMachineComponent
    if Comp == nil then
        return
    end
    Comp:OnRunningAnimBroadcast(PlayerKey, bRunning)
end

-- MC：收到「正在跑的玩家列表」快照，对列表内的玩家补播原地跑（幂等，已在播不会重播）
-- 只补播、不补停：停止由可靠的 MC_RunningAnim 负责，快照早到不会把刚开播的动画误停
--- 执行端：双端可用（客户端必执行；服务端只有 Listen Server 主机才执行，纯 DS 跳过）
--- 同步当前跑步玩家列表。
---@param KeysText string 逗号分隔的 PlayerKey 文本
function YX_RPCComponent:MC_RunningAnimSnapshot(KeysText)
    if KeysText == nil or KeysText == "" then
        return
    end
    local PC = GetLocalPlayerController()
    local Comp = PC and PC.YXRunningMachineComponent
    if Comp == nil then
        return
    end
    Comp:OnRunningAnimSnapshot(KeysText)
end

-- S2C：锁定/解锁本机玩家的控制（移动输入 + 本地动作压制，跑步机吸附后锁定）
-- SetIgnoreMoveInput 只对本端生效，服务端锁不住客户端的输入，必须由客户端自己锁
--- 按来源更新客户端操作锁。
--- 执行端：仅客户端
---@param bLock boolean 是否锁定玩家操作
---@param Source string 操作锁的来源标识
function YX_RPCComponent:S2C_SetControlLock(bLock, Source)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then return end
    -- 展演、跑步机、陷阱和硬直分别持有移动锁，最后一个来源退出时才恢复输入；商城只停移，不参与动作压制。
    local bWasLocked = self.bShowcaseLocked or self.bTrainingLocked or self.bShovelLocked or self.bTrapLocked or false
    local bWasMoveLocked = bWasLocked or self.bShopLocked or false
    if Source == "Showcase" then
        self.bShowcaseLocked = bLock == true
    elseif Source == "Trap" then
        self.bTrapLocked = bLock == true
    elseif Source == "Shovel" then
        self.bShovelLocked = bLock == true
    elseif Source == "Shop" then
        self.bShopLocked = bLock == true
    else
        self.bTrainingLocked = bLock == true
    end
    local bLocked = self.bShowcaseLocked or self.bTrainingLocked or self.bShovelLocked or self.bTrapLocked or false
    local bMoveLocked = bLocked or self.bShopLocked or false
    if bMoveLocked ~= bWasMoveLocked then
        if bMoveLocked then
            -- 锁输入只屏蔽操作，不会让已经跑起来的角色停下：先清零速度（惯性），
            -- 否则传送吸附完成后角色仍带着入射速度继续冲，表现为「吸附后偏出中心」。
            -- 玩家位置由客户端驱动，清速度必须在这个客户端做，服务端清会被移动预测覆盖
            local Pawn = UGCGameSystem.GetLocalPlayerPawn()
            if Source ~= "Shovel" and Pawn ~= nil and UE.IsValid(Pawn) then
                local Movement = Pawn.STCharacterMovement
                if Movement ~= nil and UE.IsValid(Movement) then
                    Movement:StopMovementImmediately()
                end
            end
            PC:SetIgnoreMoveInput(true)
        else
            PC:ResetIgnoreMoveInput()
        end
    end
    if bLocked == bWasLocked then return end
    if bLocked then
        self:StartActionGuard()
    else
        self:StopActionGuard()
    end
end

-- 本机动作压制：锁移动期间不允许蹲下 / 开火
-- 服务端已经用 PawnState 禁用做了权威限制，这里是本地兜底：
-- 状态禁用要等同步到客户端才生效，这之前按下的蹲/开火在本地先打断掉
function YX_RPCComponent:StartActionGuard()
    self:StopActionGuard()
    local PC = GetLocalPlayerController()
    self.ActionGuardTimer = UGCTimerUtility.CreateLuaTimer(ActionGuardInterval, function()
        self:OnActionGuardTick(PC)
    end, true)
end

function YX_RPCComponent:StopActionGuard()
    if self.ActionGuardTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ActionGuardTimer)
        self.ActionGuardTimer = nil
    end
end

function YX_RPCComponent:OnActionGuardTick(PC)
    local Pawn = PC and UE.IsValid(PC) and UGCGameSystem.GetPlayerPawnByPlayerController(PC) or nil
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
        -- UGCGunSystem.StopFire(Weapon)
    end
end

-- S2C：昼夜阶段切换（可靠广播），业务在 GameState 的 YX_DayNightComponent
function YX_RPCComponent:S2C_DayNightChanged(Phase, PhaseEndTime, bInitialDay)
    if UGCGameSystem.IsServer() then return end -- 仅客户端执行
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) or not UE.IsValid(GameState.YX_DayNightComponent) then return end
    GameState.YX_DayNightComponent:OnPhaseBroadcast(Phase, PhaseEndTime, bInitialDay)
end

-- C2S：请求当前昼夜阶段（补中途加入）
function YX_RPCComponent:C2S_RequestPhase(InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local PC = self:GetSenderPC(InSenderKey)
    if PC == nil then return end
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) or not UE.IsValid(GameState.YX_DayNightComponent) then return end
    GameState.YX_DayNightComponent:OnRequestPhase(PC)
end

-- C2S 白名单：示例 C2S_Example；迁移的 C2S 在此登记
function YX_RPCComponent:GetAvailableServerRPCs()
    return
    "C2S_Example",
    "C2S_OriginalTreasureHoldAnim",
    "C2S_PickOriginalTreasure",
    "C2S_DropOriginalTreasure",
    "C2S_IncubateOriginalTreasure",
    "C2S_FinishHatchOriginalTreasure",
    "C2S_EndHatchShowcase",
    "C2S_DisplayTreasure",
    "C2S_TakeFromTable",
    "C2S_SetViewMode",
    -- "C2S_RopeInput", -- 返程绳逻辑关闭，保留旧代码
    "C2S_StartRunning",
    "C2S_StopRunning",
    "C2S_RequestPhase"
end

-- S2C：硬直期间的上绳请求被拒绝，旧角色的回执不能影响新角色。
function YX_RPCComponent:RPC_RopeEntryRejected(Pawn, Serial, Request)
    -- 返程绳逻辑关闭，保留旧代码。
    do return end
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(Pawn) or UGCGameSystem.GetLocalPlayerPawn() ~= Pawn then return end
    local Climbing = Pawn.YXRopeClimbingComponent
    if UE.IsValid(Climbing) then Climbing:RetryRejectedEntry(Serial, Request) end
end

-- C2S：上绳、更新升降方向与悬停转身、主动脱离。发送者始终在最后。
function YX_RPCComponent:C2S_RopeInput(action, serial, attempt, input, turn, senderKey)
    -- 返程绳逻辑关闭，保留旧代码。
    do return end
    if not UGCGameSystem.IsServer() then return end
    local pc = self:GetSenderPC(senderKey)
    if UE.IsValid(pc) then pc:HandleRopeInput(action, serial, attempt, input, turn) end
end

return YX_RPCComponent
