local UGCPlayerState = {}
local Delegate = require("common.Delegate")

-- 玩家当前速度倍率
UGCPlayerState.PlayerCurSpeedScale = 1

-- 玩家当前速度（外显：DisplayBaseSpeed × 速度倍率）
UGCPlayerState.PlayerCurSpeed = 1
UGCPlayerState.PlayerCurSpeedDelegate = Delegate.New()

-- 玩家当前面板速度（复制属性，仅用于显示；权威值在服务端 YXRunningMachineComponent.PanelSpeed）
-- 面板速度是永久累加值，实际移动速度倍率由它按分段对数公式推算
UGCPlayerState.PlayerPanelSpeed = 10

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
    "PlayerPanelSpeed",
    "bRunningMachine"
end

function UGCPlayerState:GetAvailableServerRPCs()
    return
end

function UGCPlayerState:OnRep_PlayerCurSpeed()
    ugcprint("[UGCPlayerState] OnRep_PlayerCurSpeed " .. tostring(self.PlayerCurSpeed))
end

return UGCPlayerState