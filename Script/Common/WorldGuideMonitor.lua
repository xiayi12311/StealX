-- 客户端会话独立计时。外层统计包含嵌套调用，各项不能相加当作总帧耗时。
local Monitor = {}
local interval = 5

function Monitor.Record(stat,started)
    local elapsed = (stat.clock()-started)*1000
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

function Monitor.New(s)
    local route = s.route
    if route.bEnableGuideMonitor ~= true then return nil end
    local timer = GameplayStatics or UE.UGameplayStatics or UE.GameplayStatics
    if not timer then
        timer = UGCObjectUtility.GetClassDefaultObject(UGCObjectUtility.FindClass("GameplayStatics"))
    end
    local function clock()
        local seconds,fraction = timer.GetAccurateRealTime(route,0,0)
        return seconds+fraction
    end
    local profile = {id=tostring(route.RegisteredGuideId or route.GuideId),run=s.runId}
    local function add(name,bEnabled)
        if bEnabled == false then return end
        local stat = {name=name,count=0,total=0,cached=0,clock=clock,Record=Monitor.Record}
        profile[name],profile[#profile+1] = stat,stat
    end
    add("join",route.bMonitorGuideJoin)
    add("build",route.bMonitorGuidePath)
    if route.GoalJoinMode == "Auto" then add("exits",route.bMonitorGuidePath) end
    add("path",route.bMonitorGuidePath)
    add("ground",route.bMonitorGuideGround)
    add("draw",route.bMonitorGuideDraw)
    if #profile == 0 then return nil end
    profile.nextReport = UGCGameSystem.GetTimeSeconds(s.pawn)+interval
    return profile
end

-- 仅包装接入与选路的外层函数。保留第二返回值中的失败原因。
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
        print(string.format("[WorldGuidePerf] route=%s run=%s %s %s",profile.id,tostring(profile.run),
            reason or (now and "window" or "end"),table.concat(lines," ")))
    end
end

return Monitor
