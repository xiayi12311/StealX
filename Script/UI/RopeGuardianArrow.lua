local RopeGuardianArrow = {}

local widgetPath = "Asset/UI/EnemyArrow/WBP_HTEnemyArrow.WBP_HTEnemyArrow_C"
local arrowComponentPath = "Asset/UI/EnemyArrow/BP_EnemyArrowComponent.BP_EnemyArrowComponent_C"
local widgetSize = 64
local orbitRadius = 200
local refreshInterval = 0.10
local widgetRetryLimit = 10
local nearDistance = 250

-- 移除单个目标的箭头，使尚未完成的异步创建失效。
function RopeGuardianArrow.RemoveArrow(session, target)
    local arrow = session.arrows[target]
    session.arrows[target] = nil
    if UE.IsValid(arrow.widget) then
        arrow.widget:RemoveFromParent()
        UGCWidgetUtility.DestroyWidget(arrow.widget)
    end
end

function RopeGuardianArrow.Clear(controller)
    if UGCGameSystem.IsServer() then return end
    local session = controller.GuardianArrow
    if not session then return end
    controller.GuardianArrow = nil
    if session.timer then UGCGameSystem.ClearTimer(controller, session.timer) end
    for target in pairs(session.arrows) do
        RopeGuardianArrow.RemoveArrow(session, target)
    end
    session.timer, session.delegate = nil, nil
end

-- 仅供本模块在控件挂载后绑定箭头画布，并将其放在视口槽位中央。
function RopeGuardianArrow.BindWidget(arrow)
    local widget = arrow.widget
    local panel = widget:IsInViewport() and widget.OutScreenPnl
    local slot = panel and UE.IsValid(panel) and panel.Slot
    local canvas, image, texture = widget.CanvasPanel_Arrow, widget.Image_Arrow, widget.FarArrowTexture
    if not slot or not UE.IsValid(slot) or not UE.IsValid(canvas)
        or not UE.IsValid(image) or not UE.IsValid(texture) then
        arrow.widgetAttempts = arrow.widgetAttempts + 1
        if arrow.widgetAttempts >= widgetRetryLimit then
            ugcprint("[RopeGuardianArrow] Mounted arrow widget is missing its canvas or texture")
        end
        return false
    end

    slot:SetPosition(Vector2D.New(widgetSize * 0.5, widgetSize * 0.5))
    canvas:SetRenderTransformPivot(Vector2D.New(0.5, 0.5))
    widget:SetColorAndOpacity({R=1, G=1, B=1, A=1})
    arrow.canvas = canvas
    return true
end

-- 仅供本模块更新箭头的位置、朝向及持有宝物时的距离进度。
function RopeGuardianArrow.UpdateWidget(arrow, from, to, cameraYaw, bHoldingTreasure)
    local widget = arrow.widget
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
        local bearing = math.deg(angle) - cameraYaw
        local radians = math.rad(bearing)
        widget:SetRenderTranslation(Vector2D.New(
            orbitRadius * math.sin(radians), -orbitRadius * math.cos(radians)))
        arrow.canvas:SetRenderTransform({
            Translation={X=0,Y=0}, Scale={X=1,Y=1}, Shear={X=0,Y=0},
            Angle=bearing,
        })
    end
    local progress = 0
    if bHoldingTreasure then
        local distance = math.sqrt(dx*dx + dy*dy + dz*dz)
        local start = arrow.pickupDistance or distance
        arrow.pickupDistance = start
        local redAt = math.min(nearDistance, start * 0.4)
        progress = 1 - (distance - redAt) / math.max(1, start - redAt)
    else
        arrow.pickupDistance = nil
    end
    widget:SetArrowTier(bHoldingTreasure and 'near' or 'far')
    widget:SetArrowProgress(progress)
    widget:SetVisibility(ESlateVisibility.HitTestInvisible)
end

-- 播放组件蓝图里配置的白箭头或黄箭头提示音。
function RopeGuardianArrow.PlayTierSound(bHoldingTreasure)
    if UGCGameSystem.IsServer() then return end
    local class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(arrowComponentPath))
    if not UE.IsValid(class) then return end
    local defaults = UGCObjectUtility.GetClassDefaultObject(class)
    if not UE.IsValid(defaults) then return end
    local field = bHoldingTreasure and "NearSound" or "WhiteSound"
    local event = defaults[field]
    if UE.IsValid(event) then UGCSoundManagerSystem.PlaySound2D(event) end
end

-- 仅供本模块重试绑定 Pawn 并更新本地箭头。
function RopeGuardianArrow.Refresh(controller, session)
    if UGCGameSystem.IsServer() then return end
    if controller.GuardianArrow ~= session then return end
    local state = session.state
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(controller)
    if not UE.IsValid(pawn) or pawn ~= state.pawn then
        if session.bStarted then RopeGuardianArrow.Clear(controller) end
        return
    end
    if controller:IsGameplayPawnDead(pawn) then
        RopeGuardianArrow.Clear(controller)
        return
    end

    -- 同一批复制目标可能分时就绪，每个目标仅请求一次控件。
    local classPath
    for _, target in pairs(state.targets) do
        if not session.requestedTargets[target] and UE.IsValid(target) and not controller:IsGameplayPawnDead(target) then
            local arrow = {widgetAttempts=0}
            session.requestedTargets[target] = true
            session.arrows[target] = arrow
            session.bStarted = true
            classPath = classPath or UGCGameSystem.GetUGCResourcesFullPath(widgetPath)
            RopeGuardianArrow.CreateWidget(controller, session, target, arrow, classPath)
        end
    end
    if next(session.arrows) == nil then return end

    local from, cameraYaw = pawn:K2_GetActorLocation(), controller:GetControlRotation().Yaw
    local bHoldingTreasure = state.bHoldingTreasure == true
    local bHasVisibleArrow = false
    for target, arrow in pairs(session.arrows) do
        if controller:IsGameplayPawnDead(target) or (arrow.widget ~= nil and not UE.IsValid(arrow.widget)) then
            RopeGuardianArrow.RemoveArrow(session, target)
        elseif arrow.widget ~= nil then
            if UE.IsValid(arrow.canvas) or RopeGuardianArrow.BindWidget(arrow) then
                RopeGuardianArrow.UpdateWidget(arrow, from, target:K2_GetActorLocation(), cameraYaw, bHoldingTreasure)
                bHasVisibleArrow = true
            elseif arrow.widgetAttempts >= widgetRetryLimit then
                RopeGuardianArrow.RemoveArrow(session, target)
            end
        end
    end
    -- 同一组的多个箭头共用一次提示音，在实际显示后再播放。
    if bHasVisibleArrow and session.bLastSoundHoldingTreasure ~= bHoldingTreasure then
        session.bLastSoundHoldingTreasure = bHoldingTreasure
        RopeGuardianArrow.PlayTierSound(bHoldingTreasure)
    end
end

-- 异步完成后只挂载仍属于当前入场且仍存在的目标。
function RopeGuardianArrow.CreateWidget(controller, session, target, arrow, classPath)
    UGCWidgetUtility.CreateWidgetAsync(classPath, function(widget)
        if not UE.IsValid(controller) or controller.GuardianArrow ~= session or session.arrows[target] ~= arrow then
            if UE.IsValid(widget) then UGCWidgetUtility.DestroyWidget(widget) end
            return
        end
        if not UE.IsValid(widget) then
            ugcprint("[RopeGuardianArrow] Could not load the arrow widget")
            RopeGuardianArrow.RemoveArrow(session, target)
            return
        end
        arrow.widget = widget
        widget:SetVisibility(ESlateVisibility.Collapsed)
        widget:AddToViewport(1001)
        -- 设置视口位置会重置锚点，先清零偏移，再设置屏幕锚点。
        widget:SetPositionInViewport(Vector2D.New(0,0),false)
        widget:SetDesiredSizeInViewport(Vector2D.New(widgetSize, widgetSize))
        -- 标准 HUD 准星位于视口中心，渲染偏移保持锚点和 DPI 缩放。
        widget:SetAnchorsInViewport({Minimum={X=0.5,Y=0.5},Maximum={X=0.5,Y=0.5}})
        widget:SetAlignmentInViewport(Vector2D.New(0.5,0.5))
        widget:SetRenderTranslation(Vector2D.New(0,-orbitRadius))
    end)
end

function RopeGuardianArrow.Apply(controller, state)
    if UGCGameSystem.IsServer() then return end
    if type(state) ~= "table" or type(state.targets) ~= "table" then
        RopeGuardianArrow.Clear(controller)
        return
    end
    local session = controller.GuardianArrow
    if session and session.state.serial == state.serial then
        session.state = state
        RopeGuardianArrow.Refresh(controller, session)
        return
    end

    -- 复制可能早于 Pawn 绑定。保留最新状态，由同一个显示定时器继续等待。
    RopeGuardianArrow.Clear(controller)
    session = {state=state,arrows={},requestedTargets={}}
    controller.GuardianArrow = session
    RopeGuardianArrow.Refresh(controller, session)
    if controller.GuardianArrow == session then
        session.timer, session.delegate = UGCGameSystem.SetTimer(controller, function()
            if UE.IsValid(controller) then RopeGuardianArrow.Refresh(controller, session) end
        end, refreshInterval, true)
    end
end

return RopeGuardianArrow
