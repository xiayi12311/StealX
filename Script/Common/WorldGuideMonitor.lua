-- 客户端会话独立计时。外层统计包含嵌套调用，各项不能相加当作总帧耗时。
local Monitor = {}
local interval = 5

function Monitor.Record(stat,started,finished)
    local elapsed = ((finished or stat.clock())-started)*1000
    stat.count,stat.total = stat.count+1,stat.total+elapsed
    -- 相同读数合并，汇总时只对不同的耗时排序。
    local bins = stat.bins
    if not bins then bins = {} stat.bins = bins end
    bins[elapsed] = (bins[elapsed] or 0)+1
end

-- 仅本模块使用。按样本数向上取整，读取当前窗口第 90 百分位。
function Monitor.Percentile90(stat)
    local times = {}
    for elapsed in pairs(stat.bins) do times[#times+1] = elapsed end
    table.sort(times)
    local rank = math.ceil(stat.count*0.9)
    for _,elapsed in ipairs(times) do
        rank = rank-stat.bins[elapsed]
        if rank <= 0 then return elapsed end
    end
end

-- 仅本模块使用。计时器在开启监控后按会话绑定。
function Monitor.Clock(context)
    local timer = GameplayStatics or UE.UGameplayStatics or UE.GameplayStatics
    if not timer then
        timer = UGCObjectUtility.GetClassDefaultObject(UGCObjectUtility.FindClass("GameplayStatics"))
    end
    return function()
        local seconds,fraction = timer.GetAccurateRealTime(context,0,0)
        return seconds+fraction
    end
end

-- 同一客户端按局共享请求。首条路线可能早于新手管理器启动。
function Monitor.StartPreload(context,firstRoute)
    if UGCGameSystem.IsServer() then return end
    local function enabled(route)
        return UE.IsValid(route) and route.bEnableGuideMonitor and route.bMonitorGuideLoad
    end
    if firstRoute then
        if not enabled(firstRoute) then return end
    elseif not (enabled(context.EntryRoute) or enabled(context.TreasureRoute) or enabled(context.ReturnRoute)) then
        return
    end
    local clock = Monitor.Clock(context)
    local started = clock()
    return function(result)
        if not UE.IsValid(context) then return end
        ugcprint(string.format("[WorldGuidePreload] shared result=%s wait_ms=%.4f source=%s",
            result,(clock()-started)*1000,firstRoute and "route" or "manager"))
    end
end

function Monitor.New(s)
    local route = s.route
    if route.bEnableGuideMonitor ~= true then return nil end
    local clock = Monitor.Clock(route)
    local profile = {id=tostring(route.RegisteredGuideId or route.GuideId),run=s.runId}
    local function add(name,bEnabled)
        if bEnabled == false then return end
        local stat = {name=name,count=0,total=0,cached=0,clock=clock,Record=Monitor.Record}
        profile[name],profile[#profile+1] = stat,stat
    end
    add("join",route.bMonitorGuideJoin)
    if route.bCheckJoinObstacle then add("trace",route.bMonitorGuideTrace) end
    add("build",route.bMonitorGuidePath)
    add("nodes",route.bMonitorGuideNodes==true)
    add("edges",route.bMonitorGuideEdges==true)
    add("links",route.bMonitorGuideLinks==true)
    add("index",route.bMonitorGuideIndex==true)
    add("costs",route.bMonitorGuideCosts==true)
    add("surfaceRead",route.bMonitorGuideSurface==true)
    add("load",route.bMonitorGuideLoad==true)
    add("spawn",route.bMonitorGuideSpawn==true)
    add("pool",route.bMonitorGuidePool==true)
    add("bind",route.bMonitorGuidePool==true)
    if route.GoalJoinMode == "Auto" then add("exits",route.bMonitorGuidePath) end
    add("path",route.bMonitorGuidePath)
    add("ground",route.bMonitorGuideGround)
    add("draw",route.bMonitorGuideDraw)
    add("sample",route.bMonitorGuideSample==true)
    add("pose",route.bMonitorGuidePose==true)
    add("commit",route.bMonitorGuideUpdate==true)
    add("visibility",route.bMonitorGuideUpdate==true)
    if #profile == 0 then return nil end
    profile.nextReport = UGCGameSystem.GetTimeSeconds(s.pawn)+interval
    return profile
end

-- 包装最多返回两个值的计时环节。保留第二返回值中的失败原因。
function Monitor.Measure(stat,fn,...)
    if not stat then return fn(...) end
    local started = stat.clock()
    local value,reason = fn(...)
    stat:Record(started)
    return value,reason
end

-- 借用现有引导刷新，不另开定时器。结束时仅输出尚未汇总的样本。
function Monitor.Flush(profile,now,reason)
    if now then
        profile.nextReport = profile.nextReport or now+interval
        if now < profile.nextReport then return end
        profile.nextReport = now+interval
    else
        profile.nextReport = nil
    end
    local lines = {}
    for _,stat in ipairs(profile) do
        if stat.count > 0 then
            lines[#lines+1] = string.format("%s(n=%d avg_ms=%.4f p90_ms=%.4f)",
                stat.name,stat.count,stat.total/stat.count,Monitor.Percentile90(stat))
            stat.count,stat.total,stat.bins,stat.cached = 0,0,nil,0
        end
    end
    if #lines > 0 then
        ugcprint(string.format("[WorldGuidePerf] route=%s run=%s %s %s",profile.id,tostring(profile.run),
            reason or (now and "window" or "end"),table.concat(lines," ")))
    end
end

return Monitor
