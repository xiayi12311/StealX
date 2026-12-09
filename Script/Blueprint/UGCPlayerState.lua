local UGCPlayerState = {}
local Delegate = require("common.Delegate")

-- 玩家当前速度倍率
UGCPlayerState.PlayerCurSpeedScale = 1

-- 玩家当前速度
UGCPlayerState.PlayerCurSpeed = 1
UGCPlayerState.PlayerCurSpeedDelegate = Delegate.New()

-- 是否正在跑步机上跑步（复制属性：UI 用它决定「离开」按钮是否可见，UI 重建也能读到正确状态）
UGCPlayerState.bRunningMachine = false

-- 玩家进入跑步机委托
UGCPlayerState.EnterRunningMachineDelegate = Delegate.New()

-- 玩家离开跑步机委托
UGCPlayerState.LeaveRunningMachineDelegate = Delegate.New()

-- 跑步机每走一步委托（参数：本步获得的速度）
UGCPlayerState.RunningMachineStepDelegate = Delegate.New()

-- 跑步机开始/停止委托（参数：是否正在跑）
UGCPlayerState.RunningMachineStateDelegate = Delegate.New()

function UGCPlayerState:ReceiveBeginPlay()
    UGCPlayerState.SuperClass.ReceiveBeginPlay(self)
end

function UGCPlayerState:ReceiveTick(DeltaTime)
    UGCPlayerState.SuperClass.ReceiveTick(self, DeltaTime)
end

function UGCPlayerState:ReceiveEndPlay()
    UGCPlayerState.SuperClass.ReceiveEndPlay(self) 
end

function UGCPlayerState:GetReplicatedProperties()
    return 
    "PlayerCurSpeed",
    "bRunningMachine"
end

function UGCPlayerState:GetAvailableServerRPCs()
    return
end

function UGCPlayerState:OnRep_PlayerCurSpeed()
    ugcprint("[UGCPlayerState] OnRep_PlayerCurSpeed " .. tostring(self.PlayerCurSpeed))
end

return UGCPlayerState