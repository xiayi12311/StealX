---@class BP_RunningMachine_Base_C:AActor
---@field Widget UWidgetComponent
---@field StaticMesh_Sign UStaticMeshComponent
---@field StaticMesh UStaticMeshComponent
---@field Belt_ClosedEnds UStaticMeshComponent
---@field Box UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field RunningMachineID int32
---@field TerritoryID int32
--Edit Below--
local BP_RunningMachine_Base = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")

local VisibilityRetryInterval = 0.25  -- 跑步机归属已同步、本地玩家尚未就绪时，重试更新机身可见性的间隔（秒）。

-- Box 只提供交互范围，履带由服务端确认的跑步状态驱动。
BP_RunningMachine_Base.bBeltRunning = false
BP_RunningMachine_Base.MachineLevel = StealXConfig.RunningMachine.InitialLevel
BP_RunningMachine_Base.BeltClearance = 2  -- 角色胶囊底部高于履带表面的距离（厘米），也用作下沉纠偏容差。
BP_RunningMachine_Base.MachineOwnerKey = 0
local BeltNearDistance = 2000  -- 本地玩家靠近时恢复履带滚动的距离（厘米）。2000 即 20 米。
local BeltFarDistance = 2200  -- 本地玩家远离时暂停履带滚动的距离（厘米）。应大于恢复距离，以免频繁切换。
local BeltDistanceCheckInterval = 0.25  -- 检查本地玩家与跑步机距离的间隔（秒），只影响履带动画启停响应。

-- 公共力量训练点复用碰撞逻辑，不使用跑步机等级外观。
--- 判断机器是否为公共力量训练点。
--- 执行端：双端可用
---@return boolean 机器是否为公共力量训练点
function BP_RunningMachine_Base:IsStrengthTrainingMachine()
    return self.RunningMachineID == -1
end

--- 声明履带、等级及机器归属的同步属性。
--- 执行端：双端可用
---@return string 同步属性名 bBeltRunning
---@return string 同步属性名 MachineLevel
---@return string 同步属性名 MachineOwnerKey
function BP_RunningMachine_Base:GetReplicatedProperties()
    return "bBeltRunning", "MachineLevel", "MachineOwnerKey"
end

-- 空闲时允许玩家穿过网格。独立的 Box 始终保留重叠检测。
--- 按运行状态切换机身和履带的角色碰撞响应。
--- 执行端：双端可用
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

--- 更新履带运行状态并同步碰撞。
--- 执行端：仅服务端
---@param bRunning boolean 是否正在跑步
function BP_RunningMachine_Base:SetBeltRunning(bRunning)
    if not UGCGameSystem.IsServer() then return end
    self.bBeltRunning = bRunning
    self:RefreshMachineCollision()
end

--- 设置跑步机等级并应用外观。
--- 执行端：仅服务端
---@param Level number 跑步机等级
function BP_RunningMachine_Base:SetMachineLevel(Level)
    if not UGCGameSystem.IsServer() or self.MachineLevel == Level then return end
    self.MachineLevel = Level
    self:ApplyMachineLevel()
end

-- 履带世界包围盒已计入组件偏移和缩放，胶囊底部预留 2 厘米落地间隙。
--- 计算站上履带后角色胶囊中心的高度。
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn_C 目标玩家角色
---@param FallbackZ number 无法计算时使用的世界高度（厘米）
---@return number|nil 目标世界 Z 坐标（厘米），缺少碰撞信息时使用备用高度
function BP_RunningMachine_Base:GetRunningCenterZ(Pawn, FallbackZ)
    if not UGCGameSystem.IsServer() then return end
    local Belt = self.Belt_ClosedEnds
    local Capsule = Pawn.CapsuleComponent
    if not UE.IsValid(Belt) or not UE.IsValid(Capsule) then return FallbackZ end
    local Center, Extent = Belt:GetBoundsOirgin(), Belt:GetBoundsBoxExtent()
    if not Center or not Extent or Extent.Z <= 0 then return FallbackZ end
    return Center.Z + Extent.Z + Capsule:GetScaledCapsuleHalfHeight() + self.BeltClearance
end

--- 归属同步后刷新机器可见性。
--- 执行端：仅客户端
function BP_RunningMachine_Base:OnRep_MachineOwnerKey()
    if UGCGameSystem.IsServer() or not self.bInitDoOnce then return end
    self:RefreshMachineVisibility()
end

-- 只有本机拥有的跑步机维护点击层，其他领地不创建定时器或透明 UI。
local RangeSquared = 1000 * 1000 -- 玩家 Pawn 到立牌 Widget 中心的距离上限为 10 米，单位厘米。
local TraceColor = {R=0, G=0, B=0, A=1}

function BP_RunningMachine_Base:StopUpgradeInput()
    if UGCGameSystem.IsServer() then return end
    local State = self.UpgradeInput
    self.UpgradeInput = nil
    if not State then return end
    if State.Timer then
        UGCTimerUtility.RemoveLuaTimer(State.Timer)
        State.Timer = nil
    end
    if UE.IsValid(State.Panel) then UGCWidgetUtility.DestroyWidget(State.Panel) end
end

function BP_RunningMachine_Base:RefreshUpgradeText()
    if UGCGameSystem.IsServer() or not self.UpgradeInput or not UE.IsValid(self.Widget) then return end
    local View = self.Widget:GetUserWidgetObject()
    if UE.IsValid(View) then
        View:SetUpgradeLevel(self.MachineLevel)
        self.UpgradeInput.View = View
    end
    local Panel = self.UpgradeInput.Panel
    if UE.IsValid(Panel) then Panel:SetUpgradeLevel(self.MachineLevel) end
end

function BP_RunningMachine_Base:SetUpgradeVisible(bVisible)
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.StaticMesh_Sign) then self.StaticMesh_Sign:SetHiddenInGame(not bVisible, false) end
    local Widget = self.Widget
    if UE.IsValid(Widget) then Widget:SetHiddenInGame(not bVisible, false) end
    if not bVisible or not UE.IsValid(Widget) then
        if UE.IsValid(Widget) then Widget:SetCollisionEnabled(0) end
        self:StopUpgradeInput()
        return
    end
    if self.UpgradeInput then return end
    Widget:SetCollisionResponseToAllChannels(ECollisionResponse.ECR_Ignore)
    Widget:SetCollisionResponseToChannel(ECollisionChannel.ECC_Visibility, ECollisionResponse.ECR_Block)
    Widget:SetCollisionEnabled(1)
    local State = {Frame=0, bNear=false, bVisible=false, bLoading=false}
    self.UpgradeInput = State
    self:RefreshUpgradeText()
    State.Timer = UGCTimerUtility.CreateLuaTimer(1 / 30, function()
        if not UE.IsValid(self) or self.UpgradeInput ~= State then return end
        local bShow = self:UpdateUpgradeInput(State)
        if bShow ~= State.bVisible and UE.IsValid(State.Panel) then
            State.Panel.Button_Upgrade:SetVisibility(bShow and ESlateVisibility.Visible or ESlateVisibility.Hidden)
            State.bVisible = bShow
        end
    end, true)
end

-- 客户端和服务端共用同一距离判定，服务端从所属控制器取得 Pawn。
function BP_RunningMachine_Base:IsUpgradeInRange(Pawn)
    if not UE.IsValid(Pawn) or not UE.IsValid(self.Widget) then return false end
    local Player = UGCActorComponentUtility.GetActorLocation(Pawn)
    local Center = self.Widget:K2_GetComponentLocation()
    local X, Y, Z = Player.X - Center.X, Player.Y - Center.Y, Player.Z - Center.Z
    return X * X + Y * Y + Z * Z <= RangeSquared, Center
end

-- 远处每 0.2 秒复查距离，近处先检查 Pawn，再决定是否复用屏幕投影。
function BP_RunningMachine_Base:UpdateUpgradeInput(State)
    if UGCGameSystem.IsServer() then return false end
    local bRefresh = State.Frame == 0
    if bRefresh and not UE.IsValid(State.View) then self:RefreshUpgradeText() end
    State.Frame = (State.Frame + 1) % 6
    if not bRefresh and not State.bNear then return false end
    local Center
    State.bNear, Center = self:IsUpgradeInRange(UGCGameSystem.GetLocalPlayerPawn())
    if not State.bNear then return false end
    local PC = UGCGameSystem.GetLocalPlayerController()
    local Manager = UE.IsValid(PC) and PC.PlayerCameraManager or nil
    if not UE.IsValid(Manager) or not UE.IsValid(self.Widget) or not self.Widget:IsVisible() then return false end
    local Camera = Manager:GetCameraLocation()
    local Rotation, FOV = Manager:GetCameraRotation(), Manager:GetFOVAngle()
    local Last, Rot = State.Camera, State.Rotation
    if not bRefresh and Last and State.FOV == FOV
        and Camera.X == Last.X and Camera.Y == Last.Y and Camera.Z == Last.Z
        and Rotation.Yaw == Rot.Yaw and Rotation.Pitch == Rot.Pitch and Rotation.Roll == Rot.Roll then
        return State.bVisible
    end
    State.Camera, State.Rotation, State.FOV = Camera, Rotation, FOV
    return self:ProjectUpgradeButton(State, PC, Camera, Center, UGCWidgetUtility.GetViewportSize())
end

-- 首次可见才创建，离开后隐藏复用，避免在距离边界重复创建。
function BP_RunningMachine_Base:CreateInputPanel(State)
    if UGCGameSystem.IsServer() or State.bLoading then return end
    State.bLoading = true
    local Path = "Asset/UI/BPWidget_RunningMachinePanel.BPWidget_RunningMachinePanel_C"
    UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(Path), function(Panel)
        State.bLoading = false
        if not UE.IsValid(Panel) then return end
        if not UE.IsValid(self) or self.UpgradeInput ~= State or not UE.IsValid(self.Widget) then
            UGCWidgetUtility.DestroyWidget(Panel)
            return
        end
        State.Panel = Panel
        State.bVisible = false
        Panel:AddToViewport(1)
        Panel:SetUpgradeLevel(self.MachineLevel)
        Panel:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
        Panel.Image_BG:SetVisibility(ESlateVisibility.Hidden)
        Panel.TextBlock_LevelChange:SetVisibility(ESlateVisibility.Hidden)
        Panel.Button_Upgrade:SetRenderOpacity(0)
        Panel.Button_Upgrade:SetVisibility(ESlateVisibility.Hidden)
        Panel:SetAlignmentInViewport(Vector2D.New(0.5, 0.5))
        Panel:SetRenderTransformPivot(Vector2D.New(0.5, 0.5))
        State.Frame = 0
    end)
end

function BP_RunningMachine_Base:ProjectUpgradeButton(State, PC, Camera, Center, Screen)
    if UGCGameSystem.IsServer() then return false end
    local Widget = self.Widget
    local Normal = Widget:GetForwardVector()
    if (Camera.X - Center.X) * Normal.X + (Camera.Y - Center.Y) * Normal.Y
        + (Camera.Z - Center.Z) * Normal.Z <= 0 then return false end

    -- 从实际按钮布局取中心，按世界组件的缩放及朝向投影到视口像素。
    local View = Widget:GetUserWidgetObject()
    if not UE.IsValid(View) or not UE.IsValid(View.Button_Upgrade) then return false end
    local Geometry = View.Button_Upgrade:GetCachedGeometry()
    local Size = UGCWidgetUtility.GetAbsoluteSize(Geometry)
    if Size.X <= 0 or Size.Y <= 0 then return false end
    local Origin = UGCWidgetUtility.GetAbsolutePosition(Geometry)
    local Draw = Widget.DrawSize
    local X = Origin.X + Size.X * 0.5 - Draw.X * 0.5
    local Y = Origin.Y + Size.Y * 0.5 - Draw.Y * 0.5
    local Scale = Widget:K2_GetComponentScale()
    local Right, Up = Widget:GetRightVector(), Widget:GetUpVector()
    local function Offset(P, Axis, Amount)
        return Vector.New(P.X + Axis.X * Amount, P.Y + Axis.Y * Amount, P.Z + Axis.Z * Amount)
    end
    local Point = Offset(Offset(Center, Right, X * Scale.Y), Up, -Y * Scale.Z)
    local bShown, Pos = PC:ProjectWorldLocationToScreen(Point, Vector2D.New(0, 0), false)
    if not bShown or Pos.X < 0 or Pos.Y < 0 or Pos.X > Screen.X or Pos.Y > Screen.Y then return false end
    local End = Vector.New(Point.X * 1.01 - Camera.X * 0.01, Point.Y * 1.01 - Camera.Y * 0.01,
        Point.Z * 1.01 - Camera.Z * 0.01)
    -- Lua 绑定必须显式传 OutHit、颜色、时长和 ScreenLocation，否则每次调用都会记录异常。
    local bHit, Hit = KismetSystemLibrary.LineTraceSingle(PC, Camera, End, 0, true, {}, 0, {}, false,
        TraceColor, TraceColor, 0)
    if not bHit or Hit.Component:Get() ~= Widget then return false end
    local Panel = State.Panel
    if not UE.IsValid(Panel) then
        self:CreateInputPanel(State)
        return false
    end
    if State.DrawX ~= Draw.X or State.DrawY ~= Draw.Y then
        Panel:SetDesiredSizeInViewport(Vector2D.New(Draw.X, Draw.Y))
        State.DrawX, State.DrawY = Draw.X, Draw.Y
    end
    local bRight, Edge = PC:ProjectWorldLocationToScreen(Offset(Point, Right, Size.X * Scale.Y * 0.5), Vector2D.New(0, 0), false)
    local bDown, Bottom = PC:ProjectWorldLocationToScreen(Offset(Point, Up, -Size.Y * Scale.Z * 0.5), Vector2D.New(0, 0), false)
    if not bRight or not bDown then return false end
    -- 远处的按钮保留最小触摸区域（视口像素）。
    local Width = math.max(44, math.abs(Edge.X - Pos.X) * 2)
    local Height = math.max(32, math.abs(Bottom.Y - Pos.Y) * 2)
    local SX, SY = Width / Size.X, Height / Size.Y
    local DPI = UGCWidgetUtility.GetViewportScale()
    local PX, PY = Pos.X - X * SX, Pos.Y - Y * SY
    if State.PX ~= PX or State.PY ~= PY or State.DPI ~= DPI then
        Panel:SetPositionInViewport(Vector2D.New(PX, PY), true)
        State.PX, State.PY = PX, PY
    end
    if State.SX ~= SX or State.SY ~= SY or State.DPI ~= DPI then
        Panel:SetRenderScale(Vector2D.New(SX / DPI, SY / DPI))
        State.SX, State.SY, State.DPI = SX, SY, DPI
    end
    return true
end

--- 其他玩家仅在主人跑步时看见机身和履带，升级立牌始终仅主人可见。
--- 执行端：仅客户端
function BP_RunningMachine_Base:RefreshMachineVisibility()
    if UGCGameSystem.IsServer() then return end
    if self:IsStrengthTrainingMachine() then
        self:SetUpgradeVisible(false)
        return
    end
    local OwnerKey = tonumber(self.MachineOwnerKey) or 0
    local LocalKey = tonumber(UGCGameSystem.GetLocalPlayerKey()) or 0
    local bIsOwner = OwnerKey > 0 and OwnerKey == LocalKey
    local bHidden = OwnerKey <= 0 or (not bIsOwner and not self.bBeltRunning)
    self:SetUpgradeVisible(bIsOwner)
    if UE.IsValid(self.StaticMesh) then self.StaticMesh:SetHiddenInGame(bHidden, false) end
    if UE.IsValid(self.Belt_ClosedEnds) then self.Belt_ClosedEnds:SetHiddenInGame(bHidden, false) end
    if bHidden or not self.bBeltRunning then
        self:StopBeltScroll()
    else
        self:StartBeltScroll()
    end

    -- 中途加入时，归属同步可能早于本地玩家初始化。
    if OwnerKey > 0 and LocalKey <= 0 and not self.VisibilityRetry then
        self.VisibilityRetry = UGCTimerUtility.CreateLuaTimer(VisibilityRetryInterval, function()
            if not UE.IsValid(self) then return end
            self.VisibilityRetry = nil
            if self.bInitDoOnce then self:RefreshMachineVisibility() end
        end, false)
    end
end

--- 按同步等级刷新机身外观。
--- 执行端：仅客户端
function BP_RunningMachine_Base:OnRep_MachineLevel()
    if UGCGameSystem.IsServer() or not self.bInitDoOnce then return end
    self:RefreshUpgradeText()
    self:ApplyMachineLevel()
end

--- 读取等级配置并应用机身、履带和滚动速度。
--- 执行端：双端可用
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

--- 按同步运行状态刷新履带表现。
--- 执行端：仅客户端
function BP_RunningMachine_Base:OnRep_bBeltRunning()
    if UGCGameSystem.IsServer() or not self.bInitDoOnce then return end
    self:RefreshMachineCollision()
    self:RefreshMachineVisibility()
    if not self:IsStrengthTrainingMachine() then return end
    if self.bBeltRunning then
        self:StartBeltScroll()
    else
        self:StopBeltScroll()
    end
end

--- 本地 +X 在水平面上的世界朝向，统一到 [0, 360)。
--- 执行端：双端可用
---@return number 世界偏航角（度），范围为 [0, 360)
function BP_RunningMachine_Base:GetRunningYaw()
    return UGCActorComponentUtility.GetActorRotation(self).Yaw % 360
end

--- 引擎回调：Actor 进入场景时执行一次，初始化本地状态并绑定 Box 重叠事件
--- 执行端：双端可用（服务器与客户端各执行一次）
function BP_RunningMachine_Base:ReceiveBeginPlay()
    BP_RunningMachine_Base.SuperClass.ReceiveBeginPlay(self)
    self:LuaInit()
    -- 装饰牌不参与物理碰撞，只有本地拥有者的 Widget 需要射线查询。
    if UE.IsValid(self.StaticMesh_Sign) then self.StaticMesh_Sign:SetCollisionEnabled(0) end
    if UE.IsValid(self.Widget) then self.Widget:SetCollisionEnabled(0) end
    if not UGCGameSystem.IsServer() then self:RefreshMachineVisibility() end
    self:ApplyMachineLevel()
end

--- 按当前滚动状态选择启停距离并检查玩家位置。
--- 执行端：仅客户端
---@param bScrolling boolean 履带当前是否正在滚动
---@return boolean 玩家是否在当前滚动状态对应的距离内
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

--- 启动本地履带材质滚动。
--- 执行端：仅客户端
function BP_RunningMachine_Base:StartBeltScroll()
    if UGCGameSystem.IsServer() or self.BeltTimer then return end
    if not self:IsStrengthTrainingMachine() and (tonumber(self.MachineOwnerKey) or 0) <= 0 then return end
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
--- 远离机器时低频检查玩家是否重新靠近。
--- 执行端：仅客户端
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

--- 停止履带滚动或距离检查。
--- 执行端：仅客户端
function BP_RunningMachine_Base:StopBeltScroll()
    if UGCGameSystem.IsServer() or not self.BeltTimer then return end
    UGCTimerUtility.RemoveLuaTimer(self.BeltTimer)
    self.BeltTimer = nil
end

--- 停止动画和重试，清理重叠状态。
--- 执行端：双端可用
function BP_RunningMachine_Base:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then
        self:StopUpgradeInput()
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
---@return YXRunningMachineComponent_C|nil 对应组件，无法取得时返回 nil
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
---@return boolean 本机玩家与机器是否仍有重叠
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
