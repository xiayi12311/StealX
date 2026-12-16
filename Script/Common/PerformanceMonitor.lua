-- 每个业务实例独立持有指标。调用方选择整函数和汇总时机，不注册 Tick 或定时器。
-- UGCGameState 只加载类，New 为每个调用方创建独立的统计数据。
PerformanceMonitor = {}
PerformanceMonitor.__index = PerformanceMonitor

-- 供装饰器和跨帧等待共用。构造时解析一次计时接口，时钟返回秒。
function PerformanceMonitor.Clock(context)
    local timer = GameplayStatics or UE.UGameplayStatics or UE.GameplayStatics
    if not timer then
        timer = UGCObjectUtility.GetClassDefaultObject(UGCObjectUtility.FindClass("GameplayStatics"))
    end
    return function()
        local seconds,fraction = timer.GetAccurateRealTime(context,0,0)
        return seconds+fraction
    end
end

function PerformanceMonitor.New(context,config)
    if not config.bEnabled or UGCGameSystem.IsDebug() ~= true then return end
    local metrics,order = {},{}
    for name,bEnabled in pairs(config.metrics) do
        if bEnabled then
            local stat = {name=name,count=0,total=0,seq=0}
            metrics[name],order[#order+1] = stat,stat
        end
    end
    if #order==0 then return end
    table.sort(order,function(a,b) return a.name<b.name end)
    local interval = config.interval or 5
    local now = config.now or (config.timeContext and UGCGameSystem.GetTimeSeconds(config.timeContext))
    return setmetatable({
        module=config.module, target=config.target, run=config.run, metrics=metrics, order=order,
        side=UGCGameSystem.IsServer() and "server" or "client", clock=PerformanceMonitor.Clock(context),
        interval=interval, nextReport=now and now+interval, counts={}
    },PerformanceMonitor)
end

-- 仅供本模块使用。以毫秒累计原始样本，每个窗口结束后释放。
function PerformanceMonitor.Sample(stat,seconds)
    local ms = math.max(0,seconds*1000)
    stat.count,stat.total = stat.count+1,stat.total+ms
    stat.max = math.max(stat.max or ms,ms)
    local bins = stat.bins
    if not bins then bins = {} stat.bins = bins end
    bins[ms] = (bins[ms] or 0)+1
end

-- 仅供本模块使用。尾部可变参数保留原函数所有返回值，包括末尾 nil 和零返回值。
function PerformanceMonitor.ReturnValues(self,stat,started,...)
    if self.clock then PerformanceMonitor.Sample(stat,self.clock()-started) end
    return ...
end

function PerformanceMonitor.Bind(instance,name,fn)
    local stat = instance and instance.metrics[name]
    if not stat or not instance.clock then return fn end
    return function(...)
        if not instance.clock then return fn(...) end
        local started = instance.clock()
        return PerformanceMonitor.ReturnValues(instance,stat,started,fn(...))
    end
end

-- 已有的异步等待或工作帧时长，单位为秒。
function PerformanceMonitor:Record(name,seconds)
    local stat = self.metrics[name]
    if self.clock and stat then PerformanceMonitor.Sample(stat,seconds) end
end

function PerformanceMonitor:AddCount(name,amount)
    if self.clock then self.counts[name] = (self.counts[name] or 0)+(amount or 1) end
end

-- 仅供本模块使用。按最近秩计算当前窗口的分位数。
function PerformanceMonitor.Percentiles(stat)
    local times = {}
    for ms in pairs(stat.bins) do times[#times+1] = ms end
    table.sort(times)
    local rank90,rank95 = math.ceil(stat.count*0.90),math.ceil(stat.count*0.95)
    local n,p90 = 0,nil
    for _,ms in ipairs(times) do
        n = n+stat.bins[ms]
        if not p90 and n>=rank90 then p90=ms end
        if n>=rank95 then return p90,ms end
    end
end

function PerformanceMonitor:Flush()
    if not self.clock then return end
    self.nextReport = nil
    local fields = string.format("module=%s side=%s",self.module,self.side)
    local tag = string.format("target=%s run=%s",tostring(self.target or "none"):gsub("[^%w_.%-]","_"),tostring(self.run or 0))
    if self.operation then tag=tag.." operation="..tostring(self.operation) end
    for _,stat in ipairs(self.order) do
        if stat.count>0 then
            local p90,p95 = PerformanceMonitor.Percentiles(stat)
            stat.seq = stat.seq+1
            ugcprint(string.format("[OLA] type=perf %s metric=%s %s seq=%d n=%d sum_ms=%.4f p90_ms=%.4f p95_ms=%.4f max_ms=%.4f",
                fields,stat.name,tag,stat.seq,stat.count,stat.total,p90,p95,stat.max))
            stat.count,stat.total,stat.bins,stat.max = 0,0,nil,nil
        end
    end
    for name,n in pairs(self.counts) do
        ugcprint(string.format("[OLA] type=event %s event=count %s counter=%s value=%d",fields,tag,name,n))
        self.counts[name] = nil
    end
end

function PerformanceMonitor:TryFlush(now)
    if not self.clock then return end
    self.nextReport = self.nextReport or now+self.interval
    if now>=self.nextReport then
        self:Flush()
        self.nextReport = now+self.interval
    end
end

function PerformanceMonitor:Destroy()
    if not self.clock then return end
    self:Flush()
    self.clock = nil
end

return PerformanceMonitor
