-- 只在此处解释路线蓝图的监控开关。统计窗口由会话刷新驱动。
local Monitor = {}

-- 同一客户端按局共享请求。首条路线可能早于新手管理器启动。
function Monitor.StartPreload(context,firstRoute)
    if UGCGameSystem.IsServer() then return end
    if not UGCGameSystem.IsDebug() then return end
    local function enabled(route)
        return UE.IsValid(route) and route.bEnableGuideMonitor and route.bMonitorGuideLoad
    end
    if firstRoute then
        if not enabled(firstRoute) then return end
    elseif not (enabled(context.EntryRoute) or enabled(context.TreasureRoute) or enabled(context.ReturnRoute)) then
        return
    end
    local clock = PerformanceMonitor.Clock(context)
    local started = clock()
    return function(result)
        if not UE.IsValid(context) then return end
        local elapsed = math.max(0,(clock()-started)*1000)
        ugcprint(string.format("[OLA] type=perf module=WorldGuide side=client metric=preload_wait target=%s.%s ms=%.4f",
            firstRoute and "route" or "manager",result,elapsed))
    end
end

function Monitor.New(s)
    if UGCGameSystem.IsServer() then return end
    local route = s.route
    if route.bEnableGuideMonitor ~= true or UGCGameSystem.IsDebug() ~= true then return end
    local bBuild = route.bMonitorGuidePath ~= false or route.bMonitorGuideNodes or route.bMonitorGuideEdges
        or route.bMonitorGuideLinks or route.bMonitorGuideIndex or route.bMonitorGuideCosts or route.bMonitorGuideSurface
    local profile = PerformanceMonitor.New(route,{
        bEnabled=true, module="WorldGuide", target=route.RegisteredGuideId or route.GuideId,
        run=s.completion.runId, timeContext=s.pawn,
        metrics={
            join=route.bMonitorGuideJoin~=false, trace=route.bCheckJoinObstacle and route.bMonitorGuideTrace~=false,
            build=bBuild, path=route.bMonitorGuidePath~=false,
            exits=route.GoalJoinMode=="Auto" and route.bMonitorGuidePath~=false,
            load=route.bMonitorGuideLoad, spawn=route.bMonitorGuideSpawn, pool=route.bMonitorGuidePool,
            bind=route.bMonitorGuidePool, ground=route.bMonitorGuideGround~=false,
            draw=route.bMonitorGuideDraw~=false, sample=route.bMonitorGuideSample,
            place=route.bMonitorGuidePose or route.bMonitorGuideUpdate,
        }
    })
    -- 取消或换 Pawn 后，同一路线的完成轮次不变，新监控却会从 seq=1 开始。
    -- 首次沿用原编号，后续仅给 OLA 的 run 追加本路线的会话序号。
    if profile then
        local serial = (route.GuideMonitorSerial or 0)+1
        route.GuideMonitorSerial = serial
        if serial>1 then profile.run = s.completion.runId.."."..serial end
    end
    return profile
end

return Monitor
