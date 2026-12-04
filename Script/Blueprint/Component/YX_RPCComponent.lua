---@class YX_RPCComponent_C:ActorComponent
--Edit Below--
local YX_RPCComponent = {}

-- 调试打印开关
local bNetDebug = true

local function NetLog(Msg)
    if bNetDebug then
        ugcprint("[YXNet] " .. tostring(Msg))
    end
end

function YX_RPCComponent:ReceiveBeginPlay()
    YX_RPCComponent.SuperClass.ReceiveBeginPlay(self)
    NetLog("ReceiveBeginPlay IsServer=" .. tostring(UGCGameSystem.IsServer()))
end

--[[
function YX_RPCComponent:ReceiveTick(DeltaTime)
    YX_RPCComponent.SuperClass.ReceiveTick(self, DeltaTime)
end
--]]

function YX_RPCComponent:ReceiveEndPlay()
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

-- 示例：演示 C2S 显式传 PlayerKey（服务端靠它找回发送者 PC），无业务调用点，可删
-- 客户端调用：Net:SendToServer("C2S_Example", "hello", UGCGameSystem.GetLocalPlayerKey())
function YX_RPCComponent:C2S_Example(InString, InSenderKey)
    if not UGCGameSystem.IsServer() then return end -- 仅服务器执行
    local SenderPC = UGCGameSystem.GetPlayerControllerByPlayerKey(InSenderKey)
    NetLog("C2S_Example 收到: " .. tostring(InString) .. " 发送者Key=" .. tostring(InSenderKey) .. " PC有效=" .. tostring(UGCObjectUtility.IsObjectValid(SenderPC)))
end

-- C2S 白名单：示例 C2S_Example；迁移的 C2S 在此登记
function YX_RPCComponent:GetAvailableServerRPCs()
    return "C2S_Example"
end

return YX_RPCComponent
