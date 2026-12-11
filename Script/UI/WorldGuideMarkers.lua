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

-- 构造脚本每个采样写入两个向量，第一项为边序号、沿边比例和世界高度，第二项为法线。
-- 图缓存和客户端共用世界坐标。特殊边以及未保存采样的路线沿用节点高度。
function WorldGuideMarkers.ReadSurface(graph,route)
    local data = route.BakedGuideSamples
    if not data or (route.bSnapToGround==false and route.bAlignToGround==false) then return end
    for i=1,data:Num()-1,2 do
        local row,n = data:Get(i),data:Get(i+1)
        local edge = graph.edges[row.X+1]
        if edge and edge.kind=="Walk" and edge.invXYSq and row.Y>=0 and row.Y<=1 then
            if row.Y==0 then edge.surface={} end
            local list = edge.surface
            if list then
                local z = graph.nodes[edge.from].Z+edge.dz*row.Y
                local bUsable = n.Z>0.1 and math.abs(row.Z-z)<=math.max(1,route.HeightTolerance or 100)
                list[#list+1] = {z=bUsable and row.Z or z,nx=bUsable and n.X or 0,
                    ny=bUsable and n.Y or 0,nz=bUsable and n.Z or 1,t=row.Y}
            end
        end
    end
end

-- 每条边等距采样，直接定位左右采样点。偏离原路的动态首段保留自身的高度。
function WorldGuideMarkers.Surface(sample,hit)
    local p,edge = sample.point,sample.edge
    hit.floor,hit.nx,hit.ny,hit.nz = p.Z,0,0,1
    local list = edge and edge.surface
    if not list or #list<2 or list[#list].t~=1 then return false end
    local x,y = p.X-edge.ax,p.Y-edge.ay
    local t = (x*edge.dx+y*edge.dy)*edge.invXYSq
    if t<0 or t>1 then return false end
    if not sample.bFixed then
        local dx,dy = x-t*edge.dx,y-t*edge.dy
        if dx*dx+dy*dy>2500 or math.abs(p.Z-edge.az-t*edge.dz)>50 then return false end
    end
    local at = t*(#list-1)
    local i = math.min(math.floor(at)+1,#list-1)
    local a,b,f = list[i],list[i+1],at-i+1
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
    session.visibleCount,session.bakedCount = 0,0
    session.materialSource,session.sharedMaterial,session.bBrushReady,session.markerResource = nil,nil,nil,nil
end

-- UI 材质与普通贴图互斥。材质就绪前所有标记保持隐藏，沿用路线的刷新定时器重试。
function WorldGuideMarkers.BindSource(s)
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

-- 只在首次需要显示时创建池。材质模式不会读取 PathTexture 或用其尺寸计算缩放。
function WorldGuideMarkers.EnsureDisplay(session,feet)
    if UE.IsValid(session.actor) then
        if session.materialSource then return WorldGuideMarkers.BindSource(session) end
        if not session.markerResource then return false,"missing_ui_source" end
        return true
    end
    local hasMaterial = UE.IsValid(session.route.PathMaterial)
    local texture
    if not hasMaterial then
        texture = session.route.PathTexture
        if not UE.IsValid(texture) then return false,"missing_path_texture" end
    end
    local class = UGCObjectUtility.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(displayPath))
    if not UE.IsValid(class) then return false,"missing_display_class" end
    local controller = session.controller
    local actor = UGCActorComponentUtility.SpawnActor(controller,class,Vector.New(feet.X,feet.Y,feet.Z),
        Rotator.New(0,0,0),Vector.New(1,1,1),controller)
    if not UE.IsValid(actor) then return false,"could_not_spawn_display" end
    local markers = {actor.MarkerTemplate}
    if not UE.IsValid(markers[1]) then
        UGCActorComponentUtility.DestroyActor(actor)
        return false,"missing_marker_template"
    end
    local material = markers[1]:CreateDynamicMaterialInstance(0,nil)
    if not UE.IsValid(material) then
        UGCActorComponentUtility.DestroyActor(actor)
        return false,"missing_marker_material"
    end
    for i=2,session.layout.maxCount do
        local marker = actor["PathMarker"..i]
        if not UE.IsValid(marker) then break end
        marker:SetMaterial(0,material)
        markers[i] = marker
    end
    session.actor,session.markers,session.markerPoses,session.visibleCount = actor,markers,{},0
    local source = actor.GuideMaterialSource
    local size = session.layout.size/100
    if hasMaterial then
        session.markerScale = Vector.New(size,size,1)
        session.sharedMaterial,session.materialSource = material,source
        return WorldGuideMarkers.BindSource(session)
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
    session.markers[index]:K2_SetWorldTransform(transform,false,nil,true)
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
    for i=previous+1,count do session.markers[i]:SetHiddenInGame(false,false) end
    for i=count+1,previous do session.markers[i]:SetHiddenInGame(true,false) end
    session.visibleCount = count
    if count == 0 and not reason and #samples > 0 then reason = "outside_display_radius" end
    return count,reason
end

return WorldGuideMarkers
