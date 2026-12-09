---@class WBP_HTEnemyArrow_C:UUserWidget
---@field CanvasPanel_Arrow UCanvasPanel
---@field Image_Arrow UImage
---@field Image_ArrowProgress UImage
---@field InScreenPnl UCanvasPanel
---@field OutScreenPnl UCanvasPanel
--Edit Below--
-- 许可沿用所属项目。控件绘制本地目标的方位、距离档位与红色侦测进度。
local WBP_HTEnemyArrow = {}

local ORBIT_MARGIN = 48
local DIRECTION_OFFSET_DEGREES = 90

-- 判断数值能否用于位置或时间计算。
local function finite(value)
    return type(value) == "number"
        and value == value
        and math.abs(value) < math.huge
end

-- 判断投影尺寸或二维向量是否可用。
local function validVector2(value)
    return value
        and finite(value.X)
        and finite(value.Y)
end

-- 根据平面分量计算带象限的方向角。
local function atan2(y, x)
    if x > 0 then
        return math.atan(y / x)
    elseif x < 0 and y >= 0 then
        return math.atan(y / x) + math.pi
    elseif x < 0 then
        return math.atan(y / x) - math.pi
    elseif y > 0 then
        return math.pi * 0.5
    elseif y < 0 then
        return -math.pi * 0.5
    end
    return 0
end

-- 替换底色贴图并沿用控件槽的尺寸。
local function setImageTexture(image, texture)
    if not image or not texture then
        return
    end
    image:SetBrushFromTexture(texture, false)
end

-- 根据当前警戒比例更新该箭头独有的材质实例，使填充边界随贴图一起旋转。
local function drawProgress(self)
    local progress = self.FillProgress
    if not self.ProgressMaterial or progress == self.LastDrawnProgress then return end
    -- 官方材质的遮罩透明度为 clamp(10 * (Dissolve + 1) - EdgeSharpness * 距离)。
    -- 两端分别对应距离 0 和中线距离 1，额外的一个单位保证满格时中线也完全显红。
    self.ProgressMaterial:SetScalarParameterValue('Dissolve', progress * self.DissolveRange - 1)
    self.ProgressImage:SetVisibility(progress > 0 and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    self.LastDrawnProgress = progress
end

-- 整组箭头随目标方位旋转，底图与红色遮罩共享同一布局。
local function setArrowTransform(self, angle)
    self.CanvasPanel_Arrow:SetRenderTransform({
        Translation = {X = 0, Y = 0},
        Scale = {X = 1, Y = 1},
        Shear = {X = 0, Y = 0},
        Angle = angle or 0,
    })
end

-- 更新距离底色和当前已显示的档位。
local function applyTier(self, tier)
    if not tier or tier == self.CurrentArrowTier then
        return
    end

    local texture = self.FarArrowTexture
    if tier == 'near' then texture = self.NearArrowTexture end
    if not texture then
        return
    end

    setImageTexture(self.Image_InScreenArrow, texture)
    setImageTexture(self.Image_Arrow, texture)
    self.CurrentArrowTier = tier
end

-- 取得挂载该指示的本地玩家角色。
local function getPlayer(self)
    return self:GetOwningPlayerPawn() or UGCGameSystem.GetLocalPlayerPawn()
end

-- 计算本地玩家到目标的直线距离。
local function getDistanceToPlayer(self)
    local target = self:GetTargetActor()
    local player = getPlayer(self)
    if not target or not player then
        return nil
    end
    local targetLocation = target:K2_GetActorLocation()
    local playerLocation = player:K2_GetActorLocation()
    local dx = targetLocation.X - playerLocation.X
    local dy = targetLocation.Y - playerLocation.Y
    local dz = targetLocation.Z - playerLocation.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- 根据目标方位更新环绕屏幕中心的箭头。
local function updateOrbitArrow(self)
    local player = getPlayer(self)
    local target = self:GetTargetActor()
    if not player or not target then
        self.OutScreenPnl:SetVisibility(1)
        return
    end

    self.InScreenPnl:SetVisibility(1)
    self.OutScreenPnl:SetVisibility(4)

    local rootGeometry = UGCWidgetUtility.GetWidgetGeometry(self)
    local rootLocalSize = UGCWidgetUtility.GetLocalSize(rootGeometry)
    if not validVector2(rootLocalSize)
        or rootLocalSize.X <= 0
        or rootLocalSize.Y <= 0 then
        return
    end

    local playerLocation = player:K2_GetActorLocation()
    local targetLocation = target:K2_GetActorLocation()
    local forward = player:GetActorForwardVector()
    local right = player:GetActorRightVector()

    local dx = targetLocation.X - playerLocation.X
    local dy = targetLocation.Y - playerLocation.Y
    local forwardDistance = dx * forward.X + dy * forward.Y
    local rightDistance = dx * right.X + dy * right.Y
    local bearing = atan2(rightDistance, forwardDistance)
    local outwardX = math.sin(bearing)
    local outwardY = -math.cos(bearing)

    local centerX = rootLocalSize.X * 0.5
    local centerY = rootLocalSize.Y * 0.5
    local orbitRadius = math.max(
        1,
        math.min(rootLocalSize.X, rootLocalSize.Y) * 0.5 - ORBIT_MARGIN
    )
    self.OutScreenPnl.Slot:SetPosition({
        X = centerX + outwardX * orbitRadius,
        Y = centerY + outwardY * orbitRadius,
    })

    local angle = math.deg(atan2(outwardY, outwardX)) + DIRECTION_OFFSET_DEGREES
    setArrowTransform(self, angle)
end

-- 播放组件实例配置的本地事件。空引用表示该提示静音。
local function playSound(self, name)
    local event = self.ArrowComponent[name]
    if event then return UGCSoundManagerSystem.PlaySound2D(event) end
end

-- 停止正在播放的发现音并释放句柄。
local function stopDetectionSound(self)
    if self.DetectionSoundId and self.DetectionSoundId ~= 0 then
        UGCSoundManagerSystem.StopSoundByID(self.DetectionSoundId)
    end
    self.DetectionSoundId = nil
end

-- 离开侦测范围后缩回红色部分，画面推进时沿用最近的同步进度。
function WBP_HTEnemyArrow:RetreatProgress()
    local player = getPlayer(self)
    if not player then
        self.ProgressLastTime = nil
        return
    end
    local now = UGCGameSystem.GetTimeSeconds(player)
    local delta = self.ProgressLastTime and math.max(0, now - self.ProgressLastTime) or 0
    self.ProgressLastTime = now
    if not self.WasLocked and not self.WasDetecting and self.FillProgress > 0 then
        self.FillProgress = math.max(0, self.FillProgress - self.ArrowComponent.ProgressRetreatPerSecond * delta)
        drawProgress(self)
    end
end

-- 绑定组件及其宿主，二者在控件的展示期间保持有效。
function WBP_HTEnemyArrow:BindArrow(component, target)
    self.ArrowComponent = component
    self.TargetActor = target
end

-- 取得当前箭头的目标。
function WBP_HTEnemyArrow:GetTargetActor()
    return self.TargetActor
end

-- 刷新方位、服务器侦测比例、底色和状态切换音效。
function WBP_HTEnemyArrow:Refresh()
    -- 演出或同步销毁可能先使目标失效，再执行怪物的 EndPlay。
    if not KismetSystemLibrary.IsValid(self.TargetActor) then
        self:SetVisibility(ESlateVisibility.Collapsed)
        return
    end
    local distance = tonumber(getDistanceToPlayer(self))
    if not finite(distance) then
        self:SetVisibility(ESlateVisibility.Collapsed)
        stopDetectionSound(self)
        self.WasDetecting = false
        self.WasLocked = false
        return
    end

    local source = self.ArrowComponent
    local detected, locked, progress = source:ReadDetection(getPlayer(self))
    local baseTier
    if distance <= source.NearDistanceCm then
        baseTier = 'near'
    elseif distance <= source.FarDistanceCm then
        baseTier = 'far'
    end
    if locked and not self.WasLocked then playSound(self, 'LockSound') end
    if detected and not locked and not self.WasDetecting then
        self.DetectionSoundId = playSound(self, 'DetectionSound')
    elseif (not detected or locked) and self.WasDetecting then
        stopDetectionSound(self)
    end
    self.WasDetecting = detected and not locked
    self.WasLocked = locked
    if detected or locked then
        self.FillProgress = progress
    elseif source.ProgressRetreatPerSecond <= 0 or source.ProgressRefreshInterval <= 0 then
        self.FillProgress = 0
    end
    drawProgress(self)
    local showDetectionColor = detected
        or locked
        or self.FillProgress > 0
    local visibleTier = showDetectionColor and 'near' or baseTier
    self:SetVisibility(visibleTier and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
    if visibleTier then updateOrbitArrow(self) end
    applyTier(self, visibleTier)
    if visibleTier == 'far' and self.PreviousVisibleTier == nil then
        playSound(self, 'WhiteSound')
    elseif visibleTier == 'near' and self.PreviousVisibleTier == 'far' then
        playSound(self, 'NearSound')
    end
    self.PreviousVisibleTier = visibleTier
end

-- 取得此控件独有的动态材质，避免不同怪物共享同一条进度。
function WBP_HTEnemyArrow:Construct()
    self.CurrentArrowTier = nil
    self.PreviousVisibleTier = nil
    self.FillProgress = 0
    self.LastDrawnProgress = nil
    self.ProgressImage = self:GetWidgetFromName('Image_ArrowProgress')
    self.ProgressMaterial = self.ProgressImage and self.ProgressImage:GetDynamicMaterial()
    if self.ProgressMaterial then
        local sharpness = self.ProgressMaterial:K2_GetScalarParameterValue('EdgeSharpness')
        self.DissolveRange = (sharpness + 1) / 10
    else
        ugcprint('[HTArrow] Image_ArrowProgress requires the arrow progress UI material')
    end
    self.CanvasPanel_Arrow:SetRenderTransformPivot({X = 0.5, Y = 0.5})
    setArrowTransform(self, 0)
    self.InScreenPnl:SetVisibility(1)
    self.OutScreenPnl:SetVisibility(4)
    applyTier(self, 'far')
    drawProgress(self)
end

-- 释放本控件独享的声音和材质引用。刷新计时器由组件统一收回。
function WBP_HTEnemyArrow:Destruct()
    stopDetectionSound(self)
    self.ArrowComponent = nil
    self.ProgressMaterial = nil
    self.ProgressImage = nil
    self.ProgressLastTime = nil
    self.TargetActor = nil
end

return WBP_HTEnemyArrow
