local PlayerJoinManager = {}
local RequestLifetime = 30 * 60
local ExitDelay = 5

-- 单队伍模式，每局独立持有一个未完成名额。
function PlayerJoinManager.Start(Owner, Capacity)
    if not UGCGameSystem.IsServer() then return end
    local Game = UGCGameSystem
    local Messages = UGCGenericMessageSystem.Messages.UGC
    local Reasons = UGCGameSystem.EApplyPlayerJoinStoppedReason
    local Closed, Pending = false, false
    local UpdateTimer, ExpiryTimer

    local Cleanup = {}

    local function Release(Action)
        local Ok, Err = pcall(Action)
        if not Ok then ugcprint("[PlayerJoin] cleanup failed: " .. tostring(Err)) end
    end

    local function Close()
        if Closed then return end
        Closed = true
        -- 单项解绑失败也要继续释放其余资源。
        for i = #Cleanup, 1, -1 do Release(Cleanup[i]) end
        Cleanup = {}
        if UpdateTimer then Release(function() UGCTimerUtility.RemoveLuaTimer(UpdateTimer) end) end
        if ExpiryTimer then Release(function() UGCTimerUtility.RemoveLuaTimer(ExpiryTimer) end) end
        if Pending then Release(function() Game.StopPlayerJoin() end) end
    end

    local function Guard(Action)
        return function(...)
            if Closed then return end
            local Ok, Err = pcall(Action, ...)
            if not Ok then
                Close()
                ugcprint("[PlayerJoin] disabled for this match: " .. tostring(Err))
            end
        end
    end

    local function Once(Delay, Action)
        return assert(UGCTimerUtility.CreateLuaTimer(Delay, Guard(Action), false), "timer unavailable")
    end

    local function ClearRequest()
        Pending = false
        if ExpiryTimer then
            UGCTimerUtility.RemoveLuaTimer(ExpiryTimer)
            ExpiryTimer = nil
        end
    end

    local Schedule
    local function OnExpired()
        ExpiryTimer = nil
        Pending = false
        Game.StopPlayerJoin()
        Schedule()
    end

    local function Update()
        UpdateTimer = nil
        local Count = Game.GetPlayerNum(true)
        if Count <= 0 or Count >= Capacity then
            if Pending then
                ClearRequest()
                Game.StopPlayerJoin()
            end
            return
        end
        if Pending then return end
        local Teams = UGCTeamSystem.GetTeamIDs(true)
        local TeamID = Teams and Teams[1]
        if not TeamID then return end

        ExpiryTimer = Once(RequestLifetime, OnExpired)
        ugcprint("[PlayerJoin] request 1, team=" .. TeamID .. ", players=" .. Count .. "/" .. Capacity)
        Pending = true
        Game.ApplyPlayerJoinLimitCount({ [TeamID] = 1 })
    end

    -- 合并同帧的进场、成功和停止通知，退出时等旧控制器释放。
    Schedule = function(Delay)
        if Closed then return end
        if UpdateTimer then
            if not Delay then return end
            UGCTimerUtility.RemoveLuaTimer(UpdateTimer)
        end
        UpdateTimer = Once(Delay or 0, Update)
    end

    local function OnSucceeded()
        if not Pending then return end
        ClearRequest()
        Schedule()
    end

    local function OnStopped(_, Reason)
        -- 达到申请数时只由成功回调接续，迟到的停止通知不能清掉下一笔。
        if not Pending or Reason == Reasons.Manual or Reason == Reasons.SpecifiedPlayerCount then return end
        ClearRequest()
        ugcprint("[PlayerJoin] stopped, reason=" .. tostring(Reason))
        if Reason ~= Reasons.MaxPlayerCount then Close() end
    end

    local function Bind(Delegate, Action)
        local Callback = Guard(Action)
        Delegate:Add(Callback, Owner)
        Cleanup[#Cleanup + 1] = function() Delegate:Remove(Callback, Owner) end
    end

    local function Listen(Message, Action)
        UGCGenericMessageSystem.ListenGlobalMessage(Owner, Message, Owner, Guard(Action))
        Cleanup[#Cleanup + 1] = function() UGCGenericMessageSystem.UnListenMessage(Owner, Message) end
    end

    local function OnChanged()
        Schedule()
    end

    local function Initialize()
        assert(Reasons and Reasons.MaxPlayerCount and Reasons.Manual and Reasons.SpecifiedPlayerCount,
            "missing player join reasons")
        Bind(Game.ApplyPlayerJoinSucceededDelegate, OnSucceeded)
        Bind(Game.ApplyPlayerJoinStoppedDelegate, OnStopped)
        Listen(Messages.Game.GameStart, OnChanged)
        Listen(Messages.Game.GameEnd, Close)
        Listen(Messages.Player.PlayerEnter, OnChanged)
        Listen(Messages.Player.PlayerExit, function() Schedule(ExitDelay) end)
        Game.OpenPlayerJoin()
        Schedule()
    end

    Guard(Initialize)()
    return Close
end

return PlayerJoinManager
