-- 本地地面标记。引导的启动、暂停、跨层和完成由 WorldGuideDisplay 管理。
local WorldGuideMarkers = {}
local displayPath = "Asset/Blueprint/WorldGuide/BP_WorldGuideDisplay.BP_WorldGuideDisplay_C"
local maxPoolSize = 40

-- 进场时读取一次。自动间距由蓝图构造脚本随尺寸更新，手动正值优先。
function WorldGuideMarkers.ReadMarkerLayout(route)
    local size = math.max(1, tonumber(route.MarkerSizeCm) or 150)
    local spacing = tonumber(route.ManualSpacingCm) or 0
    if spacing <= 0 then
        spacing = tonumber(route.AutoSpacingCm) or 0
        if spacing < 50 then spacing = math.max(50,size) end
    end
    local yaw = math.rad(tonumber(route.MarkerYawOffset) or 90)
    return {
        size=size, spacing=spacing, lift=tonumber(route.MarkerLiftCm) or 50,
        maxCount=math.min(maxPoolSize,math.max(1,math.floor(tonumber(route.MaxMarkerCount) or maxPoolSize))),
        cosYaw=math.cos(yaw), sinYaw=math.sin(yaw),
        bSnap=route.bSnapToGround ~= false, bAlign=route.bAlignToGround ~= false,
    }
end

function WorldGuideMarkers.GetFeet(pawn)
    local p, capsule = pawn:K2_GetActorLocation(), pawn.CapsuleComponent
    local height = UE.IsValid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 88
    return {X=p.X,Y=p.Y,Z=p.Z-height}
end

-- 构造脚本按边连续写入等距采样，每个采样由位置记录和法线两个向量组成。
-- 启动时只取组首、第二点和组尾，避免逐个复制整条路线的向量。
function WorldGuideMarkers.ReadSurface(graph,route)
    local data = route.BakedGuideSamples
    if not data or (route.bSnapToGround==false and route.bAlignToGround==false) then return end
    local rows = {}
    for i,edge in ipairs(graph.edges) do
        if not edge.bReverse then rows[edge.row or i]=edge end
    end
    local tolerance = math.max(1,route.HeightTolerance or 100)
    local size = data:Num()
    local first = 1
    while first+3<=size do
        local start = data:Get(first)
        local row = start.X
        local edge = rows[row+1]
        local last
        if start.Y==0 then
            local second = data:Get(first+2)
            local step = second.Y
            if second.X==row and step>0 and step<=1 then
                local endIndex = first+2*math.floor(1/step+0.5)
                if endIndex+1<=size then
                    local finish = data:Get(endIndex)
                    if finish.X==row and finish.Y==1 then last=endIndex end
                end
            end
            -- 旧缓存的步长可能有舍入误差。只在估计失配时顺序查找本行终点。
            if not last then
                for j=first+2,size-1,2 do
                    local point = data:Get(j)
                    if point.X~=row or point.Y==0 then break end
                    if point.Y==1 then last=j break end
                end
            end
        end
        if last and edge and edge.kind=="Walk" and edge.invXYSq then
            edge.surface = {route=route,first=first,steps=(last-first)/2,row=row,
                az=edge.az,dz=edge.dz,tolerance=tolerance}
        end
        first = (last or first)+2
    end
    for _,edge in ipairs(graph.edges) do
        if edge.bReverse then edge.surface=rows[edge.row].surface end
    end
end

-- 仅本模块使用。只缓存实际绘制用到的高度和法线。反向边按正向边的比例共用结果。
function WorldGuideMarkers.ReadPoint(list,data,index)
    local at = list.first+2*(index-1)
    local point,normal = data:Get(at),data:Get(at+1)
    local t,z,nz = point.Y,point.Z,normal.Z
    if point.X~=list.row or t<0 or t>1 then return nil end
    local expected = list.az+list.dz*t
    local value
    if nz>0.1 and math.abs(z-expected)<=list.tolerance then
        value = {z=z,nx=normal.X,ny=normal.Y,nz=nz}
    else
        value = {z=expected,nx=0,ny=0,nz=1}
    end
    list[index] = value
    return value
end

-- 每条边等距采样，直接定位左右采样点。偏离原路的动态首段保留自身的高度。
function WorldGuideMarkers.Surface(sample,hit)
    local p,edge = sample.point,sample.edge
    hit.floor,hit.nx,hit.ny,hit.nz = p.Z,0,0,1
    local list = edge and edge.surface
    if not list then return false end
    local x,y = p.X-edge.ax,p.Y-edge.ay
    local t = (x*edge.dx+y*edge.dy)*edge.invXYSq
    if t<0 or t>1 then return false end
    if not sample.bFixed then
        local dx,dy = x-t*edge.dx,y-t*edge.dy
        if dx*dx+dy*dy>2500 or math.abs(p.Z-edge.az-t*edge.dz)>50 then return false end
    end
    if edge.bReverse then t=1-t end
    local at = t*list.steps
    local i = math.min(math.floor(at)+1,list.steps)
    local a,b,f = list[i],list[i+1],at-i+1
    if not a or not b then
        local data = list.route.BakedGuideSamples
        if not data or data:Num()<list.first+2*i+1 then return false end
        a = a or WorldGuideMarkers.ReadPoint(list,data,i)
        b = b or WorldGuideMarkers.ReadPoint(list,data,i+1)
        if not a or not b then return false end
    end
    hit.floor = a.z+(b.z-a.z)*f
    local nx,ny,nz = a.nx+(b.nx-a.nx)*f,a.ny+(b.ny-a.ny)*f,a.nz+(b.nz-a.nz)*f
    local lenSq = nx*nx+ny*ny+nz*nz
    if math.abs(lenSq-1)>0.0001 then
        local inv = 1/math.sqrt(lenSq)
        nx,ny,nz = nx*inv,ny*inv,nz*inv
    end
    hit.nx,hit.ny,hit.nz = nx,ny,nz
    return true
end

-- 显示生命周期与任务生命周期分开。暂停时可释放整个池，保留角色、路线和进度。
function WorldGuideMarkers.Release(session)
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(session.actor) then UGCActorComponentUtility.DestroyActor(session.actor) end
    session.actor,session.markers,session.markerScale,session.markerPoses = nil,nil,nil,nil
    session.lastDraw = nil
    session.visibleCount,session.bakedCount = 0,0
    session.materialSource,session.sharedMaterial,session.bBrushReady,session.markerResource = nil,nil,nil,nil
end

-- 仅本模块使用。UI 材质与普通贴图互斥。材质就绪前所有标记保持隐藏，沿用路线的刷新定时器重试。
function WorldGuideMarkers.ApplyBrush(s)
    local source = s.materialSource
    if not UE.IsValid(source) then return false,"missing_ui_source" end
    if not s.bBrushReady then
        local widget = source:GetUserWidgetObject()
        if not UE.IsValid(widget) or not UE.IsValid(widget.GuideImage) then return false,"waiting_for_ui" end
        widget.GuideImage:SetBrushFromMaterial(s.route.PathMaterial)
        source:RequestRedraw()
        s.bBrushReady = true
    end
    local target = source:GetRenderTarget()
    if not UE.IsValid(target) then return false,"waiting_for_ui" end
    s.sharedMaterial:SetTextureParameterValue("SlateUI",target)
    s.materialSource = nil
    s.markerResource = "ui"
    return true
end

-- 仅本模块使用。每次 UI 绑定尝试单独计时，不含等待渲染目标的帧间间隔。
function WorldGuideMarkers.BindSource(s)
    local stat = s.monitor and s.monitor.bind
    local started = stat and stat.clock()
    local bReady,reason = WorldGuideMarkers.ApplyBrush(s)
    if stat then stat:Record(started) end
    return bReady,reason
end

-- 仅本模块使用。回调、拒绝和超时只结算其中一次。
function WorldGuideMarkers.FinishPreload(request,result)
    request.deadline = nil
    if request.report then
        request.report(result)
        request.report = nil
    end
end

-- 回调只处理本次请求，不在切线或结束后创建实例。
function WorldGuideMarkers.PreloadDisplay(context,report)
    if UGCGameSystem.IsServer() then return end
    local request = {deadline=UGCGameSystem.GetTimeSeconds(context)+1,report=report}
    local path = UGCGameSystem.GetUGCResourcesFullPath(displayPath)
    local bAccepted = UGCObjectUtility.AsyncLoadClass(path,function(class)
        if not request.deadline then return end
        if UE.IsValid(class) then request.class = class end
        WorldGuideMarkers.FinishPreload(request,request.class and "ready" or "failed")
    end,nil)
    if not bAccepted and request.deadline then WorldGuideMarkers.FinishPreload(request,"rejected") end
    return request
end

-- 只在首次需要显示时创建池。材质模式不会读取 PathTexture 或用其尺寸计算缩放。
function WorldGuideMarkers.EnsureDisplay(session,feet)
    if UE.IsValid(session.actor) then
        if session.materialSource then return WorldGuideMarkers.BindSource(session) end
        if not session.markerResource then return false,"missing_ui_source" end
        return true
    end
    local bHasMaterial = UE.IsValid(session.route.PathMaterial)
    local texture
    if not bHasMaterial then
        texture = session.route.PathTexture
        if not UE.IsValid(texture) then return false,"missing_path_texture" end
    end
    local request = session.game and session.game.WorldGuideDisplayLoad
    if request and request.deadline and UGCGameSystem.GetTimeSeconds(session.route)<request.deadline then
        return false,"waiting_for_display_class"
    end
    local class = request and request.class
    if not UE.IsValid(class) then
        -- 请求被拒绝、超时或缓存失效时沿用原来的加载方式。晚到的回调不能覆盖结果。
        if request and request.deadline then WorldGuideMarkers.FinishPreload(request,"timeout") end
        local load = session.monitor and session.monitor.load
        local started = load and load.clock()
        class = UGCObjectUtility.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(displayPath))
        if load then load:Record(started) end
        if not UE.IsValid(class) then return false,"missing_display_class" end
        if request then request.class = class end
    end
    local controller = session.controller
    local stat = session.monitor and session.monitor.spawn
    local started = stat and stat.clock()
    local actor = UGCActorComponentUtility.SpawnActor(controller,class,Vector.New(feet.X,feet.Y,feet.Z),
        Rotator.New(0,0,0),Vector.New(1,1,1),controller)
    if stat then stat:Record(started) end
    if not UE.IsValid(actor) then return false,"could_not_spawn_display" end
    stat = session.monitor and session.monitor.pool
    started = stat and stat.clock()
    local bReady,reason = WorldGuideMarkers.SetupPool(session,actor,bHasMaterial,texture)
    if stat then stat:Record(started) end
    if not bReady then
        UGCActorComponentUtility.DestroyActor(actor)
        actor = nil
        return false,reason
    end
    if bHasMaterial then return WorldGuideMarkers.BindSource(session) end
    return true
end

-- 仅本模块使用。初始化标记组件及共享动态材质，UI 绑定单独计时。
function WorldGuideMarkers.SetupPool(session,actor,bHasMaterial,texture)
    local markers = {actor.MarkerTemplate}
    if not UE.IsValid(markers[1]) then return false,"missing_marker_template" end
    local material = markers[1]:CreateDynamicMaterialInstance(0,nil)
    if not UE.IsValid(material) then return false,"missing_marker_material" end
    for i=2,session.layout.maxCount do
        local marker = actor["PathMarker"..i]
        if not UE.IsValid(marker) then break end
        marker:SetMaterial(0,material)
        markers[i] = marker
    end
    session.actor,session.markers,session.markerPoses,session.visibleCount = actor,markers,{},0
    local source = actor.GuideMaterialSource
    local size = session.layout.size/100
    if bHasMaterial then
        session.markerScale = Vector.New(size,size,1)
        session.sharedMaterial,session.materialSource = material,source
        return true
    end
    if UE.IsValid(source) then source:SetVisibility(false,false) end
    local width,height = math.max(1,texture:Blueprint_GetSizeX()),math.max(1,texture:Blueprint_GetSizeY())
    local scale = size/math.max(width,height)
    session.markerScale = Vector.New(width*scale,height*scale,1)
    material:SetTextureParameterValue("SlateUI",texture)
    session.markerResource = "texture"
    return true
end

-- 仅本模块使用。静止时跳过 UE 变换和组件更新。沿有效地面法线抬高，跟坡倾斜独立控制。
function WorldGuideMarkers.Place(session,index,sample,hit,x,y,z)
    local pose = session.markerPoses[index]
    local dx,dy = sample.x,sample.y
    if pose and pose.x == x and pose.y == y and pose.z == z and pose.dx == dx and pose.dy == dy
        and pose.nx == hit.nx and pose.ny == hit.ny and pose.nz == hit.nz then return end
    local monitor = session.monitor
    local calc,commit = monitor and monitor.pose,monitor and monitor.commit
    local started = calc and calc.clock()
    local layout = session.layout
    local rotation
    if layout.bAlign and hit.nz < 0.99999 then
        -- 先取对应的坡面切向，再绕法线做素材偏航，避免斜坡上水平旋转后投影造成偏向。
        local nx,ny,nz = hit.nx,hit.ny,hit.nz
        local dz = -(dx*nx+dy*ny)/nz
        local forward = Vector.New(dx*layout.cosYaw+(ny*dz-nz*dy)*layout.sinYaw,
            dy*layout.cosYaw+(nz*dx-nx*dz)*layout.sinYaw,
            dz*layout.cosYaw+(nx*dy-ny*dx)*layout.sinYaw)
        rotation = UGCMathUtility.MakeRotFromZX(Vector.New(nx,ny,nz),forward)
    else
        rotation = UGCMathUtility.MakeRotFromX(Vector.New(dx*layout.cosYaw-dy*layout.sinYaw,
            dx*layout.sinYaw+dy*layout.cosYaw,0))
    end
    local transform = UGCMathUtility.MakeTransform(Vector.New(x,y,z),rotation,session.markerScale)
    -- 两段共享一个时钟读数，统计表更新放在提交计时结束之后。
    local timing = calc or commit
    local boundary = timing and timing.clock()
    session.markers[index]:K2_SetWorldTransform(transform,false,nil,true)
    if commit then commit:Record(boundary) end
    if calc then calc:Record(started,boundary) end
    pose = pose or {}
    pose.x,pose.y,pose.z,pose.dx,pose.dy = x,y,z,dx,dy
    pose.nx,pose.ny,pose.nz = hit.nx,hit.ny,hit.nz
    session.markerPoses[index] = pose
end

function WorldGuideMarkers.Draw(session,samples,feet)
    if UGCGameSystem.IsServer() then return 0,"server" end
    local layout,radius = session.layout,session.displayRadius
    if radius <= 0 then
        WorldGuideMarkers.Release(session)
        return 0,"display_disabled"
    end
    if session.actor and not UE.IsValid(session.actor) then WorldGuideMarkers.Release(session) end
    local stat = session.monitor and session.monitor.ground
    local count,reason,hit = 0,nil,{}
    session.bakedCount = 0
    local radiusSq = radius*radius
    for _,sample in ipairs(samples) do
        if count>=layout.maxCount or (session.markers and count>=#session.markers) then break end
        local start = stat and stat.clock()
        if WorldGuideMarkers.Surface(sample,hit) then
            session.bakedCount = session.bakedCount+1
            if stat then stat.cached = stat.cached+1 end
        end
        if stat then stat:Record(start) end
        local p = sample.point
        local x,y = p.X+layout.lift*hit.nx,p.Y+layout.lift*hit.ny
        local z = (layout.bSnap and hit.floor or p.Z)+layout.lift*hit.nz
        local dx,dy,dz = x-feet.X,y-feet.Y,z-feet.Z
        if dx*dx+dy*dy+dz*dz <= radiusSq then
            if count == 0 then
                local bReady
                bReady,reason = WorldGuideMarkers.EnsureDisplay(session,feet)
                if not bReady then break end
            end
            count = count+1
            WorldGuideMarkers.Place(session,count,sample,hit,x,y,z)
        end
    end
    local previous = session.visibleCount or 0
    if previous ~= count then
        local visibility = session.monitor and session.monitor.visibility
        local started = visibility and visibility.clock()
        for i=previous+1,count do session.markers[i]:SetHiddenInGame(false,false) end
        for i=count+1,previous do session.markers[i]:SetHiddenInGame(true,false) end
        if visibility then visibility:Record(started) end
    end
    session.visibleCount = count
    if count == 0 and not reason and #samples > 0 then reason = "outside_display_radius" end
    return count,reason
end

return WorldGuideMarkers
