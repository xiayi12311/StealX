---@class BP_RunningMachine_Base_C:AActor
---@field StaticMesh UStaticMeshComponent
---@field Belt_ClosedEnds UStaticMeshComponent
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field RunningMachineID int32
---@field TerritoryID int32
--Edit Below--
local BP_RunningMachine_Base = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")

-- Box 只提供交互范围，履带由服务端确认的跑步状态驱动。
BP_RunningMachine_Base.bBeltRunning = false
BP_RunningMachine_Base.MachineLevel = StealXConfig.RunningMachine.InitialLevel
BP_RunningMachine_Base.MachineOwnerKey = 0
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local BeltNearDistance = StealXConfig.RunningMachine.BeltNearDistance
local BeltFarDistance = StealXConfig.RunningMachine.BeltFarDistance
local BeltDistanceCheckInterval = StealXConfig.RunningMachine.BeltDistanceCheckInterval

-- 公共力量训练点复用碰撞逻辑，不使用跑步机等级外观。
function BP_RunningMachine_Base:IsStrengthTrainingMachine()
    return self.RunningMachineID == -1
end

function BP_RunningMachine_Base:GetReplicatedProperties()
    return "bBeltRunning", "MachineLevel", "MachineOwnerKey"
end

-- 空闲时允许玩家穿过网格。独立的 Box 始终保留重叠检测。
function BP_RunningMachine_Base:RefreshMachineCollision()
    if self:IsStrengthTrainingMachine() then return end
    local Response = self.bBeltRunning and ECollisionResponse.ECR_Block or ECollisionResponse.ECR_Ignore
    if UE.IsValid(self.StaticMesh) then
        self.StaticMesh:SetCollisionResponseToChannel(ECollisionChannel.ECC_Pawn, Response)
    end
    if UE.IsValid(self.Belt_ClosedEnds) then
        self.Belt_ClosedEnds:SetCollisionResponseToChannel(ECollisionChannel.ECC_Pawn, Response)
    end
end

function BP_RunningMachine_Base:SetBeltRunning(bRunning)
    if not UGCGameSystem.IsServer() then return end
    self.bBeltRunning = bRunning
    self:RefreshMachineCollision()
end

function BP_RunningMachine_Base:SetMachineLevel(Level)
    if not UGCGameSystem.IsServer() or self.MachineLevel == Level then return end
    self.MachineLevel = Level
    self:ApplyMachineLevel()
end

-- 履带世界包围盒已计入组件偏移和缩放，胶囊底部预留 2 厘米落地间隙。
function BP_RunningMachine_Base:GetRunningCenterZ(Pawn, FallbackZ)
    if not UGCGameSystem.IsServer() then return end
    local Belt = self.Belt_ClosedEnds
    local Capsule = Pawn.CapsuleComponent
    if not UE.IsValid(Belt) or not UE.IsValid(Capsule) then return FallbackZ end
    local Center, Extent = Belt:GetBoundsOirgin(), Belt:GetBoundsBoxExtent()
    if not Center or not Extent or Extent.Z <= 0 then return FallbackZ end
    return Center.Z + Extent.Z + Capsule:GetScaledCapsuleHalfHeight() + StealXConfig.RunningMachine.BeltClearance
end

function BP_RunningMachine_Base:OnRep_MachineOwnerKey()
    if UGCGameSystem.IsServer() or not self.bInitDoOnce then return end
    self:RefreshMachineVisibility()
end

-- 只切换机身和履带的本地显示，保留 Box 的上机检测。
function BP_RunningMachine_Base:RefreshMachineVisibility()
    if UGCGameSystem.IsServer() or self:IsStrengthTrainingMachine() then return end
    local OwnerKey = tonumber(self.MachineOwnerKey) or 0
    local LocalKey = tonumber(UGCGameSystem.GetLocalPlayerKey()) or 0
    local bHidden = OwnerKey == 0 or (not self.bBeltRunning and OwnerKey ~= LocalKey)
    if UE.IsValid(self.StaticMesh) then self.StaticMesh:SetHiddenInGame(bHidden, false) end
    if UE.IsValid(self.Belt_ClosedEnds) then self.Belt_ClosedEnds:SetHiddenInGame(bHidden, false) end

    -- 中途加入时，归属同步可能早于本地玩家初始化。
    if OwnerKey ~= 0 and not self.bBeltRunning and LocalKey <= 0 and not self.VisibilityRetry then
        self.VisibilityRetry = UGCTimerUtility.CreateLuaTimer(StealXConfig.RunningMachine.VisibilityRetryInterval, function()
            if not UE.IsValid(self) then return end
            self.VisibilityRetry = nil
            if self.bInitDoOnce then self:RefreshMachineVisibility() end
        end, false)
    end
end

function BP_RunningMachine_Base:OnRep_MachineLevel()
    if UGCGameSystem.IsServer() or not self.bInitDoOnce then return end
    self:ApplyMachineLevel()
end

function BP_RunningMachine_Base:ApplyMachineLevel()
    if self:IsStrengthTrainingMachine() then return end
    local Row = GameData.GetRunningMachineConfig(self.MachineLevel)
    if not Row then
        self:RefreshMachineCollision()
        ugcprint("[BP_RunningMachine_Base] 找不到跑步机配置 Level=" .. tostring(self.MachineLevel))
        return
    end
    local bServer = UGCGameSystem.IsServer()
    if not bServer then
        self:StopBeltScroll()
        self.BeltSpeed = tonumber(Row.BeltSpeed) or 0
    end
    if UE.IsValid(self.StaticMesh) and UE.IsValid(Row.MachineMesh) and self.StaticMesh.StaticMesh ~= Row.MachineMesh then
        self.StaticMesh:SetStaticMesh(Row.MachineMesh)
    end
    local Belt = self.Belt_ClosedEnds
    if UE.IsValid(Belt) and UE.IsValid(Row.BeltMesh) and Belt.StaticMesh ~= Row.BeltMesh then
        -- 清除旧履带的动态材质覆盖，让新网格使用自己的第 0 槽材质。
        if not bServer and UE.IsValid(self.BeltMaterial) then Belt:SetMaterial(0, nil) end
        self.BeltMaterial = nil
        Belt:SetStaticMesh(Row.BeltMesh)
    end
    self:RefreshMachineCollision()
    if not bServer and self.bBeltRunning then self:StartBeltScroll() end
end

function BP_RunningMachine_Base:OnRep_bBeltRunning()
    if UGCGameSystem.IsServer() or not self.bInitDoOnce then return end
    self:RefreshMachineCollision()
    self:RefreshMachineVisibility()
    if self.bBeltRunning then
        self:StartBeltScroll()
    else
        self:StopBeltScroll()
    end
end

--- 本地 +X 在水平面上的世界朝向，统一到 [0, 360)。
function BP_RunningMachine_Base:GetRunningYaw()
    return UGCActorComponentUtility.GetActorRotation(self).Yaw % 360
end

--- 引擎回调：Actor 进入场景时执行一次，初始化本地状态并绑定 Box 重叠事件
--- 执行端：双端可用（服务器与客户端各执行一次）
function BP_RunningMachine_Base:ReceiveBeginPlay()
    BP_RunningMachine_Base.SuperClass.ReceiveBeginPlay(self)
    self:LuaInit()
    if not UGCGameSystem.IsServer() then self:RefreshMachineVisibility() end
    self:ApplyMachineLevel()
end

function BP_RunningMachine_Base:IsBeltInRange(bScrolling)
    if UGCGameSystem.IsServer() then return false end
    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    if not UE.IsValid(Pawn) then return false end
    local Player = UGCActorComponentUtility.GetActorLocation(Pawn)
    local Machine = UGCActorComponentUtility.GetActorLocation(self)
    local X, Y, Z = Player.X - Machine.X, Player.Y - Machine.Y, Player.Z - Machine.Z
    local Limit = bScrolling and BeltFarDistance or BeltNearDistance
    return X * X + Y * Y + Z * Z <= Limit * Limit
end

function BP_RunningMachine_Base:StartBeltScroll()
    if UGCGameSystem.IsServer() or self.BeltTimer then return end
    local BeltOffsetSpeed = self.BeltSpeed or 0
    if not self.bBeltRunning or BeltOffsetSpeed == 0 then return end
    local Belt = self.Belt_ClosedEnds
    if not UE.IsValid(Belt) then return end
    if not self:IsBeltInRange(false) then
        self:WaitForBeltRange()
        return
    end
    local Material = self.BeltMaterial
    if not UE.IsValid(Material) then
        Material = Belt:CreateDynamicMaterialInstance(0, nil)
    end
    if not UE.IsValid(Material) then
        ugcprint("[BP_RunningMachine_Base] 履带材质实例创建失败 MachineID=" .. tostring(self.RunningMachineID) .. " Slot=0")
        return
    end

    self.BeltMaterial = Material
    local StartOffset = self.BeltOffset or 0
    Material:SetScalarParameterValue("V_Offset", StartOffset)
    local StartTime = UGCGameSystem.GetTimeSeconds(self)
    local NextCheck = StartTime + BeltDistanceCheckInterval
    local Timer
    Timer = UGCTimerUtility.CreateLuaTimer(0, function()
        if not UE.IsValid(self) or self.BeltTimer ~= Timer or not self.bBeltRunning then return end
        if not UE.IsValid(self.Belt_ClosedEnds) or not UE.IsValid(self.BeltMaterial) then
            self:StopBeltScroll()
            return
        end
        local Now = UGCGameSystem.GetTimeSeconds(self)
        if Now >= NextCheck then
            NextCheck = Now + BeltDistanceCheckInterval
            if not self:IsBeltInRange(true) then
                self:StopBeltScroll()
                self:WaitForBeltRange()
                return
            end
        end
        self.BeltOffset = (StartOffset + (Now - StartTime) * BeltOffsetSpeed) % 1000
        Material:SetScalarParameterValue("V_Offset", self.BeltOffset)
    end, true)
    self.BeltTimer = Timer
end

-- 远处只检测距离，不更新材质，靠近后从暂停位置继续。
function BP_RunningMachine_Base:WaitForBeltRange()
    if UGCGameSystem.IsServer() or self.BeltTimer or not self.bBeltRunning then return end
    local Timer
    Timer = UGCTimerUtility.CreateLuaTimer(BeltDistanceCheckInterval, function()
        if not UE.IsValid(self) or self.BeltTimer ~= Timer then return end
        if not self.bBeltRunning or not UE.IsValid(self.Belt_ClosedEnds) then
            self:StopBeltScroll()
        elseif self:IsBeltInRange(false) then
            self:StopBeltScroll()
            self:StartBeltScroll()
        end
    end, true)
    self.BeltTimer = Timer
end

function BP_RunningMachine_Base:StopBeltScroll()
    if UGCGameSystem.IsServer() or not self.BeltTimer then return end
    UGCTimerUtility.RemoveLuaTimer(self.BeltTimer)
    self.BeltTimer = nil
end

function BP_RunningMachine_Base:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then
        if self.VisibilityRetry then
            UGCTimerUtility.RemoveLuaTimer(self.VisibilityRetry)
            self.VisibilityRetry = nil
        end
        self:StopBeltScroll()
    end
    if self.bInitDoOnce and UE.IsValid(self.Box) then
        self.Box.OnComponentBeginOverlap:Remove(self.Box_OnComponentBeginOverlap, self)
        self.Box.OnComponentEndOverlap:Remove(self.Box_OnComponentEndOverlap, self)
        self.bInitDoOnce = false
    end
    BP_RunningMachine_Base.SuperClass.ReceiveEndPlay(self)
end

--- 通过踩上来的 Pawn 找到其 PlayerController 上挂的 YXRunningMachineComponent
--- 非玩家 Actor（掉落的枪械、道具等）、人机，以及客户端上其他玩家的 Pawn 取不到对应组件，返回 nil
--- 执行端：双端可用
---@param Pawn UGCPlayerPawn 踩上来的 Pawn
---@return YXRunningMachineComponent|nil 取不到时返回 nil
function BP_RunningMachine_Base:GetCompByPawn(Pawn)
    if Pawn == nil then
        return nil
    end
    local PlayerController = UGCGameSystem.GetPlayerControllerByPlayerPawn(Pawn)
    if PlayerController == nil then
        return nil
    end
    return PlayerController.YXRunningMachineComponent
end

--- Box 重叠开始：服务端转给玩家组件记录范围（进入即自动开始跑步），客户端只累计本机玩家的重叠组件数
--- 执行端：双端可用（服务端记范围，客户端计重叠数供 UI 查询）
---@param OverlappedComponent UPrimitiveComponent 本跑步机的 Box 组件
---@param OtherActor AActor 踏入范围的 Actor（只处理玩家 Pawn）
---@param OtherComp UPrimitiveComponent 触发重叠的对方组件
---@param OtherBodyIndex number 对方组件内的 Body 序号
---@param bFromSweep boolean 是否由扫掠检测触发
---@param SweepResult table 扫掠命中结果
function BP_RunningMachine_Base:Box_OnComponentBeginOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex, bFromSweep, SweepResult)
    -- 非玩家 Actor / 其他玩家的 Pawn：不处理
    local Comp = self:GetCompByPawn(OtherActor)
    if Comp == nil then
        return
    end

    if UGCGameSystem.IsServer() then
        -- 服务端：只记范围（组件内部按组件计数），不再自动开始跑步
        Comp:OnPawnEnter(self, OtherActor)
    else
        -- 客户端：只统计本机玩家的重叠组件数，供 UI 判断是否在范围内
        -- 同一 Pawn 的多个组件会各触发一次 BeginOverlap：按组件计数，全部离开才算离开
        self.LocalOverlapCount = self.LocalOverlapCount + 1
    end
end

--- Box 重叠结束：服务端转给玩家组件维护范围计数（不作为停止条件），客户端按组件数递减
--- 执行端：双端可用（服务端记范围，客户端计重叠数）
---@param OverlappedComponent UPrimitiveComponent 本跑步机的 Box 组件
---@param OtherActor AActor 离开范围的 Actor（非玩家 Pawn 不处理）
---@param OtherComp UPrimitiveComponent 离开重叠的对方组件
---@param OtherBodyIndex number 对方组件内的 Body 序号
function BP_RunningMachine_Base:Box_OnComponentEndOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex)
    if UGCGameSystem.IsServer() then
		ugcprint("[BP_RunningMachine_Base] Box_OnComponentEndOverlap")
        local Comp = self:GetCompByPawn(OtherActor)
        if Comp ~= nil then
            Comp:OnPawnLeave(self, OtherActor)
        end
    else
        -- 非本地玩家的 Pawn 离开不影响本地的重叠计数
        if UGCGameSystem.GetPlayerControllerByPlayerPawn(OtherActor) == nil then
            return
        end

        -- 所有组件都离开后才算真正离开
        local Count = self.LocalOverlapCount - 1
        if Count > 0 then
            self.LocalOverlapCount = Count
            return
        end
        self.LocalOverlapCount = 0
    end
end

--- 本机玩家当前是否在这台跑步机的范围内（客户端供 UI 查询）
--- 执行端：仅客户端（依赖客户端维护的 LocalOverlapCount）
---@return boolean 在范围内为 true
function BP_RunningMachine_Base:IsLocalPlayerInRange()
    return (self.LocalOverlapCount or 0) > 0
end

--- 初始化：只执行一次，建立本地重叠计数并绑定 Box 的重叠进/出事件
--- 执行端：双端可用
function BP_RunningMachine_Base:LuaInit()
	if self.bInitDoOnce then
		return;
	end
	self.bInitDoOnce = true;
	-- 客户端：本地玩家 Pawn 与本跑步机重叠的组件数
	self.LocalOverlapCount = 0;
	-- [Editor Generated Lua] BindingProperty Begin:
	-- [Editor Generated Lua] BindingProperty End;

	-- [Editor Generated Lua] BindingEvent Begin:
	self.Box.OnComponentBeginOverlap:Add(self.Box_OnComponentBeginOverlap, self);
	self.Box.OnComponentEndOverlap:Add(self.Box_OnComponentEndOverlap, self);
	-- [Editor Generated Lua] BindingEvent End;
end

-- [Editor Generated Lua] function define End;

return BP_RunningMachine_Base
