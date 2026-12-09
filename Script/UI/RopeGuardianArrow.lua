local RopeGuardianArrow = {}

local widgetPath = "Asset/UI/BPWidget_FloatText.BPWidget_FloatText_C"
local guardianPath = "Asset/Blueprint/Prefabs/Monsters/Guardian/Test_Guardian.Test_Guardian_C"
local refreshInterval = 0.10
local targetRetryInterval = 0.50
local labelRetryLimit = 10
local nearDistance = 250

-- 仅供本模块在当前客户端查找最近的目标实例。
function RopeGuardianArrow.FindTarget(controller, pawn)
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(controller.GuardianArrowClass) then
        controller.GuardianArrowClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(guardianPath))
    end
    if not UE.IsValid(controller.GuardianArrowClass) then return end
    local origin = pawn:K2_GetActorLocation()
    local target, nearest
    for _, actor in ipairs(UGCActorComponentUtility.GetAllActorsOfClass(controller, controller.GuardianArrowClass) or {}) do
        if UE.IsValid(actor) and not controller:IsSdfRopePawnDead(actor) then
            local point = actor:K2_GetActorLocation()
            local dx, dy, dz = point.X-origin.X, point.Y-origin.Y, point.Z-origin.Z
            local distanceSquared = dx*dx + dy*dy + dz*dz
            if not nearest or distanceSquared < nearest then target, nearest = actor, distanceSquared end
        end
    end
    return target
end

function RopeGuardianArrow.Clear(controller)
    if UGCGameSystem.IsServer() then return end
    local arrow = controller.GuardianArrow
    if not arrow then return end
    controller.GuardianArrow = nil
    if arrow.timer then UGCGameSystem.ClearTimer(controller, arrow.timer) end
    if UE.IsValid(arrow.widget) then
        arrow.widget:RemoveFromParent()
        UGCWidgetUtility.DestroyWidget(arrow.widget)
    end
    arrow.widget, arrow.label, arrow.target, arrow.pawn = nil, nil, nil, nil
    arrow.timer, arrow.delegate = nil, nil
end

-- 仅供本模块在控件挂载后等待蓝图绑定的文本变量。
function RopeGuardianArrow.BindLabel(controller, arrow)
    local widget = arrow.widget
    local label = widget:IsInViewport() and widget.TextBlock_FloatText
    if not label or not UE.IsValid(label) then
        arrow.labelAttempts = arrow.labelAttempts + 1
        if arrow.labelAttempts >= labelRetryLimit then
            ugcprint("[RopeGuardianArrow] Mounted widget has no TextBlock_FloatText")
            RopeGuardianArrow.Clear(controller)
        end
        return false
    end
    label:SetText("↑")
    label:SetColorAndOpacity({SpecifiedColor={R=1,G=1,B=1,A=1},ColorUseRule=0})
    label:SetRenderTransformPivot(Vector2D.New(0.5,0.5))
    arrow.label = label
    return true
end

-- 仅供本模块刷新镜头相对方向及距离颜色。
function RopeGuardianArrow.Refresh(controller, arrow)
    if UGCGameSystem.IsServer() then return end
    if controller.GuardianArrow ~= arrow or not UE.IsValid(arrow.widget) then return end
    if not UE.IsValid(arrow.label) and not RopeGuardianArrow.BindLabel(controller, arrow) then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(controller)
    if not UE.IsValid(pawn) then return end
    if (arrow.pawn and pawn ~= arrow.pawn) or controller:IsSdfRopePawnDead(pawn) then
        RopeGuardianArrow.Clear(controller)
        return
    end
    arrow.pawn = pawn
    if not UE.IsValid(arrow.target) or controller:IsSdfRopePawnDead(arrow.target) then
        arrow.target = nil
        local now = UGCGameSystem.GetTimeSeconds(controller)
        if not arrow.retryAt or now >= arrow.retryAt then
            arrow.target = RopeGuardianArrow.FindTarget(controller, pawn)
            arrow.retryAt = now + targetRetryInterval
            arrow.pickupDistance = nil
        end
        if not UE.IsValid(arrow.target) then
            arrow.widget:SetVisibility(ESlateVisibility.Collapsed)
            return
        end
    end
    local from, to = pawn:K2_GetActorLocation(), arrow.target:K2_GetActorLocation()
    local dx, dy, dz = to.X-from.X, to.Y-from.Y, to.Z-from.Z
    local angle = math.atan2 and math.atan2(dy, dx)
    if not angle then
        if dx == 0 then
            angle = dy >= 0 and math.pi / 2 or -math.pi / 2
        else
            angle = math.atan(dy / dx) + (dx < 0 and math.pi or 0)
        end
    end
    if dx ~= 0 or dy ~= 0 then
        arrow.label:SetRenderTransform({
            Translation={X=0,Y=0}, Scale={X=1,Y=1}, Shear={X=0,Y=0},
            Angle=math.deg(angle) - controller:GetControlRotation().Yaw,
        })
    end
    local green, blue = 1, 1
    if arrow.bPickedUp then
        local distance = math.sqrt(dx*dx + dy*dy + dz*dz)
        local start = arrow.pickupDistance or distance
        arrow.pickupDistance = start
        local redAt = math.min(nearDistance, start * 0.4)
        green = math.max(0, math.min(1, (distance - redAt) / math.max(1, start - redAt)))
        blue = 0
    end
    arrow.widget:SetColorAndOpacity({R=1, G=green, B=blue, A=1})
    arrow.widget:SetVisibility(ESlateVisibility.HitTestInvisible)
end

function RopeGuardianArrow.Apply(controller, value)
    if UGCGameSystem.IsServer() then return end
    local token = tonumber(value) or 0
    if token < 2 then RopeGuardianArrow.Clear(controller); return end
    local serial = math.floor(token / 2)
    local bPickedUp = token % 2 == 1
    local active = controller.GuardianArrow
    if active and active.serial == serial then
        active.bPickedUp = bPickedUp
        RopeGuardianArrow.Refresh(controller, active)
        return
    end

    RopeGuardianArrow.Clear(controller)
    local arrow = {serial=serial,bPickedUp=bPickedUp,labelAttempts=0}
    controller.GuardianArrow = arrow
    UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(widgetPath), function(widget)
        if not UE.IsValid(widget) then
            if UE.IsValid(controller) and controller.GuardianArrow == arrow then
                ugcprint("[RopeGuardianArrow] Could not load the arrow widget")
                RopeGuardianArrow.Clear(controller)
            end
            return
        end
        if not UE.IsValid(controller) or controller.GuardianArrow ~= arrow then
            UGCWidgetUtility.DestroyWidget(widget)
            return
        end
        arrow.widget = widget
        widget:SetVisibility(ESlateVisibility.Collapsed)
        widget:AddToViewport(1001)
        -- 设置视口位置会重置锚点，先清零偏移，再设置屏幕锚点。
        widget:SetPositionInViewport(Vector2D.New(0,0),false)
        widget:SetDesiredSizeInViewport(Vector2D.New(64,64))
        widget:SetAnchorsInViewport({Minimum={X=0.5,Y=0.35},Maximum={X=0.5,Y=0.35}})
        widget:SetAlignmentInViewport(Vector2D.New(0.5,0.5))
        RopeGuardianArrow.Refresh(controller, arrow)
        if controller.GuardianArrow == arrow then
            arrow.timer, arrow.delegate = UGCGameSystem.SetTimer(controller, function()
                RopeGuardianArrow.Refresh(controller, arrow)
            end, refreshInterval, true)
        end
    end)
end

return RopeGuardianArrow
