---@class BP_TerritorySign_Base_C:AActor
---@field Widget UWidgetComponent
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
local BP_TerritorySign_Base = {}


-- 子 Actor 由布局管理，只有当前布局的本地主人启用交互。
function BP_TerritorySign_Base:ReceiveBeginPlay()
    BP_TerritorySign_Base.SuperClass.ReceiveBeginPlay(self)
    if UE.IsValid(self.StaticMesh) then self.StaticMesh:SetCollisionEnabled(0) end
    if not self.UpgradeInput then
        self:SetActorHiddenInGame(true)
        self:SetActorEnableCollision(false)
    end
end

function BP_TerritorySign_Base:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then self:StopUpgradeInput() end
    BP_TerritorySign_Base.SuperClass.ReceiveEndPlay(self)
end

local TraceColor = {R=0, G=0, B=0, A=1}

function BP_TerritorySign_Base:HideUpgradeSign()
    if UGCGameSystem.IsServer() then return end
    self:StopUpgradeInput()
    self:SetActorHiddenInGame(true)
    self:SetActorEnableCollision(false)
end

function BP_TerritorySign_Base:StopUpgradeInput()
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

function BP_TerritorySign_Base:RefreshUpgradeText(Level)
    if UGCGameSystem.IsServer() or not self.UpgradeInput or not UE.IsValid(self.Widget) then return end
    local State = self.UpgradeInput
    State.Level = Level
    local View = self.Widget:GetUserWidgetObject()
    if UE.IsValid(View) then
        View:SetUpgradeLevel(State.Level)
        self.UpgradeInput.View = View
    end
    local Panel = self.UpgradeInput.Panel
    if UE.IsValid(Panel) then Panel:SetUpgradeLevel(State.Level) end
end

function BP_TerritorySign_Base:StartUpgradeInput(Territory)
    if UGCGameSystem.IsServer() or not UE.IsValid(Territory) or not UE.IsValid(self.Widget) then return end
    if self.UpgradeInput then
        self:RefreshUpgradeText(Territory.LayoutLevel)
        return
    end
    self:SetActorHiddenInGame(false)
    self:SetActorEnableCollision(true)
    local Widget = self.Widget
    Widget:SetCollisionResponseToAllChannels(ECollisionResponse.ECR_Ignore)
    Widget:SetCollisionResponseToChannel(ECollisionChannel.ECC_Visibility, ECollisionResponse.ECR_Block)
    Widget:SetCollisionEnabled(1)
    local State = {Territory=Territory, Frame=0, bNear=false, bVisible=false, bLoading=false}
    self.UpgradeInput = State
    self:RefreshUpgradeText(Territory.LayoutLevel)
    State.Timer = UGCTimerUtility.CreateLuaTimer(1 / 30, function()
        if not UE.IsValid(self) or self.UpgradeInput ~= State then return end
        local bShow = self:UpdateUpgradeInput(State)
        if bShow ~= State.bVisible and UE.IsValid(State.Panel) then
            State.Panel.Button_Upgrade:SetVisibility(bShow and ESlateVisibility.Visible or ESlateVisibility.Hidden)
            State.bVisible = bShow
        end
    end, true)
end

-- 远处每 0.2 秒复查距离，近处先检查 Pawn，再决定是否复用屏幕投影。
function BP_TerritorySign_Base:UpdateUpgradeInput(State)
    if UGCGameSystem.IsServer() then return false end
    local bRefresh = State.Frame == 0
    if bRefresh and not UE.IsValid(State.View) then self:RefreshUpgradeText(State.Level) end
    State.Frame = (State.Frame + 1) % 6
    if not bRefresh and not State.bNear then return false end
    if not UE.IsValid(self.Widget) then return false end
    local Center = self.Widget:K2_GetComponentLocation()
    State.bNear = UE.IsValid(State.Territory) and State.Territory:IsUpgradeInRange(UGCGameSystem.GetLocalPlayerPawn())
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
function BP_TerritorySign_Base:CreateInputPanel(State)
    if UGCGameSystem.IsServer() or State.bLoading then return end
    State.bLoading = true
    local Path = "Asset/UI/BPWidget_TerritoryUpgrade.BPWidget_TerritoryUpgrade_C"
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
        Panel:SetUpgradeLevel(State.Level)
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

function BP_TerritorySign_Base:ProjectUpgradeButton(State, PC, Camera, Center, Screen)
    if UGCGameSystem.IsServer() then return false end
    local Widget = self.Widget
    local Normal = Widget:GetForwardVector()
    if (Camera.X - Center.X) * Normal.X + (Camera.Y - Center.Y) * Normal.Y
        + (Camera.Z - Center.Z) * Normal.Z <= 0 then return false end

    -- 从实际按钮布局取中心，按世界组件的缩放及朝向投影到视口像素。
    local View = Widget:GetUserWidgetObject()
    if not UE.IsValid(View) or View ~= State.View or not View.UpgradeCost or not UE.IsValid(View.Button_Upgrade) then return false end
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

return BP_TerritorySign_Base
