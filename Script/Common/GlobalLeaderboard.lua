-- 全服榜数据接口。由调用方在 RankingListManager 加载后使用，加载本文件不会请求榜单或创建 UI。
local GlobalLeaderboard = {}
local ScoreLimit = 10000000000

-- 仅本模块使用。榜单 ID 取自 UGCRankingList，期数 0 为当期，1 为上期。
function GlobalLeaderboard.GetManager(rankID, cycle)
    if type(rankID) ~= "number" or rankID < 0 or rankID % 1 ~= 0 then return end
    if cycle ~= nil and cycle ~= 0 and cycle ~= 1 then return end
    if not UGCGamePartSystem or not UGCGamePartSystem.IsGamePartLoaded("RankingListManager") then return end
    local manager = UGCGamePartSystem.GetGamePartGlobalActor("RankingListManager")
    if manager and UE.IsValid(manager) then return manager end
end

-- 双端读取。引擎可能先返回旧缓存，刷新后再读。按返回顺序取名次，保留小值优先榜的原顺序。
-- unavailable / closed 没有可展示的数据，loading 可带旧数据，cached 允许空榜。
function GlobalLeaderboard.GetList(rankID, cycle)
    local manager = GlobalLeaderboard.GetManager(rankID, cycle)
    if not manager then return nil, "unavailable" end
    cycle = cycle or 0
    local data, bClosed = manager:GetRankListData(rankID, cycle)
    if bClosed then return nil, "closed" end

    local rows = {}
    for rank, entry in ipairs(data or {}) do
        rows[rank] = {Rank = rank, UID = entry.UID, Score = entry.Score}
    end
    if manager.GetIsRequesting and manager:GetIsRequesting(rankID, cycle) then
        return rows, "loading"
    end
    return rows, "cached"
end

-- 双端查询本局玩家。保留引擎返回的未上榜名次 -1 和实际分数，nil 表示没有数据。
function GlobalLeaderboard.GetPlayerRank(rankID, uid, cycle)
    local manager = GlobalLeaderboard.GetManager(rankID, cycle)
    if not manager or type(uid) ~= "number" or uid <= 0 then return end
    local player = manager:GetPlayerRankData(uid, rankID, cycle or 0)
    if player then return player.Rank, player.Score end
end

-- 客户端先读榜单再取展示资料。资料未到返回 nil，匿名或隐藏时不暴露原名和头像。
function GlobalLeaderboard.GetProfile(rankID, uid)
    if UGCGameSystem.IsServer() then return end
    local manager = GlobalLeaderboard.GetManager(rankID)
    if not manager or type(uid) ~= "number" or uid <= 0 then return end
    local profile = manager:GetProfileData(rankID, uid)
    if not profile or profile.UID ~= uid then return end
    if profile.IsAnonymous or profile.IsHided or not manager.GetRankListPrivacyByUID
        or manager:GetRankListPrivacyByUID(uid) ~= 0 then
        return {ShowName = "隐藏玩家", PicUrl = ""}
    end
    return {ShowName = profile.ShowName, PicUrl = profile.PicUrl}
end

-- 仅服务端。true 累加，false 覆写。返回 true 只表示已交给 GamePart，后台按批次写入。
-- 调用方须保证累计分不超上限，连续覆写的间隔须大于 GamePart 的 Update Time Interval。
function GlobalLeaderboard.UpdateScore(pc, rankID, score, bIncremental)
    if not UGCGameSystem.IsServer() then return false, "server_only" end
    if type(bIncremental) ~= "boolean" then return false, "invalid_mode" end
    if type(score) == "string" and score:match("^%d+$") then score = tonumber(score) end
    if type(score) ~= "number" or score < 0 or score > ScoreLimit or score % 1 ~= 0 then
        return false, "invalid_score"
    end
    if not pc or not UE.IsValid(pc) then return false, "invalid_player" end
    local uid = UGCGameSystem.GetUIDByPlayerController(pc)
    if type(uid) ~= "number" or uid <= 0 then return false, "invalid_player" end
    local manager = GlobalLeaderboard.GetManager(rankID)
    if not manager then return false, "unavailable" end
    manager:UpdateScore(pc, uid, rankID, score, bIncremental)
    return true
end

-- 客户端按榜单和期数订阅。onChanged(owner, kind, uid) 通知调用方重读对应数据。
-- 返回解绑函数，退出场景或切换榜单时调用。未就绪返回 nil，由调用方在 GamePart 加载后重试。
function GlobalLeaderboard.Subscribe(owner, rankID, cycle, onChanged)
    if UGCGameSystem.IsServer() then return end
    if not owner or not UE.IsValid(owner) or type(onChanged) ~= "function" then return end
    local manager = GlobalLeaderboard.GetManager(rankID, cycle)
    if not manager then return end
    local list = manager.ShowRankDataChangeDelegate
    local profile = manager.ProfileDataChangeDelegate
    -- 商店模板与本机 LuaHelper 对个人排名委托的命名不同。
    local player = manager.ShowPlayerRankDataChangeDelegate or manager.PlayerRankDataChangeDelegate
    if not list or not profile or not player then return end
    cycle = cycle or 0

    local function OnList(self, id, period)
        if id == rankID and period == cycle then onChanged(self, "list") end
    end
    local function OnPlayer(self, id, period, uid)
        if id == rankID and period == cycle then onChanged(self, "player", uid) end
    end
    local function OnProfile(self, id)
        if id == rankID then onChanged(self, "profile") end
    end

    list:Add(OnList, owner)
    player:Add(OnPlayer, owner)
    profile:Add(OnProfile, owner)
    return function()
        if not manager then return end
        if UE.IsValid(manager) then
            list:Remove(OnList, owner)
            player:Remove(OnPlayer, owner)
            profile:Remove(OnProfile, owner)
        end
        manager = nil
    end
end

return GlobalLeaderboard
