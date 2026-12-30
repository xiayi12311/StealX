---@class UGCPlayerState_C:BP_UGCPlayerState_C
--Edit Below--
local UGCPlayerState = {}
local StealXConfig = UGCGameSystem.UGCRequire("Script.YX_StealXConfig")

local QuickBarRefreshDelay = 0.1  -- 摆放或取回成品后，延迟多久更新快捷栏（秒），让展台状态先更新。

local QuickItem = UGCGameSystem.UGCRequire("Script.Common.QuickBarItem")
local QuickKey = "QuickBar"
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")
local Commerce = UGCGameSystem.UGCRequire("Script.Common.YX_CommerceManager")
local Delegate = require("common.Delegate")
local NewGuide = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.NewPlayerGuide")

local CoinArchiveKey = "PlayerCoins"
local SpeedArchiveKey = "PlayerPanelSpeed"
local SpeedSaveInterval = 3  -- 上机期间保存面板速度的间隔（秒）。停止训练时另存一次。
local InitialPanelSpeed = StealXConfig.RunningMachine.InitialPanelSpeed

local ShovelLevelKey = "ShovelLevel"
local StrengthArchiveKey = "PlayerStrength"
local DefaultPanelStrength = "100"
local StrengthSaveInterval = 10
local StrengthRetryInterval = 2
local StrengthRetryLimit = 3

-- 三种宝物存档均为一维数字数组，每件宝物按固定顺序连续写入，空列表存 {}。
-- 前三项共用 TypeID（宝物表类型 ID）、Scale（原始缩放，不取整）、Variant（隐藏款标志 0/1 + 最多三个天然词条 Key 之和）。
-- 即使类型和缩放相同，每件也独立存一组。Actor、Controller 和运行时 PlayerKey 不入档。

-- 1. 原始宝物背包，每件 3 项，按格子顺序保存。抱起时保留，开始鉴定时移出。
-- OriginalTreasureBag = {
--     -- TypeID, Scale, Variant
--     1, 1.25, 0,
--     2, 2.36, 1,
-- }
local OriginalTreasureBagKey = "OriginalTreasureBag"

-- 2. 鉴定中和到期未领取的宝物。每件固定 9 项。只有鉴定倒计时尚未结束时能使用变异石。
-- NightEnd 是本次加速结束的 Unix 秒数（未加速为 0），跨服重登先还原剩余工作量，再按新场次昼夜计算。
-- FinishAt 是服务器鉴定截止时间（Unix 时间戳，秒）。离线继续计时，到期仍需点击「完成鉴定」。
-- X、Y、Z = 宝物落地世界坐标 - BP_Territory_Base.Box 中心世界坐标（厘米）。
-- 恢复时加上当前基地 Box 的中心坐标，沿世界轴平移，不随基地旋转或缩放。
-- IncubatingTreasures = {
--     -- TypeID, Scale, Variant, FinishAt, X, Y, Z, NightEnd, MutationMask（领取时带入成品）
--     2, 2.36, 1, 1800000000, 100, 200, 0, 0, 2,  -- 玉化
-- }
local CoffinDropKey = "CoffinDrops"
-- 最新批次独立保存，清空最新掉落后也不能回退到上次开棺。
local CoffinBatchKey = "LastCoffinBatch"
local IncubatingKey = "IncubatingTreasures"

-- 3. 已鉴定宝物，每件固定 5 项，按背包记录顺序保存，包含展台上的宝物。
-- MutationMask 为最多三个不同后天变异 Key 之和，无变异填 0，独立于天然词条 Variant。
-- TableID 为 0 时重登收进背包，手持期间也存 0。
-- TableID 为正数时按展台编号恢复。旧地图未编号的领地展台由 TerritorySceneSlotIDs 提供固定编号。
-- TreasureBag = {
--     -- TypeID, Scale, Variant, TableID, MutationMask
--     1, 1.25, 20, 12, 130,  -- 展台 12，黄金 + 旋转（4 + 16），玉化 + 雷劫（2 + 128）
--     2, 2.36,  1,  0,   0,  -- 背包，隐藏款，无后天变异
-- }
local TreasureBagKey = "TreasureBag"
local TreasureRecordWidth = 5

-- 已鉴定过的 TypeID 去重后按升序保存，独立于物品位置和持有数量。
local AtlasKey = "TreasureAtlas"
UGCPlayerState.PlayerCoins = ""
UGCPlayerState.PlayerStrength = ""
UGCPlayerState.StrengthTrainingState = ""

-- 同步、存档和加减始终保留十进制原值，移动倍率在跑步机组件内单独换算。
UGCPlayerState.PlayerPanelSpeed = InitialPanelSpeed

--- 读取玩家面板速度。
--- 执行端：双端可用
---@return string|number 面板速度 S，未初始化时取配置初值
function UGCPlayerState:GetPanelSpeed()
    return self.PlayerPanelSpeed or InitialPanelSpeed
end

--- 通知客户端面板速度变化。
--- 执行端：仅客户端
function UGCPlayerState:OnRep_PlayerPanelSpeed()
    if UGCGameSystem.IsServer() then return end
    if self.PanelSpeedChangedDelegate then
        self.PanelSpeedChangedDelegate:Broadcast(self.PlayerPanelSpeed)
    end
end

-- 是否正在跑步机上跑步（复制属性：UI 用它决定「离开」按钮是否可见，UI 重建也能读到正确状态）
UGCPlayerState.bRunningMachine = false

-- 玩家进入跑步机委托
UGCPlayerState.EnterRunningMachineDelegate = Delegate.New()

-- 玩家离开跑步机委托
UGCPlayerState.LeaveRunningMachineDelegate = Delegate.New()

-- 跑步机每走一步委托（参数：本步获得的速度）
UGCPlayerState.RunningMachineStepDelegate = Delegate.New()

-- 跑步机开始/停止委托（参数：是否正在跑）
UGCPlayerState.RunningMachineStateDelegate = Delegate.New()

-- ==================== 存档（仅服务端） ====================
local ARCHIVE_VERSION = 1
local ARCHIVE_VERSION_KEY = "ArchiveVersion"
local ARCHIVE_SINGLE_MAX_BYTES = 256 * 1024
local ARCHIVE_TOTAL_MAX_BYTES = 256 * 1024 * 1024
local ARCHIVE_WAIT_INTERVAL = 0.5
local ARCHIVE_WAIT_TIMEOUT = 10
-- 存档就绪委托（服务端广播）
UGCPlayerState.ArchiveReadyDelegate = Delegate.New()

function UGCPlayerState:ReceiveBeginPlay()
    self.PanelSpeedChangedDelegate = Delegate.New()
    self.CoinsChangedDelegate = Delegate.New()
    self.StrengthChangedDelegate = Delegate.New()
    self.StrengthTrainingChangedDelegate = Delegate.New()
    UGCPlayerState.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        self.ArchiveFlushHandlers = {}
        local Listener = UGCActorComponentUtility.GetOwner(self)
        -- 反注册要用到注册的 Message 与 Listener，这里一并记下
        self.ArchiveMsgListener = Listener
        self.ArchiveMessages = {}
        local Message = UGCGenericMessageSystem.Messages.UGC.Player.PlayerEnter
        table.insert(self.ArchiveMessages, Message)
        UGCGenericMessageSystem.ListenGlobalMessage(self, Message, Listener,
            function(...) self:OnPlayerEnter(...) end)
        Message = UGCGenericMessageSystem.Messages.UGC.Player.PlayerExit
        table.insert(self.ArchiveMessages, Message)
        UGCGenericMessageSystem.ListenGlobalMessage(self, Message, Listener,
            function(...) self:OnPlayerExit(...) end)
        -- 60 秒点负责归档；15 秒点只用于客户端提前返回大厅，已归档则不重复写
        self.ArchiveDSCloseMessage = UGCGenericMessageSystem.UserDefinedMessages.UGC.UGCDSShutDownManager.DSCloseNotify
        UGCGenericMessageSystem.ListenGlobalMessage(
            UGCGameSystem.GameState,
            self.ArchiveDSCloseMessage,
            self,
            function()
                -- 回调参数实测是 table/userdata 而不是剩余秒数，直接查服务器剩余时间
                local RemainTime = UGCGameSystem.GetDSRemainingTime()
                if type(RemainTime) == "number" and RemainTime <= 15 and self.bDSCloseArchived then return end
                self.bDSCloseArchived = self:FlushArchive()
            end)
    end
end

function UGCPlayerState:OnPlayerEnter(_, PlayerKey)
    if UGCGameSystem.GetPlayerKeyByPlayerState(self) ~= PlayerKey then return end
    NewGuide.Register(self)
    self:InitArchiveWhenReady(0)
end



-- ==================== 存档（仅服务端） ====================
-- 档案未就绪时 UID 是 0 而不是 nil，且部分蓝图可能没有 GetInt64UID
function UGCPlayerState:GetArchiveUID()
    local Ok, UID = pcall(function() return self:GetInt64UID() end)
    if not Ok or UID == nil then
        UID = UGCGameSystem.GetUIDByPlayerState(self)
    end
    UID = tonumber(UID)
    if UID == nil or UID == 0 then
        return nil
    end
    return UID
end

-- 按 key 写存档（仅服务端）
function UGCPlayerState:SaveDataByKey(Key, Value)
    if not UGCGameSystem.IsServer() then return false end
    local UID = self:GetArchiveUID()
    if UID == nil then
        ugcprint("[YXArchive] SaveDataByKey UID 未就绪, 跳过 " .. tostring(Key))
        return false
    end
    local bSuccess = UGCPlayerStateSystem.SavePlayerArchiveDataByKey(UID, Key, Value)
    ugcprint("[YXArchive] SaveDataByKey " .. tostring(bSuccess) .. " " .. tostring(Key))
    return bSuccess
end

-- 按 key 读存档（仅服务端），key 不存在时返回 Default
function UGCPlayerState:GetDataByKey(Key, Default)
    if not UGCGameSystem.IsServer() then return Default end
    local UID = self:GetArchiveUID()
    if UID == nil then return Default end
    local Value = UGCPlayerStateSystem.GetPlayerArchiveDataByKey(UID, Key)
    if Value == nil then return Default end
    return Value
end

-- 整表保存（仅服务端）：会覆盖整个存档，必须先取回整表再改，否则丢其他 key
function UGCPlayerState:SaveArchiveTable(Data)
    if not UGCGameSystem.IsServer() then return false end
    local UID = self:GetArchiveUID()
    if UID == nil then
        ugcprint("[YXArchive] SaveArchiveTable UID 未就绪, 跳过")
        return false
    end
    local bSuccess = UGCPlayerStateSystem.SavePlayerArchiveData(UID, Data)
    ugcprint("[YXArchive] SaveArchiveTable " .. tostring(bSuccess))
    return bSuccess
end

-- 存档总字节数（含所有分块）
function UGCPlayerState:GetArchiveTotalSize()
    if not UGCGameSystem.IsServer() then return 0 end
    local UID = self:GetArchiveUID()
    if UID == nil then return 0 end
    return UGCPlayerStateSystem.GetPlayerDataSize(UID) or 0
end

-- 单个值序列化后的字节数；非 table 无法估算，按 0 计
function UGCPlayerState:GetValueSize(Value)
    if type(Value) ~= "table" then return 0 end
    local Size = UGCPlayerStateSystem.GetTableDataSize(Value)
    if Size == nil or Size < 0 then return 0 end
    return Size
end

-- 单次存档是否不超上限；不拦截写入，超限由调用方自己放弃
function UGCPlayerState:IsSingleSaveSizeEnough(Value)
    return self:GetValueSize(Value) <= ARCHIVE_SINGLE_MAX_BYTES
end

-- 写入后总量是否不超上限；先扣掉同名 key 的旧值占用，避免重复计费
function UGCPlayerState:IsTotalSizeEnough(Key, Value)
    if not UGCGameSystem.IsServer() then return false end
    local OldSize = self:GetValueSize(self:GetDataByKey(Key, nil))
    return self:GetArchiveTotalSize() - OldSize + self:GetValueSize(Value) <= ARCHIVE_TOTAL_MAX_BYTES
end

-- 档案是否已回填：nil 是还没加载完，空 table 是确实没存档
function UGCPlayerState:IsArchiveReady()
    if not UGCGameSystem.IsServer() then return false end
    local UID = self:GetArchiveUID()
    if UID == nil then return false end
    return type(UGCPlayerStateSystem.GetPlayerArchiveData(UID)) == "table"
end

-- 版本不符（含新玩家）时整表覆盖成只含版本键的新表，旧键不可追溯
function UGCPlayerState:InitArchive()
    if not UGCGameSystem.IsServer() then return false end
    local UID = self:GetArchiveUID()
    if UID == nil then return false end
    local Data = UGCPlayerStateSystem.GetPlayerArchiveData(UID)
    if type(Data) ~= "table" then return false end
    if Data[ARCHIVE_VERSION_KEY] ~= ARCHIVE_VERSION then
        if not UGCPlayerStateSystem.SavePlayerArchiveData(UID, { [ARCHIVE_VERSION_KEY] = ARCHIVE_VERSION }) then
            ugcprint("[UGCPlayerState] 初始化存档版本失败 UID=" .. tostring(UID))
            return false
        end
        ugcprint("[YXArchive] 版本不符, 已清档")
    end
    return true
end

-- 档案未回填时先等待，避免把「还没传到」当成「新玩家」覆盖真实存档；超时只停轮询、不强制放行
function UGCPlayerState:InitArchiveWhenReady(Elapsed)
    if not UGCGameSystem.IsServer() then return end
    if self.bArchiveInited then
        self:SyncOriginalTreasures()
        return
    end
    Elapsed = Elapsed or 0
    if self:IsArchiveReady() and self:InitArchive() then
        self.bArchiveInited = true
        self.QuickRevision = 0
        self.QuickLayout, self.bQuickFolded, self.QuickGranted = QuickItem.Unpack(self:GetDataByKey(QuickKey, {}))
        self.PlayerCoins = BigNumber.Normalize(self:GetDataByKey(CoinArchiveKey, "0")) or ""
        if self.PlayerCoins == "" then ugcprint("[YXArchive] 金币存档无效，暂停金币交易") end
        self.TerritoryLevel = tonumber(self:GetDataByKey("TerritoryLevel", 1)) or 0
        self:LoadOriginalTreasures()
        self:LoadAppraisalArchive()
        local Bar = self:GetQuickBar()
        if Bar then Bar:RefreshInventory() end
        self:LoadTrainingLevels()
        self:LoadPanelSpeed()
        self:LoadStrength()
        ugcprint("[YXArchive] 存档就绪")
        self.ArchiveReadyDelegate:Broadcast()
        Commerce.ArchiveReady(self)
        local Pending = self.PendingOriginalTreasure
        self.PendingOriginalTreasure = nil
        if Pending and UE.IsValid(Pending.Lobby) and UE.IsValid(Pending.Lobby.Box) and UE.IsValid(Pending.OriginalTreasure)
            and UE.IsValid(Pending.Pawn) and Pending.Lobby.Box:IsOverlappingActor(Pending.Pawn) then
            Pending.Lobby:TryStoreOriginalTreasure(Pending.Pawn, Pending.OriginalTreasure)
        end
        NewGuide.Register(self)
        return
    end
    if Elapsed >= ARCHIVE_WAIT_TIMEOUT then
        self.PendingOriginalTreasure = nil
        ugcprint("[YXArchive] 等待存档超时, 停止轮询")
        NewGuide.Register(self,true) -- 仅本局引导，不读写未就绪存档。
        return
    end
    -- 覆盖前先取消上一跳的定时器，避免句柄堆积
    if self.ArchiveReadyTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ArchiveReadyTimer)
        self.ArchiveReadyTimer = nil
    end
    self.ArchiveReadyTimer = UGCTimerUtility.CreateLuaTimer(ARCHIVE_WAIT_INTERVAL, function()
        if not UE.IsValid(self) then return end
        self.ArchiveReadyTimer = nil -- 一次性定时器已触发，句柄作废
        self:InitArchiveWhenReady(Elapsed + ARCHIVE_WAIT_INTERVAL)
    end, false)
end

-- 以下方法仅由本服的背包和快捷栏调用，排列不保存物品实例。
function UGCPlayerState:GetQuickBar()
    if not UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    if UE.IsValid(PC) and UE.IsValid(PC.YXQuickBarComponent) then return PC.YXQuickBarComponent end
end

function UGCPlayerState:SaveQuickLayout(Layout, bFolded, Granted)
    if not UGCGameSystem.IsServer() then return false end
    if not self.bArchiveInited then return false end
    Granted = Granted or self.QuickGranted
    if self.bQuickFolded == bFolded and self.QuickGranted == Granted
        and table.concat(Layout, ",") == table.concat(self.QuickLayout, ",") then return true end
    local Saved = QuickItem.Pack(Layout, bFolded, Granted)
    if not self:IsSingleSaveSizeEnough(Saved) or not self:IsTotalSizeEnough(QuickKey, Saved)
        or not self:SaveDataByKey(QuickKey, Saved) then return false end
    self.QuickLayout, self.bQuickFolded, self.QuickGranted = Layout, bFolded, Granted
    return true
end

-- 背包缩短时把相关引用和背包写进同一次整档，写入失败不推进任何格号。
--- 检查容量并写入背包改动。
---@param Changes table 待写入的存档字段及对应值
---@param Layout table|nil 更新后的快捷栏布局
---@return boolean 是否保存成功
function UGCPlayerState:WriteBagChanges(Changes, Layout)
    if not UGCGameSystem.IsServer() then return false end
    local UID = self:GetArchiveUID()
    local Current = UID and UGCPlayerStateSystem.GetPlayerArchiveData(UID)
    if type(Current) ~= "table" or Current[ARCHIVE_VERSION_KEY] ~= ARCHIVE_VERSION then return false end
    local Data = {}
    for Key, Value in pairs(Current) do Data[Key] = Value end
    for Key, Value in pairs(Changes) do Data[Key] = Value end
    if Layout then Data[QuickKey] = QuickItem.Pack(Layout, self.bQuickFolded, self.QuickGranted) end
    return self:IsSingleSaveSizeEnough(Data) and self:SaveArchiveTable(Data)
end

--- 提交移除物品后的背包布局。
---@param Kind string 背包物品类别标识
---@param Slot number 宝物背包槽位序号
---@param Layout table|nil 更新后的快捷栏布局
function UGCPlayerState:CommitBagRemoval(Kind, Slot, Layout)
    if not UGCGameSystem.IsServer() then return end
    self.QuickLayout = Layout or self.QuickLayout
    self.QuickRevision = self.QuickRevision + 1
    local Bar = self:GetQuickBar()
    if Bar then Bar:OnBagRemoved(self, Kind, Slot) end
    -- 两个背包共用删除序号，刷新原始物品的选择基准。
    self:SyncOriginalTreasures()
end

-- 只同步给所属控制器。重连更换控制器时重新推送当前存档。
--- 同步原始宝物列表。
--- 执行端：仅服务端
function UGCPlayerState:SyncOriginalTreasures()
    if not UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    if UE.IsValid(PC) then PC.OriginalTreasureBag = self:GetPublicOriginalTreasures() end
end

--- 生成可同步的原始宝物列表。
--- 执行端：仅服务端
---@return table|nil 对外展示的背包条目
function UGCPlayerState:GetPublicOriginalTreasures()
    if not UGCGameSystem.IsServer() then return end
    local Items = {}
    local Index = GameData.GetTreasureIndex(GameData.TreasureTablePath)
    for i, Item in ipairs(self.OriginalTreasureBag or {}) do
        -- 只公开最终收益文本，不下发词条和隐藏款标记。
        local Config = Index and Index.ByType[Item.TypeID]
        local Rate = Config and GameData.TreasureIncome(Config, Item.Scale, Item.TraitMask)
        Items[i] = {
            TypeID = Item.TypeID, Scale = Item.Scale, QuickRevision = self.QuickRevision,
            IncomeText = Rate and GameData.FormatTreasureIncome(Rate),
        }
    end
    return Items
end

-- 读档与入包使用相同的字段和数值范围。
--- 创建原始宝物记录。
--- 执行端：双端可用
---@param TypeID number 宝物类型编号
---@param Scale number 宝物尺寸倍率
---@param Variant number 隐藏款标志与天然词条组合编码
---@param bFinished boolean|nil 成品记录不接受棺材编号
---@return table|nil 解码后的原始宝物条目
function UGCPlayerState.MakeOriginalTreasure(TypeID, Scale, Variant, bFinished)
    TypeID, Scale = tonumber(TypeID), tonumber(Scale)
    if not bFinished and GameData.IsCoffin(TypeID) and Scale == 1 and tonumber(Variant) == 0 then
        return { TypeID = TypeID, Scale = 1, Hidden = 0, TraitMask = 0 }
    end
    if not TypeID or TypeID <= 0 or TypeID % 1 ~= 0 then return end
    if not Scale or not (Scale > 0 and Scale < math.huge) then return end
    local Hidden, TraitMask = GameData.DecodeTreasureVariant(Variant)
    if not Hidden then return end
    return { TypeID = TypeID, Scale = Scale, Hidden = Hidden, TraitMask = TraitMask }
end

-- 字段顺序及示例见文件顶部 OriginalTreasureBagKey。
--- 序列化原始宝物列表。
--- 执行端：双端可用
---@param Items table 宝物记录列表
---@return table 原始宝物存档数据
function UGCPlayerState.PackOriginalTreasures(Items)
    local Saved = {}
    for i, Item in ipairs(Items) do
        local Offset = (i - 1) * 3
        Saved[Offset + 1] = Item.TypeID
        Saved[Offset + 2] = Item.Scale
        Saved[Offset + 3] = GameData.TreasureVariant(Item)
    end
    return Saved
end

function UGCPlayerState:OnRep_PlayerCoins()
    if UGCGameSystem.IsServer() then return end
    if self.CoinsChangedDelegate then self.CoinsChangedDelegate:Broadcast(self.PlayerCoins) end
end

function UGCPlayerState:GetCoins()
    return BigNumber.Normalize(self.PlayerCoins)
end

function UGCPlayerState:HasCoins(Amount)
    return BigNumber.IsAtLeast(self.PlayerCoins, Amount)
end

function UGCPlayerState:SaveCoins()
    if not UGCGameSystem.IsServer() then return false end
    if not self.bCoinsDirty then return true end
    if not self:SaveDataByKey(CoinArchiveKey, self.PlayerCoins) then return false end
    self.bCoinsDirty = false
    return true
end

-- 同一玩家的多件展品共享一次延迟写入，写入失败时保留脏标记。
function UGCPlayerState:AddCoins(Amount)
    if not UGCGameSystem.IsServer() or self.bCoinsEnding then return false end
    local Next = BigNumber.Add(self.PlayerCoins, Amount)
    if not Next then return false end
    if Next == self.PlayerCoins then return true end
    self.PlayerCoins = Next
    self.bCoinsDirty = true
    if not self.CoinSaveTimer then
        self.CoinSaveTimer = UGCTimerUtility.CreateLuaTimer(StealXConfig.Treasure.SettlementSeconds, function()
            if not UE.IsValid(self) or self.bCoinsEnding then return end
            if self:SaveCoins() then
                UGCTimerUtility.RemoveLuaTimer(self.CoinSaveTimer)
                self.CoinSaveTimer = nil
            end
        end, true)
    end
    return true
end

function UGCPlayerState:SetCoins(Value)
    if not UGCGameSystem.IsServer() or self.bCoinsEnding or not self:GetCoins() then return false end
    local Next = BigNumber.Normalize(Value)
    if not Next or not self:SaveDataByKey(CoinArchiveKey, Next) then return false end
    self.PlayerCoins, self.bCoinsDirty = Next, false
    return true
end

-- 付费商品包直接按代码金额入账，不经延迟保存，也不套任何翻倍。
--- 金额与交易结清记录由 Commit 一次整档写入，成功后才更新内存和脏标。
---@param Category string 'Coin' | 'Speed' | 'Strength'
---@param Amount string 单份金额（十进制字符串）
---@param Count number 份数
---@param Commit function 把结清记录与本次改动写进同一次整档
---@return boolean 是否交付成功
---@return string|nil 实际到账金额
function UGCPlayerState:CommitShopPack(Category, Amount, Count, Commit)
    if not UGCGameSystem.IsServer() or not self.bArchiveInited then return false end
    if type(Commit) ~= "function" or type(Count) ~= "number" or Count < 1 or Count % 1 ~= 0 then return false end
    local Base = BigNumber.Normalize(Amount)
    if not Base then return false end
    local Gain = Count == 1 and Base or BigNumber.MultiplyInt(Base, Count)
    if not Gain or Gain == "0" then return false end
    local Key, Next
    if Category == "Coin" then
        if self.bCoinsEnding then return false end
        Key, Next = CoinArchiveKey, BigNumber.Add(self.PlayerCoins, Gain)
    elseif Category == "Speed" then
        -- 异常存档不覆盖，交付挂起等下次重试
        if self.bSpeedEnding or self.bSpeedArchiveInvalid then return false end
        Key = SpeedArchiveKey
        Next = self:CalculatePanelSpeed(self:GetPanelSpeed(), Gain, true)
    elseif Category == "Strength" then
        if self.bStrengthEnding or not self.bStrengthLoaded then return false end
        Key, Next = StrengthArchiveKey, BigNumber.Add(self.PlayerStrength, Gain)
    end
    if not Key or not Next then return false end
    if not Commit({ [Key] = Next }) then return false end
    if Category == "Coin" then
        self.PlayerCoins, self.bCoinsDirty = Next, false
    elseif Category == "Speed" then
        self.PlayerPanelSpeed, self.bSpeedDirty = Next, false
        local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
        if UE.IsValid(PC) and UE.IsValid(PC.YXRunningMachineComponent) then
            PC.YXRunningMachineComponent:ApplySpeedScale()
        end
    else
        self.PlayerStrength, self.bStrengthDirty = Next, false
    end
    return true, Gain
end

function UGCPlayerState:SpendCoins(Amount)
    if not UGCGameSystem.IsServer() then return false end
    return self:SetCoins(BigNumber.Subtract(self.PlayerCoins, Amount))
end

-- 将未落盘的展品收益、售价、背包及快捷栏一次写入，失败时保留原状态。
function UGCPlayerState:SellBagItem(bOriginal, Slot, Price)
    if not UGCGameSystem.IsServer() or self.bCoinsEnding then return false end
    local Next = BigNumber.Add(self.PlayerCoins, Price)
    local Bag = bOriginal and self.OriginalTreasureBag or self.TreasureBag
    if not Next or Next == self.PlayerCoins or not Bag or not Bag[Slot] then return false end
    local Items = {}
    for I, Item in ipairs(Bag) do
        if I ~= Slot then Items[#Items + 1] = Item end
    end
    local Key = bOriginal and OriginalTreasureBagKey or TreasureBagKey
    local Saved = bOriginal and UGCPlayerState.PackOriginalTreasures(Items)
        or UGCPlayerState.PackAppraisalItems(Items, false)
    local Kind = bOriginal and "O" or "F"
    local Layout = QuickItem.RemoveLayout(self.QuickLayout, Kind, Slot)
    if not self:WriteBagChanges({[Key] = Saved, [CoinArchiveKey] = Next}, Layout) then return false end
    self.PlayerCoins, self.bCoinsDirty = Next, false
    if bOriginal then
        self.OriginalTreasureBag = Items
    else
        self.TreasureBag = Items
    end
    self:CommitBagRemoval(Kind, Slot, Layout)
    return true
end

--- 加载原始宝物存档。
--- 执行端：仅服务端
function UGCPlayerState:LoadOriginalTreasures()
    if not UGCGameSystem.IsServer() then return end
    local Saved = self:GetDataByKey(OriginalTreasureBagKey, {})
    local Items = {}
    if type(Saved) ~= "table" then
        ugcprint("[UGCPlayerState] 原始宝物存档类型异常，停止写入")
        return
    end
    -- 存档反序列化后的数字下标可能是字符串。拒绝覆盖异常存档。
    local Values, Count = {}, 0
    for Key, Value in pairs(Saved) do
        local Position = tonumber(Key)
        if not Position or Position < 1 or Position % 1 ~= 0 or Values[Position] ~= nil then
            ugcprint("[UGCPlayerState] 原始宝物存档下标异常，位置=" .. tostring(Key))
            return
        end
        Values[Position] = Value
        Count = Count + 1
    end
    -- 按 TypeID、Scale、Variant 三项一组还原服务端背包，缺项时停止加载，避免格子错位。
    if Count % 3 ~= 0 then
        ugcprint("[UGCPlayerState] 原始宝物存档长度异常，元素数=" .. tostring(Count))
        return
    end
    for i = 1, Count, 3 do
        local Entry = UGCPlayerState.MakeOriginalTreasure(Values[i], Values[i + 1], Values[i + 2])
        if not Entry then
            ugcprint("[UGCPlayerState] 原始宝物存档数据异常，起始位置=" .. tostring(i))
            return
        end
        Items[#Items + 1] = Entry
    end
    self.OriginalTreasureBag = Items
    self:SyncOriginalTreasures()
end

-- 字段顺序及示例见文件顶部 IncubatingKey 和 TreasureBagKey。
--- 打包鉴定中或已鉴定的宝物。
--- 执行端：双端可用
---@param Items table 宝物记录列表
---@param bIncubating boolean 是否按鉴定中的记录格式处理
---@param FinishOverrides table|nil 按宝物条目指定的结束时间（秒）
---@param Target table|nil 需要更新变异的宝物条目
---@param NewMask number|nil 目标宝物更新后的变异位掩码
---@return table 宝物存档数据
function UGCPlayerState.PackAppraisalItems(Items, bIncubating, FinishOverrides, Target, NewMask)
    local Saved = {}
    for _, Item in ipairs(Items) do
        local N = #Saved
        Saved[N + 1], Saved[N + 2], Saved[N + 3] = Item.TypeID, Item.Scale, GameData.TreasureVariant(Item)
        local Mask = Item == Target and NewMask or Item.MutationMask or 0
        if bIncubating then
            Saved[N + 4] = (FinishOverrides and FinishOverrides[Item]) or Item.FinishAt
            Saved[N + 5], Saved[N + 6], Saved[N + 7] = Item.X, Item.Y, Item.Z
            -- 开棺掉落不参与夜间加速，第八位改存批次，旧存档为 0。
            Saved[N + 8], Saved[N + 9] = Item.CoffinBatch or Item.NightEnd, Mask
        else
            Saved[N + 4] = Item.TableID
            Saved[N + 5] = Mask
        end
    end
    return Saved
end

-- 入夜或恢复存档时，先按旧截止点还原进度，再套用当前夜晚。每位玩家只写一次。
--- 更新夜间鉴定进度。
--- 执行端：仅服务端
function UGCPlayerState:RefreshAppraisalNight()
    if not UGCGameSystem.IsServer() then return end
    if not self.IncubatingTreasures or #self.IncubatingTreasures == 0 then return end
    local Now = UGCTimeSystem.Now()
    if not Now or Now <= 0 then return end
    local NightSeconds = GameData.AppraisalNightSeconds()
    local NightEnd = NightSeconds > 0 and Now + NightSeconds or 0
    local WorldTime = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    for _, Item in ipairs(self.IncubatingTreasures) do
        local Actor = Item.Actor
        local bActive = UE.IsValid(Actor) and Actor.AppraisalEntry == Item and Actor:IsIncubating()
        local Clock = bActive and Actor.IncubateClock
        local Work = GameData.AppraisalWork(Item.FinishAt, Item.NightEnd, Now)
        if Clock and Clock.FinishAt then
            Work = GameData.AppraisalWork(Clock.FinishAt, Clock.NightEnd, WorldTime)
        end
        if Work > 0 and (NightSeconds > 0 or Item.NightEnd > Now) then
            Item.FinishAt = Now + GameData.AppraisalDuration(Work, NightSeconds)
            Item.NightEnd = NightEnd
            self.bAppraisalSavePending = true
            if bActive then Actor:ScheduleAppraisal(Now) end
        end
    end
    self:SavePendingAppraisals()
end

--- 保存待完成的鉴定。
--- 执行端：仅服务端
---@return boolean 是否保存成功
function UGCPlayerState:SavePendingAppraisals()
    if not UGCGameSystem.IsServer() then return false end
    if not self.bAppraisalSavePending then return true end
    if not self.IncubatingTreasures then return false end
    local Saved = UGCPlayerState.PackAppraisalItems(self.IncubatingTreasures, true)
    if not self:IsSingleSaveSizeEnough(Saved) or not self:IsTotalSizeEnough(IncubatingKey, Saved)
        or not self:SaveDataByKey(IncubatingKey, Saved) then
        ugcprint("[UGCPlayerState] 夜间鉴定进度保存失败，归档时重试 PlayerKey="
            .. tostring(UGCGameSystem.GetPlayerKeyByPlayerState(self)))
        return false
    end
    self.bAppraisalSavePending = false
    return true
end

-- GM 只处理场上仍在计时的记录。每位玩家只写一次，保存成功后再推进场景状态。
--- 结束仍在进行的鉴定计时。
--- 执行端：仅服务端
---@return number 处理的宝物数量（件）
function UGCPlayerState:ExpireActiveAppraisals()
    if not UGCGameSystem.IsServer() then return 0 end
    local Overrides, Count = {}, 0
    for _, Item in ipairs(self.IncubatingTreasures or {}) do
        local Actor = Item.Actor
        if UE.IsValid(Actor) and Actor.AppraisalEntry == Item and Actor:IsIncubating() then
            Overrides[Item] = 0
            Count = Count + 1
        end
    end
    if Count == 0 then return 0 end
    local Saved = UGCPlayerState.PackAppraisalItems(self.IncubatingTreasures, true, Overrides)
    if not self:SaveDataByKey(IncubatingKey, Saved) then
        ugcprint("[UGCPlayerState] 鉴定清零存档失败，保留原倒计时 PlayerKey="
            .. tostring(UGCGameSystem.GetPlayerKeyByPlayerState(self)) .. " Count=" .. Count)
        return 0
    end
    for Item in pairs(Overrides) do
        Item.FinishAt = 0
        Item.Actor:FinishIncubate()
    end
    return Count
end

--- 还原宝物存档。
--- 执行端：双端可用
---@param Saved table 已保存的宝物数据
---@param bIncubating boolean 是否按鉴定中的记录格式处理
---@param bDrop boolean|nil 同为九字段的开棺掉落只接受成品编号
---@return table|nil 还原后的宝物列表
function UGCPlayerState.UnpackAppraisalItems(Saved, bIncubating, bDrop)
    if type(Saved) ~= "table" then return end
    local Values, Count = {}, 0
    for Key, Value in pairs(Saved) do
        local I = tonumber(Key)
        if not I or I < 1 or I % 1 ~= 0 or Values[I] ~= nil then return end
        Values[I] = Value
        Count = Count + 1
    end
    local Width = bIncubating and 9 or TreasureRecordWidth
    if Count % Width ~= 0 then return end
    local Items = {}
    for I = 1, Count, Width do
        local Item = UGCPlayerState.MakeOriginalTreasure(Values[I], Values[I + 1], Values[I + 2], not bIncubating or bDrop)
        if not Item then return end
        Item.MutationMask = tonumber(Values[I + Width - 1])
        if not Item.MutationMask or not GameData.GetMutations(Item.MutationMask) then return end
        if bIncubating then
            for J = I + 3, I + 7 do
                local Value = tonumber(Values[J])
                if not Value or not (math.abs(Value) < math.huge) then return end
                Values[J] = Value
            end
            Item.FinishAt = Values[I + 3]
            Item.NightEnd = Values[I + 7]
            if bDrop then Item.CoffinBatch, Item.NightEnd = Item.NightEnd, 0 end
            Item.X, Item.Y, Item.Z = Values[I + 4], Values[I + 5], Values[I + 6]
        else
            Item.TableID = tonumber(Values[I + 3])
            if not Item.TableID or Item.TableID < 0 or Item.TableID % 1 ~= 0 then return end
        end
        Items[#Items + 1] = Item
    end
    return Items
end

--- 合并已有图鉴与宝物记录。
--- 执行端：仅服务端
---@param Saved string|nil 已保存的图鉴编号串
---@param Items table 宝物记录列表
---@return string|nil 以逗号分隔的已解锁编号
function UGCPlayerState.BuildTreasureAtlas(Saved, Items)
    if not UGCGameSystem.IsServer() then return end
    local Seen, IDs = {}, {}
    for Token in string.gmatch(Saved or "", "%d+") do
        Seen[tonumber(Token)] = true
    end
    for _, Item in ipairs(Items) do Seen[math.floor(Item.TypeID)] = true end
    for ID in pairs(Seen) do IDs[#IDs + 1] = ID end
    table.sort(IDs)
    return table.concat(IDs, ",")
end

--- 发布图鉴数据。
--- 执行端：仅服务端
---@param Value string 已解锁的宝物编号串
function UGCPlayerState:PublishTreasureAtlas(Value)
    if not UGCGameSystem.IsServer() then return end
    self.TreasureAtlas = Value
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    if UE.IsValid(PC) then PC.TreasureAtlas = Value end
end

---服务端。待领取成品单独保存，沿用九字段布局，FinishAt 为自动入包时间，不参与夜间加速。
function UGCPlayerState:OpenCoffin(Actor, Rewards)
    if not UGCGameSystem.IsServer() then return false end
    local Entry = Actor.AppraisalEntry
    local Now = UGCTimeSystem.Now()
    if not self.CoffinDrops or not self.TreasureBag or not self.IncubatingTreasures or not Now or Now <= 0
        or not Entry or Entry.Actor ~= Actor or not GameData.IsCoffin(Entry.TypeID)
        or not Actor:IsHatched() or Actor.IncubateOwnerKey ~= UGCGameSystem.GetPlayerKeyByPlayerState(self)
        or #Rewards < 2 or #Rewards > 5 then return false end
    local Pending, Drops = {}, {}
    for _, Item in ipairs(self.IncubatingTreasures) do
        if Item ~= Entry then Pending[#Pending + 1] = Item end
    end
    if #Pending + 1 ~= #self.IncubatingTreasures then return false end
    for I, Item in ipairs(self.CoffinDrops) do Drops[I] = Item end
    local Rules = StealXConfig.Coffin
    local Start = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    local Batch = (self.LastCoffinBatch or 0) + 1
    for I, Item in ipairs(Rewards) do
        Item.CoffinBatch = Batch
        local Angle = I * 2 * math.pi / #Rewards
        Item.X = Entry.X + math.cos(Angle) * Rules.DropRadius
        Item.Y = Entry.Y + math.sin(Angle) * Rules.DropRadius
        Item.Z, Item.FinishAt, Item.NightEnd = Entry.Z, Now + Rules.AutoCollectSeconds, 0
        Item.Burst = { X = Entry.X - Item.X, Y = Entry.Y - Item.Y, Start = Start }
        Drops[#Drops + 1] = Item
    end
    if not self:WriteBagChanges({
        [IncubatingKey] = UGCPlayerState.PackAppraisalItems(Pending, true),
        [CoffinDropKey] = UGCPlayerState.PackAppraisalItems(Drops, true),
        [CoffinBatchKey] = Batch,
    }) then return false end
    self.LastCoffinBatch = Batch
    self.IncubatingTreasures, self.CoffinDrops = Pending, Drops
    Actor.AppraisalEntry, Entry.Actor = nil, nil
    self:RefreshCoffinDrops()
    return true
end

---服务端。销毁场景副本，存档仅在领取成功时移除。
function UGCPlayerState.RemoveCoffinActor(Item)
    if not UGCGameSystem.IsServer() then return end
    local Actor = Item.Actor
    Item.Actor = nil
    if UE.IsValid(Actor) then
        Actor.DropSource, Actor.DropEntry = nil, nil
        UGCActorComponentUtility.DestroyActor(Actor)
    end
end

function UGCPlayerState:ShowCoffinTip(Text, bRefreshBag)
    if not UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    if UE.IsValid(PC) and UE.IsValid(PC.YXWidgetMangerComponent) then
        PC.YXWidgetMangerComponent:ShowTipsUI_Server(Text)
    end
    if bRefreshBag and UE.IsValid(PC) then
        UnrealNetwork.CallUnrealRPC(PC, PC, "S2C_RefreshTreasureBag")
    end
end

---服务端。只向开棺玩家同步仍可领取的最新批次。
function UGCPlayerState:PublishCoffinBatch()
    if not UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    if not UE.IsValid(PC) then return end
    local Now = UGCTimeSystem.Now() or 0
    local Batch = self.LastCoffinBatch or 0
    for _, Item in ipairs(self.CoffinDrops or {}) do
        if Item.CoffinBatch == Batch and Item.FinishAt > Now and Now > 0 then
            PC.CoffinCollectBatch = Batch
            return
        end
    end
    PC.CoffinCollectBatch = 0
end

---仅服务端。按开棺者存档筛选，整批写入成功后再播放表现。
function UGCPlayerState:CollectLatestCoffin(Batch)
    if not UGCGameSystem.IsServer() then return false end
    local Now = UGCTimeSystem.Now()
    if not Now or Now <= 0 or not self.CoffinDrops or not self.TreasureBag
        or Batch ~= self.LastCoffinBatch or not Batch or Batch <= 0 then return false end
    local Items, Remaining = {}, {}
    for _, Item in ipairs(self.CoffinDrops) do
        if Item.CoffinBatch == Batch and Item.FinishAt > Now then
            if Item.bClaiming then return false end
            Items[#Items + 1] = Item
        else
            Remaining[#Remaining + 1] = Item
        end
    end
    if #Items == 0 or #Items > 5 then return false end
    if self:GetTreasureBagUsed() + #Items > GameData.TreasureBagCapacity then
        self:ShowCoffinTip("宝物背包空间不足，请先腾出 " .. #Items .. " 个空位")
        return false
    end
    if not self:CollectOwnDrops(Items, Remaining, true) then
        self:ShowCoffinTip("收集失败，请重试")
        return false
    end
    self:RefreshCoffinDrops()
    self:ShowCoffinTip("宝物已收入背包", true)
    return true
end

---服务端。本人领取和超时入包合并写档，避免重复计入背包或图鉴。
function UGCPlayerState:CollectOwnDrops(Items, Remaining, bFly)
    if not UGCGameSystem.IsServer() then return false end
    local Bag = {}
    for I, Item in ipairs(self.TreasureBag) do Bag[I] = Item end
    for _, Item in ipairs(Items) do
        Bag[#Bag + 1] = { TypeID = Item.TypeID, Scale = Item.Scale, Hidden = Item.Hidden,
            TraitMask = Item.TraitMask, MutationMask = Item.MutationMask, TableID = 0 }
    end
    local Atlas = UGCPlayerState.BuildTreasureAtlas(self.TreasureAtlas, Items)
    if not self:WriteBagChanges({
        [CoffinDropKey] = UGCPlayerState.PackAppraisalItems(Remaining, true),
        [TreasureBagKey] = UGCPlayerState.PackAppraisalItems(Bag, false),
        [AtlasKey] = Atlas,
    }) then return false end
    self.CoffinDrops, self.TreasureBag = Remaining, Bag
    self:PublishTreasureAtlas(Atlas)
    local Key = UGCGameSystem.GetPlayerKeyByPlayerState(self)
    for I, Item in ipairs(Items) do
        local Actor = Item.Actor
        if bFly and UE.IsValid(Actor) then
            Item.Actor, Actor.DropSource, Actor.DropEntry = nil, nil, nil
            Actor:FlyToCollector(Key, I)
        else
            UGCPlayerState.RemoveCoffinActor(Item)
        end
    end
    return true
end

---服务端。跨玩家领取先从来源扣除，收件人写档失败时恢复原记录。
function UGCPlayerState:ClaimCoffinDrop(Actor, Receiver)
    if not UGCGameSystem.IsServer() then return false end
    local Entry = Actor.DropEntry
    local Now = UGCTimeSystem.Now()
    if not Now or Now <= 0 or not Entry or Entry.Actor ~= Actor or Actor.DropSource ~= self or not Actor:IsCoffinDrop()
        or Entry.bClaiming or Entry.FinishAt <= Now or not Receiver.bArchiveInited
        or not Receiver:HasTreasureBagSpace(false) then return false end
    local Remaining = {}
    for _, Item in ipairs(self.CoffinDrops) do
        if Item ~= Entry then Remaining[#Remaining + 1] = Item end
    end
    if #Remaining ~= #self.CoffinDrops - 1 then return false end
    Entry.bClaiming = true
    local bSaved = false
    if Receiver == self then
        bSaved = self:CollectOwnDrops({ Entry }, Remaining)
    elseif self:WriteBagChanges({[CoffinDropKey] = UGCPlayerState.PackAppraisalItems(Remaining, true)}) then
        if Receiver:AddAppraisedTreasure(Entry) then
            self.CoffinDrops = Remaining
            UGCPlayerState.RemoveCoffinActor(Entry)
            bSaved = true
        elseif not self:WriteBagChanges({[CoffinDropKey] = UGCPlayerState.PackAppraisalItems(self.CoffinDrops, true)}) then
            self.bRetryCoffinSave = true
            self:RefreshCoffinDrops()
            ugcprint("[UGCPlayerState] 掉落回滚失败，将重试 TypeID=" .. Entry.TypeID)
        end
    end
    Entry.bClaiming = nil
    if bSaved then
        self:PublishCoffinBatch()
        Receiver:ShowCoffinTip("宝物已收入背包", true)
        if #self.CoffinDrops == 0 and self.CoffinTimer then
            UGCTimerUtility.RemoveLuaTimer(self.CoffinTimer)
            self.CoffinTimer = nil
        end
    end
    return bSaved
end

function UGCPlayerState:RetryCoffinSave()
    if not UGCGameSystem.IsServer() then return false end
    if not self.bRetryCoffinSave then return true end
    if not self:WriteBagChanges({[CoffinDropKey] = UGCPlayerState.PackAppraisalItems(self.CoffinDrops, true)}) then return false end
    self.bRetryCoffinSave = nil
    return true
end

---服务端。共用一个定时器，最早到期时批量收取，背包满或写档失败保留待收记录。
function UGCPlayerState:RefreshCoffinDrops()
    if not UGCGameSystem.IsServer() then return end
    if self.CoffinTimer then
        UGCTimerUtility.RemoveLuaTimer(self.CoffinTimer)
        self.CoffinTimer = nil
    end
    self:PublishCoffinBatch()
    if not self.CoffinDrops or #self.CoffinDrops == 0 or not self.TreasureBag then return end
    self:RetryCoffinSave()
    local Now = UGCTimeSystem.Now()
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    local Originals = UE.IsValid(PC) and PC.YXOriginalTreasureComponent
    local Treasures = UE.IsValid(PC) and PC.YX_TreasureComponent
    local Center, Territory
    if UE.IsValid(Originals) then Center, Territory = Originals:GetAppraisalOrigin() end
    local Free = GameData.TreasureBagCapacity - self:GetTreasureBagUsed()
    local Due, Remaining = {}, {}
    local Delay = (Now or 0) > 0 and StealXConfig.Coffin.AutoCollectSeconds or 1
    local bFull = false
    for _, Item in ipairs(self.CoffinDrops) do
        local bExpired = (Now or 0) > 0 and Item.FinishAt <= Now
        if bExpired and #Due < Free then
            Due[#Due + 1] = Item
        else
            Remaining[#Remaining + 1] = Item
            if bExpired then
                UGCPlayerState.RemoveCoffinActor(Item)
                bFull = true
                Delay = math.min(Delay, 3)
            elseif Now and Now > 0 then
                Delay = math.min(Delay, Item.FinishAt - Now)
                if not UE.IsValid(Item.Actor) and UE.IsValid(Treasures) then
                    if Center and Territory:IsOwnedByKey(UGCGameSystem.GetPlayerKeyByPlayerState(self)) then
                        local Pos = Vector.New(Center.X + Item.X, Center.Y + Item.Y, Center.Z + Item.Z)
                        if not Territory:IsPointInside(Pos) then Pos = Vector.New(Center.X, Center.Y, Pos.Z) end
                        Item.Actor = Treasures:SpawnArchivedTreasure(self, Item, Pos, true)
                    end
                end
            end
            if not bExpired and not UE.IsValid(Item.Actor) then Delay = math.min(Delay, 1) end
        end
    end
    if #Due > 0 then
        if self:CollectOwnDrops(Due, Remaining, true) then
            self:ShowCoffinTip("宝物自动收入背包", true)
        else
            for _, Item in ipairs(Due) do UGCPlayerState.RemoveCoffinActor(Item) end
            Delay = math.min(Delay, 3)
            ugcprint("[UGCPlayerState] 开棺奖励入包失败，将重试 Count=" .. #Due)
        end
    end
    if bFull and not self.bCoffinFullTip then self:ShowCoffinTip("宝物背包已满，腾出空间后将自动收入") end
    self.bCoffinFullTip = bFull
    if #self.CoffinDrops == 0 then return end
    if self.bRetryCoffinSave then Delay = math.min(Delay, 1) end
    self.CoffinTimer = UGCTimerUtility.CreateLuaTimer(Delay, function()
        if not UE.IsValid(self) then return end
        self.CoffinTimer = nil
        self:RefreshCoffinDrops()
    end, false)
end

--- 加载鉴定和成品存档。
--- 执行端：仅服务端
function UGCPlayerState:LoadAppraisalArchive()
    if not UGCGameSystem.IsServer() then return end
    self.IncubatingTreasures = UGCPlayerState.UnpackAppraisalItems(self:GetDataByKey(IncubatingKey, {}), true)
    self.TreasureBag = UGCPlayerState.UnpackAppraisalItems(self:GetDataByKey(TreasureBagKey, {}), false)
    if not self.IncubatingTreasures or not self.TreasureBag then
        ugcprint("[UGCPlayerState] 鉴定或成品存档异常，停止转移 UID=" .. tostring(self:GetArchiveUID()))
        return
    end
    self.LastCoffinBatch = tonumber(self:GetDataByKey(CoffinBatchKey, 0)) or 0
    self.CoffinDrops = UGCPlayerState.UnpackAppraisalItems(self:GetDataByKey(CoffinDropKey, {}), true, true)
    if not self.CoffinDrops then ugcprint("[UGCPlayerState] 开棺记录异常，暂停开棺 UID=" .. tostring(self:GetArchiveUID())) end
    local Saved = self:GetDataByKey(AtlasKey, "")
    self:PublishTreasureAtlas(UGCPlayerState.BuildTreasureAtlas(Saved, self.TreasureBag))
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    if UE.IsValid(PC) and UE.IsValid(PC.YXTerritoryComponent) then
        PC.YXTerritoryComponent:RestoreTerritory(self)
    end
    self:RefreshCoffinDrops()
end

-- 领地和金币一次写档。切换期间沿用原展台，展品的 TableID 无需重写。
function UGCPlayerState:TryUpgradeTerritory(Territory, ShownLevel, ShownCost)
    if not UGCGameSystem.IsServer() then return end
    if not self.bArchiveInited or self.bCoinsEnding or not self:GetCoins() or not self.TreasureBag
        or not self.IncubatingTreasures then
        return "领地存档尚未就绪"
    end
    local Current = self.TerritoryLevel
    local Level, Cost, Reason = GameData.GetTerritoryUpgrade(Current)
    if not Level then return Reason end
    if Current ~= ShownLevel or ShownCost ~= Cost or Territory.LayoutLevel ~= Current
        or not Territory:IsOwnedByKey(UGCGameSystem.GetPlayerKeyByPlayerState(self)) then
        return "领地或报价已变化，请重新确认"
    end
    if not self:HasCoins(Cost) then return "金币不足，升级需要 " .. GameData.FormatCoins(Cost) .. " 金币" end
    local Balance = BigNumber.Subtract(self.PlayerCoins, Cost)
    if not Balance then return "金币余额无效" end
    local Plan, Error = Territory:PrepareLayout(Level)
    if not Plan then return Error end
    for _, Item in ipairs(self.IncubatingTreasures) do
        local Pos = UE.IsValid(Item.Actor) and UGCActorComponentUtility.GetActorLocation(Item.Actor)
        if Pos and not Territory:IsPointInside(Pos, Plan.Bounds) then
            Territory:DiscardLayout(Plan)
            return "新布局无法容纳当前鉴定位置，请先收取宝物"
        end
    end
    for _, Item in ipairs(self.TreasureBag) do
        if Item.TableID > 0 and not Plan.List[Item.TableID] then
            Territory:DiscardLayout(Plan)
            return "新布局缺少现有展品的展台"
        end
    end
    if not Territory:TransferDisplays(Plan) then
        Territory:DiscardLayout(Plan)
        return "展品迁移失败，未扣除金币"
    end
    if not self:WriteBagChanges({ [CoinArchiveKey] = Balance, TerritoryLevel = Level }) then
        Territory:DiscardLayout(Plan)
        return "领地升级保存失败，未扣除金币"
    end
    self.PlayerCoins, self.bCoinsDirty, self.TerritoryLevel = Balance, false, Level
    Territory:CommitLayout(Plan)
    return "领地已升至 " .. Level .. " 级，开放 " .. #Plan.List .. " 个展台"
end

-- 跨两个存档键转移时从最新整档复制其他字段，一次提交，避免只扣除或只发放。
--- 保存鉴定列表与背包之间的转移。
---@param Pending table 待完成的鉴定列表
---@param OtherKey string 参与转移的另一存档字段名
---@param OtherItems table 转移后另一列表的存档数据
---@param Atlas string|nil 已解锁的图鉴编号串
---@param Layout table|nil 更新后的快捷栏布局
---@return boolean 是否写入成功
function UGCPlayerState:SaveAppraisalTransfer(Pending, OtherKey, OtherItems, Atlas, Layout)
    if not UGCGameSystem.IsServer() then return false end
    local Changes = {[IncubatingKey] = UGCPlayerState.PackAppraisalItems(Pending, true), [OtherKey] = OtherItems}
    if Atlas then Changes[AtlasKey] = Atlas end
    return self:WriteBagChanges(Changes, Layout)
end

-- 仅允许鉴定从本人背包抱出的原始宝物。扣除格子与新增鉴定记录一次写入，成功后才放下。
--- 启动宝物鉴定。
--- 执行端：仅服务端
---@param Actor BP_OriginalTreasure_Base_C 原始宝物实例
---@param Offset FVector 鉴定位置相对领地中心的偏移（厘米）
---@param Duration number 持续时间（秒）
---@return boolean 是否成功开始鉴定
function UGCPlayerState:BeginTreasureAppraisal(Actor, Offset, Duration)
    if not UGCGameSystem.IsServer() then return false end
    if not self.bArchiveInited or not self.IncubatingTreasures or not self.TreasureBag
        or not UE.IsValid(Actor) or Actor.AppraisalEntry or not Actor:IsHeld()
        or not Actor:IsHeldByKey(UGCGameSystem.GetPlayerKeyByPlayerState(self)) then return false end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    local Slot = Actor.BagSlot
    local Item = Slot and self.OriginalTreasureBag and self.OriginalTreasureBag[Slot]
    if not Item or not UE.IsValid(PC) or Actor.BagController ~= PC or PC.HeldOriginalTreasureSlot ~= Slot
        or Item.TypeID ~= Actor.TypeID or Item.Scale ~= Actor.OriginalTreasureScale
        or GameData.TreasureVariant(Item) ~= GameData.TreasureVariant(Actor) then
        ugcprint("[UGCPlayerState] 拒绝鉴定，手持物与本人背包不匹配 Slot=" .. tostring(Slot))
        return false
    end
    local Entry = UGCPlayerState.MakeOriginalTreasure(Item.TypeID, Item.Scale, GameData.TreasureVariant(Item))
    local Now = UGCTimeSystem.Now()
    if not Entry or not Now or Now <= 0 then return false end
    local Items = {}
    for I, Value in ipairs(self.OriginalTreasureBag) do
        if I ~= Slot then Items[#Items + 1] = Value end
    end
    local NightSeconds = GameData.AppraisalNightSeconds()
    Entry.MutationMask = 0
    Entry.FinishAt = Now + GameData.AppraisalDuration(Duration, NightSeconds)
    Entry.NightEnd = NightSeconds > 0 and Now + NightSeconds or 0
    Entry.X, Entry.Y, Entry.Z = Offset.X, Offset.Y, Offset.Z
    local Pending = {}
    for I, Item in ipairs(self.IncubatingTreasures) do Pending[I] = Item end
    Pending[#Pending + 1] = Entry
    local Packed = UGCPlayerState.PackOriginalTreasures(Items)
    local Layout = QuickItem.RemoveLayout(self.QuickLayout, "O", Slot)
    if not self:SaveAppraisalTransfer(Pending, OriginalTreasureBagKey, Packed, nil, Layout) then return false end
    self.IncubatingTreasures = Pending
    Actor.AppraisalEntry = Entry
    Entry.Actor = Actor
    self.OriginalTreasureBag = Items
    self:CommitBagRemoval("O", Slot, Layout)
    return true
end

-- 展台上的成品不占格，背包抱出的物品仍保留原格子。
--- 统计成品背包占用。
--- 执行端：仅服务端
---@return number|nil 已占用槽位数（格）
function UGCPlayerState:GetTreasureBagUsed()
    if not UGCGameSystem.IsServer() or not self.TreasureBag then return end
    local Count = 0
    for _, Item in ipairs(self.TreasureBag) do
        if GameData.OccupiesTreasureBagSlot(Item) then Count = Count + 1 end
    end
    return Count
end

--- 判断指定背包是否有剩余空间。
--- 执行端：仅服务端
---@param bOriginal boolean 是否为原始宝物
---@return boolean 指定背包是否有剩余空间
function UGCPlayerState:HasTreasureBagSpace(bOriginal)
    if not UGCGameSystem.IsServer() then return false end
    if bOriginal then
        return self.OriginalTreasureBag ~= nil and #self.OriginalTreasureBag < GameData.OriginalTreasureBagCapacity
    end
    local Count = self:GetTreasureBagUsed()
    if not Count then return false end
    if Count < GameData.TreasureBagCapacity then return true end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    if UE.IsValid(PC) and UE.IsValid(PC.YXWidgetMangerComponent) then
        PC.YXWidgetMangerComponent:ShowTipsUI_Server("宝物背包已满，请先出售或摆放宝物")
    end
    return false
end

-- 鉴定和 GM 发放共用成品入包逻辑，写档成功后再更新背包与图鉴。
--- 将鉴定成品加入背包。
--- 执行端：仅服务端
---@param Entry table 宝物数据条目
---@param Pending table|nil 移除本件宝物后的待鉴定列表，省略时使用当前列表
---@return table|nil 新增的成品记录，未入包时为空
function UGCPlayerState:AddAppraisedTreasure(Entry, Pending)
    if not UGCGameSystem.IsServer() then return end
    Pending = Pending or self.IncubatingTreasures
    if not Pending or not self:HasTreasureBagSpace(false) then return end
    local Items = {}
    for I, Item in ipairs(self.TreasureBag) do Items[I] = Item end
    local Result = { TypeID = Entry.TypeID, Scale = Entry.Scale, Hidden = Entry.Hidden, TraitMask = Entry.TraitMask or 0, MutationMask = Entry.MutationMask or 0, TableID = 0 }
    Items[#Items + 1] = Result
    local Atlas = UGCPlayerState.BuildTreasureAtlas(self.TreasureAtlas, { Result })
    if not self:SaveAppraisalTransfer(Pending, TreasureBagKey, UGCPlayerState.PackAppraisalItems(Items, false), Atlas) then return end
    self.IncubatingTreasures, self.TreasureBag = Pending, Items
    self:PublishTreasureAtlas(Atlas)
    return Result
end

-- 展演生成成功后立即入档。即使在点「收入背包」前掉线，重登也只有一件成品。
--- 完成鉴定并登记成品。
--- 执行端：仅服务端
---@param Actor BP_OriginalTreasure_Base_C 原始宝物实例
---@param Treasure BP_Treasure_Base_C 成品宝物实例
---@return boolean 是否完成鉴定
function UGCPlayerState:CompleteTreasureAppraisal(Actor, Treasure)
    if not UGCGameSystem.IsServer() then return false end
    local Entry = Actor.AppraisalEntry
    if not Entry or Entry.Actor ~= Actor or not self.IncubatingTreasures or not self.TreasureBag
        or Actor.IncubateOwnerKey ~= UGCGameSystem.GetPlayerKeyByPlayerState(self) then return false end
    local Pending = {}
    for _, Item in ipairs(self.IncubatingTreasures) do
        if Item ~= Entry then Pending[#Pending + 1] = Item end
    end
    if #Pending ~= #self.IncubatingTreasures - 1 then return false end
    local Result = self:AddAppraisedTreasure(Entry, Pending)
    if not Result then return false end
    Entry.Actor = nil
    Result.Actor = Treasure
    Treasure.ArchiveEntry = Result
    Treasure.ArchiveState = self
    Actor.CompletedEntry = Result
    return true
end

-- 入口和扣石前均校验鉴定记录、归属和展演状态。
--- 判断宝物是否仍在可变异的鉴定阶段。
--- 执行端：仅服务端
---@param Item table 宝物数据条目
---@return boolean 宝物是否仍在可变异的鉴定阶段
function UGCPlayerState:IsMutationAppraisalActive(Item)
    if not UGCGameSystem.IsServer() then return false end
    local Actor = Item and Item.Actor
    return UE.IsValid(Actor) and Actor.AppraisalEntry == Item and Actor:CanReceiveMutation()
        and Actor.IncubateOwnerKey == UGCGameSystem.GetPlayerKeyByPlayerState(self)
end

-- 仅服务端调用。先生成候选存档并检查容量，落盘前不改内存中的宝物。
--- 校验并保存宝物变异。
--- 执行端：仅服务端
---@param PC UGCPlayerController_C 所属玩家控制器
---@param Item table 宝物数据条目
---@param Row table 对应的数据表配置行
---@param bGM boolean 是否由 GM 指令触发
---@return string|nil 操作提示
---@return boolean|nil 变异成功时为 true
function UGCPlayerState:ApplyTreasureMutation(PC, Item, Row, bGM)
    if not UGCGameSystem.IsServer() then return end
    if not self.bArchiveInited or self.bMutationBusy or self.bMutationBlocked
        or not UE.IsValid(PC) or UGCGameSystem.GetPlayerStateByPlayerController(PC) ~= self
        or not Item or not Row then return "当前无法变异" end
    local Items, Key = self.IncubatingTreasures, IncubatingKey
    if bGM then
        if not UGCGameSystem.IsEnableGM(PC) or Item.TableID ~= 0 then return "当前无法进行 GM 变异" end
        Items, Key = self.TreasureBag, TreasureBagKey
    elseif not self:IsMutationAppraisalActive(Item) then
        return "只能在开始鉴定后、点击完成鉴定前使用变异石，未消耗道具"
    end
    local bFound = false
    for _, Entry in ipairs(Items or {}) do
        if Entry == Item then bFound = true break end
    end
    if not bFound then return "宝物记录已变化，请重新选择" end
    local NewMask, Reason = GameData.NextMutationMask(Item.MutationMask or 0, Row)
    if not NewMask then return Reason end
    local Saved = UGCPlayerState.PackAppraisalItems(Items, not bGM, nil, Item, NewMask)
    if not self:IsSingleSaveSizeEnough(Saved) or not self:IsTotalSizeEnough(Key, Saved) then
        return "存档空间不足，未消耗道具"
    end
    self.bMutationBusy = true
    if not bGM then
        if not UGCBackpackSystemV2.CheckInitPersistCompleted(PC)
            or (UGCBackpackSystemV2.GetItemCountV2(PC, Row.ItemID) or 0) < 1
            or PC:YXRemoveItem(Row.ItemID, 1) ~= 1 then
            self.bMutationBusy = nil
            return "变异石不足或扣除失败"
        end
        if Row.Probability < 1 and UGCMathUtility.RandomFloat() >= Row.Probability then
            self.bMutationBusy = nil
            return Row.MutationName .. "变异失败，消耗一枚变异石，原属性保留"
        end
    end
    local bSaved = self:SaveDataByKey(Key, Saved)
    if bSaved then
        Item.MutationMask = NewMask
    elseif not bGM and PC:YXAddItem(Row.ItemID, 1) ~= 1 then
        self.bMutationBlocked = true
        ugcprint("[UGCPlayerState] 变异石返还失败 UID=" .. tostring(self:GetArchiveUID()) .. " ItemID=" .. Row.ItemID)
    end
    self.bMutationBusy = nil
    if self.bMutationBlocked then return "存档和返还失败，已暂停变异，请联系管理员" end
    if not bSaved then return "变异未保存，未消耗道具" end
    return Row.MutationName .. "变异成功", true
end

-- 批量换展不改变宝物格号。新展品与被换下的展品、快捷栏一并提交。
function UGCPlayerState:SaveDisplayPlan(Plan)
    if not UGCGameSystem.IsServer() then return false end
    local Saved = UGCPlayerState.PackAppraisalItems(self.TreasureBag, false)
    local Bar = self:GetQuickBar()
    local Layout
    if Bar and Bar.bRemoveDisplayedTreasure ~= false and self.QuickLayout then
        Layout = {}
        for I, Value in ipairs(self.QuickLayout) do Layout[I] = Value end
    end
    for _, Move in ipairs(Plan) do
        if Move.OldSlot then Saved[(Move.OldSlot - 1) * TreasureRecordWidth + 4] = 0 end
        Saved[(Move.Slot - 1) * TreasureRecordWidth + 4] = Move.ID
        local Pos = Layout and QuickItem.Find(Layout, QuickItem.Treasure(false, Move.Slot))
        if Pos then Layout[Pos] = QuickItem.Empty end
    end
    if not self:WriteBagChanges({[TreasureBagKey] = Saved}, Layout) then return false end
    if Layout then self.QuickLayout = Layout end
    for _, Move in ipairs(Plan) do
        if Move.OldSlot then self.TreasureBag[Move.OldSlot].TableID = 0 end
        self.TreasureBag[Move.Slot].TableID = Move.ID
    end
    return true
end

--- 保存成品的展台位置。
---@param Entry table 宝物数据条目
---@param TableID number 展台编号，0 表示未摆放
---@param bPlacing boolean 是否正在摆上展台
---@return boolean 是否保存成功
function UGCPlayerState:SaveTreasureDisplay(Entry, TableID, bPlacing)
    if not UGCGameSystem.IsServer() then return false end
    if not self.TreasureBag or not Entry then return false end
    for I, Item in ipairs(self.TreasureBag) do
        if Item == Entry then
            -- 从未编号展台取回时，存档 ID 虽然仍为 0，也要先确认背包有空位。
            if not bPlacing and TableID == 0 and not GameData.OccupiesTreasureBagSlot(Item)
                and not self:HasTreasureBagSpace(false) then return false end
            -- 下一帧读取放置结果，兼容没有编号的展台。
            UGCTimerUtility.CreateLuaTimer(QuickBarRefreshDelay, function()
                if not UE.IsValid(self) then return end
                local Bar = self:GetQuickBar()
                if Bar then Bar:Publish(self) end
            end, false)
            -- 放置和快捷引用一起保存。这里没有删除背包项，后续格号保持不变。
            local Bar = self:GetQuickBar()
            local Ref = QuickItem.Treasure(false, I)
            local Pos = bPlacing and Bar and Bar.bRemoveDisplayedTreasure ~= false
                and self.QuickLayout and QuickItem.Find(self.QuickLayout, Ref)
            if not Pos and Item.TableID == TableID then return true end
            local Saved = UGCPlayerState.PackAppraisalItems(self.TreasureBag, false)
            local Offset = (I - 1) * TreasureRecordWidth + 4
            Saved[Offset] = TableID
            if Pos then
                local Layout = {}
                for J, Value in ipairs(self.QuickLayout) do Layout[J] = Value end
                Layout[Pos] = QuickItem.Empty
                if not self:WriteBagChanges({[TreasureBagKey]=Saved}, Layout) then return false end
                self.QuickLayout = Layout
            elseif not self:IsSingleSaveSizeEnough(Saved) or not self:IsTotalSizeEnough(TreasureBagKey, Saved)
                or not self:SaveDataByKey(TreasureBagKey, Saved) then return false end
            Item.TableID = TableID
            return true
        end
    end
    return false
end

-- 写成功后才替换缓存，失败时旧存档和手持物都保留。
--- 将场景原始宝物存入背包。
--- 执行端：仅服务端
---@param OriginalTreasure BP_OriginalTreasure_Base_C 原始宝物实例
---@return boolean 是否成功入包
---@return string|nil 入包失败原因
function UGCPlayerState:StoreOriginalTreasure(OriginalTreasure)
    if not UGCGameSystem.IsServer() then return false end
    if not self.bArchiveInited or not self.OriginalTreasureBag or not UE.IsValid(OriginalTreasure)
        or OriginalTreasure.BagSlot or OriginalTreasure.bStoredInBag or not OriginalTreasure:IsHeld()
        or not OriginalTreasure:IsHeldByKey(UGCGameSystem.GetPlayerKeyByPlayerState(self)) then return false end
    local Entry = UGCPlayerState.MakeOriginalTreasure(OriginalTreasure.TypeID, OriginalTreasure.OriginalTreasureScale, GameData.TreasureVariant(OriginalTreasure))
    local Config = OriginalTreasure.Config
    local Expected
    if Config and OriginalTreasure.bIsCoffin then
        Expected = -Config.CoffinID
    elseif Config then
        Expected = tonumber(Config.TypeID or Config.ID)
    end
    if not Entry or Expected ~= Entry.TypeID then
        ugcprint("[UGCPlayerState] 原始宝物数据无效 TypeID=" .. tostring(OriginalTreasure.TypeID)
            .. " Scale=" .. tostring(OriginalTreasure.OriginalTreasureScale))
        return false
    end

    return self:AddOriginalTreasure(Entry)
end

-- 大厅入包和 GM 发放共用容量、写档和同步流程。
--- 向原始宝物背包添加记录。
--- 执行端：仅服务端
---@param Entry table 宝物数据条目
---@return boolean 是否添加成功
---@return string|nil 添加失败原因
function UGCPlayerState:AddOriginalTreasure(Entry)
    if not UGCGameSystem.IsServer() then return false end
    if not self.bArchiveInited or not self.OriginalTreasureBag then return false, "背包尚未就绪" end
    if not self:HasTreasureBagSpace(true) then return false, "原始宝物背包已满，请先出售或鉴定" end
    local Items = {}
    for i, Item in ipairs(self.OriginalTreasureBag) do Items[i] = Item end
    Items[#Items + 1] = Entry
    local Saved = UGCPlayerState.PackOriginalTreasures(Items)
    if not self:IsSingleSaveSizeEnough(Saved) or not self:IsTotalSizeEnough(OriginalTreasureBagKey, Saved)
        or not self:SaveDataByKey(OriginalTreasureBagKey, Saved) then
        ugcprint("[UGCPlayerState] 原始宝物写档失败 PlayerKey=" .. tostring(UGCGameSystem.GetPlayerKeyByPlayerState(self)) .. " TypeID=" .. Entry.TypeID)
        return false
    end
    self.OriginalTreasureBag = Items
    self:SyncOriginalTreasures()
    return true
end

-- 仅供本文件使用。新玩家从一级跑步机和一级铲子开始，拖尾 ID 为 0 时没有加成。
--- 加载训练等级。
function UGCPlayerState:LoadTrainingLevels()
    if not UGCGameSystem.IsServer() then return end
    local ShovelLevel = tonumber(self:GetDataByKey(ShovelLevelKey, 1))
    self.ShovelLevel = UGCPlayerState.IsValidShovelLevel(ShovelLevel) and ShovelLevel or 1
    local Level = tonumber(self:GetDataByKey("RunningMachineLevel", StealXConfig.RunningMachine.InitialLevel))
    local TrackID = tonumber(self:GetDataByKey("TrackID", 0))
    self.RunningMachineLevel = Level and GameData.GetRunningMachineConfig(Level) and Level or StealXConfig.RunningMachine.InitialLevel
    self:RefreshRunningMachineLevel()
    self.TrackID = TrackID and TrackID > 0 and TrackID <= 2147483647 and TrackID % 1 == 0 and TrackID or 0
end

-- 认领与读档顺序不固定，两处都尝试刷新。
--- 刷新跑步机等级。
--- 执行端：仅服务端
function UGCPlayerState:RefreshRunningMachineLevel()
    if not UGCGameSystem.IsServer() or not self.RunningMachineLevel then return end
    local PC = UGCGameSystem.GetPlayerControllerByPlayerState(self)
    local Comp = UE.IsValid(PC) and PC.YXTerritoryComponent or nil
    local Machine = UE.IsValid(Comp) and Comp:GetOwnedRunningMachine() or nil
    if not Machine then return end
    local Training = PC.YXRunningMachineComponent
    if UE.IsValid(Training) and Training.ActiveMachine == Machine then
        Training:RefreshActiveLevel(self.RunningMachineLevel)
    else
        Machine:SetMachineLevel(self.RunningMachineLevel)
    end
end

-- 按实时余额结算，未落盘的展台收益与新等级一起保存。
function UGCPlayerState:TryUpgradeRunningMachine(ShownLevel, ShownCost)
    if not UGCGameSystem.IsServer() then return end
    if not self.bArchiveInited or self.bCoinsEnding or not self:GetCoins() then
        return "金币存档尚未就绪"
    end
    local Level, Cost, Reason = GameData.GetRunningMachineUpgrade(self.RunningMachineLevel)
    if not Level then return "跑步机" .. Reason end
    if ShownLevel ~= self.RunningMachineLevel or ShownCost ~= Cost then
        return "升级信息已变化，请重新确认"
    end
    local Price = GameData.FormatCoins(Cost)
    if not self:HasCoins(Cost) then return "金币不足，升级需要 " .. Price .. " 金币" end
    local Balance = BigNumber.Subtract(self.PlayerCoins, Cost)
    if not Balance or not self:WriteBagChanges({[CoinArchiveKey] = Balance, RunningMachineLevel = Level}) then
        return "跑步机升级保存失败，未扣除金币"
    end
    self.PlayerCoins, self.bCoinsDirty = Balance, false
    self.RunningMachineLevel = Level
    self:RefreshRunningMachineLevel()
    return "跑步机已升至 " .. Level .. " 级，消耗 " .. Price .. " 金币"
end

--- 更新跑步机等级。
--- 执行端：仅服务端
---@param Level number 跑步机等级
---@return boolean 等级是否更新成功
function UGCPlayerState:SetRunningMachineLevel(Level)
    if not UGCGameSystem.IsServer() or not self.bArchiveInited then return false end
    if type(Level) ~= "number" or not GameData.GetRunningMachineConfig(Level) then return false end
    if self.RunningMachineLevel ~= Level then
        if not self:SaveDataByKey("RunningMachineLevel", Level) then return false end
        self.RunningMachineLevel = Level
    end
    self:RefreshRunningMachineLevel()
    return true
end

-- 仅供本文件使用。等级对应表中的 int32，外观和技能等级上限不影响存档。
function UGCPlayerState.IsValidShovelLevel(Level)
    return type(Level) == "number" and Level >= 1 and Level <= 2147483647 and Level % 1 == 0
end

-- 所有挖掘武器共用此等级。写档成功后，下一次命中使用新配置。
function UGCPlayerState:SetShovelLevel(Level)
    if not UGCGameSystem.IsServer() then return false end
    if not self.bArchiveInited or not UGCPlayerState.IsValidShovelLevel(Level) then return false end
    if self.ShovelLevel == Level then return true end
    if not self:SaveDataByKey(ShovelLevelKey, Level) then return false end
    self.ShovelLevel = Level
    return true
end

-- 服务端读档前可能已经踩上跑步机。按顺序重放这段时间的增减或直接设置。
--- 加载面板速度存档。
--- 执行端：仅服务端
function UGCPlayerState:LoadPanelSpeed()
    if not UGCGameSystem.IsServer() then return end
    local Value = BigNumber.ParseDecimal(self:GetDataByKey(SpeedArchiveKey, InitialPanelSpeed))
    local bInvalid = not Value
    self.bSpeedArchiveInvalid = bInvalid
    if bInvalid then
        -- 异常存档不能用默认值覆盖。仅在明确设置新值后恢复写入。
        ugcprint("[OLA] type=error module=PanelSpeed side=server event=load reason=invalid_archive_value")
        Value = InitialPanelSpeed
    end
    local Current = Value
    for _, Change in ipairs(self.PendingSpeedChanges or {}) do
        if not Change.bAdd then self.bSpeedArchiveInvalid = false end
        -- 同额收益逐步重放，接近位数上限时只拒绝超限的那几步。
        for _ = 1, Change.Count or 1 do
            local Next = self:CalculatePanelSpeed(Current, Change.Value, Change.bAdd)
            if not Next then
                ugcprint("[OLA] type=error module=PanelSpeed side=server event=replay reason=overflow")
                break
            end
            Current = Next
        end
    end
    self.PendingSpeedChanges = nil
    self.PlayerPanelSpeed = Current
    self.bSpeedDirty = not self.bSpeedArchiveInvalid and (bInvalid or Current ~= Value)
    if not self.bRunningMachine then self:SavePanelSpeed() end
end

-- 仅供本文件使用。直接设置与增减共用同一套校验和精度上限。
--- 计算调整后的面板速度。
--- 执行端：仅服务端
---@param Current string|number 当前面板速度 S
---@param Value string|number 面板速度 S
---@param bAdd boolean 为 true 时累加，为 false 时直接赋值
---@return string|nil 新面板速度 S
---@return string|nil 本次调整使用的数值
function UGCPlayerState:CalculatePanelSpeed(Current, Value, bAdd)
    if not UGCGameSystem.IsServer() then return end
    local Amount = BigNumber.ParseDecimal(Value, bAdd)
    if not Amount then return end
    if bAdd then return BigNumber.AdjustDecimal(Current, Amount), Amount end
    return Amount, Amount
end

--- 修改并同步面板速度。
--- 执行端：仅服务端
---@param Value string|number 面板速度 S
---@param bAdd boolean 为 true 时累加，为 false 时直接赋值
---@return string|nil 更新后的面板速度 S
function UGCPlayerState:ChangePanelSpeed(Value, bAdd)
    if not UGCGameSystem.IsServer() then return end
    if bAdd and self.bSpeedArchiveInvalid then return end
    local Current = self:GetPanelSpeed()
    local Target, Amount = self:CalculatePanelSpeed(Current, Value, bAdd)
    if not Target then return end

    if not self.bArchiveInited then
        -- 读档前的扣减即使暂时扣到 0，也要对真实存档重放。绝对设置覆盖之前的操作。
        local Pending = bAdd and self.PendingSpeedChanges or {}
        local Last = Pending[#Pending]
        if Last and Last.bAdd and Last.Value == Amount then
            Last.Count = (Last.Count or 1) + 1
        else
            table.insert(Pending, {Value = Amount, bAdd = bAdd})
        end
        self.PendingSpeedChanges = Pending
    end
    if Target ~= Current or self.bSpeedArchiveInvalid then
        self.bSpeedArchiveInvalid = false
        self.PlayerPanelSpeed = Target
        self.bSpeedDirty = true
        if not self.bRunningMachine then self:SavePanelSpeed() end
    end
    return Target
end

-- 从上机开始计时，步进不会重置三秒窗口。离机时立即提交尾段。
--- 更新跑步机训练状态。
--- 执行端：仅服务端
---@param bRunning boolean 是否正在跑步
function UGCPlayerState:SetRunningMachineState(bRunning)
    if not UGCGameSystem.IsServer() then return end
    self.bRunningMachine = bRunning
    self:StopSpeedSaveTimer()
    if self.bSpeedEnding then return end
    if not bRunning then
        self:SavePanelSpeed()
        return
    end
    self.SpeedSaveTimer = UGCTimerUtility.CreateLuaTimer(SpeedSaveInterval, function()
        if UE.IsValid(self) and self.bRunningMachine then self:SavePanelSpeed() end
    end, true, nil, SpeedSaveInterval, false, false)
end

--- 停止速度存档定时器。
--- 执行端：仅服务端
function UGCPlayerState:StopSpeedSaveTimer()
    if not UGCGameSystem.IsServer() then return end
    if self.SpeedSaveTimer then
        UGCTimerUtility.RemoveLuaTimer(self.SpeedSaveTimer)
        self.SpeedSaveTimer = nil
    end
end

--- 保存当前面板速度。
--- 执行端：仅服务端
---@param bRetry boolean|nil 是否为重试保存
---@return boolean 是否保存成功
function UGCPlayerState:SavePanelSpeed(bRetry)
    if not UGCGameSystem.IsServer() then return false end
    if not self.bSpeedDirty then return true end
    if not self.bArchiveInited then return false end
    if not self.bRunningMachine then self:StopSpeedSaveTimer() end
    if not self:SaveDataByKey(SpeedArchiveKey, self.PlayerPanelSpeed) then
        -- 训练中由下个周期重试，离机后单独补写一次最新值。
        if not self.bRunningMachine and not self.bSpeedEnding and not bRetry then
            self.SpeedSaveTimer = UGCTimerUtility.CreateLuaTimer(SpeedSaveInterval, function()
                if not UE.IsValid(self) or self.bSpeedEnding or self.bRunningMachine then return end
                self.SpeedSaveTimer = nil
                self:SavePanelSpeed(true)
            end, false)
        end
        return false
    end
    self.bSpeedDirty = false
    return true
end

-- 仅本文件使用。存档成功读回后才开放力量训练。
function UGCPlayerState:LoadStrength()
    if not UGCGameSystem.IsServer() then return end
    local Saved = self:GetDataByKey(StrengthArchiveKey)
    if Saved == nil then
        local GameState = UGCGameSystem.GetGameState()
        if GameState and UE.IsValid(GameState) then
            Saved = BigNumber.ParseConfig(GameState.InitialPanelStrength)
        end
        Saved = Saved or DefaultPanelStrength
    end
    local Value = BigNumber.Normalize(Saved)
    if not Value then
        ugcprint("[OLA] type=error module=Strength side=server event=load reason=invalid_archive_value")
        return
    end
    local Level = tonumber(self:GetDataByKey("DumbbellLevel", 1))
    self.DumbbellLevel = Level and Level >= 1 and Level <= 12 and Level % 1 == 0 and math.floor(Level) or 1
    self.PlayerStrength = Value
    self.bStrengthLoaded = true
end

-- 蓝图填写额外百分数，三个来源独立换算后相加，结算仍以 10000 为一倍。
function UGCPlayerState:GetDumbbellRateBP()
    if not UGCGameSystem.IsServer() then return end
    return 10000 + (BigNumber.PercentToBP(self.StrengthBonusPercent) or 0)
        + (BigNumber.PercentToBP(self.PurchasedTrainingBonusPercent) or 0)
        + (BigNumber.PercentToBP(self.EventStrengthBonusPercent) or 0)
end

function UGCPlayerState:AddStrength(Amount)
    if not UGCGameSystem.IsServer() then return false end
    if not self.bStrengthLoaded then return false end
    return self:SetStrength(BigNumber.Add(self.PlayerStrength, Amount))
end

-- 训练增量和 GM 设置共用同一份同步值及延迟存档。
function UGCPlayerState:SetStrength(Value)
    if not UGCGameSystem.IsServer() or not self.bStrengthLoaded then return false end
    local Next = BigNumber.Normalize(Value)
    if not Next or Next == self.PlayerStrength then return false end

    self.PlayerStrength = Next
    self.bStrengthDirty = true
    self:ScheduleStrengthSave(StrengthSaveInterval, 0)
    return true
end

-- 仅本文件使用。合并等待期间的增量，回调始终保存最新的力量值。
function UGCPlayerState:ScheduleStrengthSave(Delay, RetryCount)
    if not UGCGameSystem.IsServer() then return end
    if self.bStrengthEnding or self.StrengthSaveTimer then return end
    local Timer
    Timer = UGCTimerUtility.CreateLuaTimer(Delay, function()
        if not UE.IsValid(self) or self.bStrengthEnding or self.StrengthSaveTimer ~= Timer then return end
        self.StrengthSaveTimer = nil
        self:SaveStrength(RetryCount)
    end, false, nil, Delay, false, false)
    self.StrengthSaveTimer = Timer
end

function UGCPlayerState:SaveStrength(RetryCount)
    if not UGCGameSystem.IsServer() then return false end
    if self.StrengthSaveTimer then
        UGCTimerUtility.RemoveLuaTimer(self.StrengthSaveTimer)
        self.StrengthSaveTimer = nil
    end
    if not self.bStrengthDirty then return true end
    if not self.bStrengthLoaded then return false end
    if not self:SaveDataByKey(StrengthArchiveKey, self.PlayerStrength) then
        RetryCount = RetryCount or 0
        if RetryCount < StrengthRetryLimit and not self.bStrengthEnding then
            self:ScheduleStrengthSave(StrengthRetryInterval, RetryCount + 1)
        else
            ugcprint("[OLA] type=error module=Strength side=server event=save reason=write_failed retries=" .. RetryCount)
        end
        return false
    end

    self.bStrengthDirty = false
    return true
end

function UGCPlayerState:OnRep_PlayerStrength()
    if UGCGameSystem.IsServer() then return end
    if self.StrengthChangedDelegate then self.StrengthChangedDelegate:Broadcast(self.PlayerStrength) end
end

function UGCPlayerState:OnRep_StrengthTrainingState()
    if UGCGameSystem.IsServer() then return end
    if self.StrengthTrainingChangedDelegate then
        self.StrengthTrainingChangedDelegate:Broadcast(self.StrengthTrainingState)
    end
end

-- 业务方注册自己的落盘函数，归档时统一执行
function UGCPlayerState:AddArchiveFlushHandler(Handler, HandlerSelf)
    if not self.ArchiveFlushHandlers then
        self.ArchiveFlushHandlers = {}
    end
    table.insert(self.ArchiveFlushHandlers, { Handler = Handler, Self = HandlerSelf })
end

-- 归档必须早于结算：结算后保存会丢档
function UGCPlayerState:FlushArchive()
    if not UGCGameSystem.IsServer() then return false end
    if not self.bArchiveInited then
        ugcprint("[YXArchive] 存档未就绪, 跳过归档")
        return false
    end
    local bSaved = self:SaveStrength()
    if not self:SaveCoins() then bSaved = false end
    if not self:SavePendingAppraisals() then bSaved = false end
    if not self:RetryCoffinSave() then bSaved = false end
    if not self:SavePanelSpeed() then bSaved = false end
    for _, Item in ipairs(self.ArchiveFlushHandlers or {}) do
        local bOk, Result = pcall(Item.Handler, Item.Self)
        if not bOk or Result == false then
            bSaved = false
            if not bOk then ugcprint("[YXArchive] 归档处理器异常 " .. tostring(Result)) end
        end
    end
    if bSaved then
        ugcprint("[YXArchive] 归档完成")
    else
        ugcprint("[OLA] type=error module=YXArchive side=server event=flush reason=incomplete")
    end
    return bSaved
end
-- ==================== 存档（仅服务端） ====================



function UGCPlayerState:OnPlayerExit(...)
    local Args = { ... }
    local MyKey = UGCGameSystem.GetPlayerKeyByPlayerState(self)
    -- 打印全部参数：PlayerKey 的位置从未实测过，真机验证靠这行定位
    ugcprint("[YXArchive] OnPlayerExit 参数个数=" .. tostring(#Args)
        .. " 参数1=" .. tostring(Args[1]) .. " 参数2=" .. tostring(Args[2])
        .. " 本机Key=" .. tostring(MyKey))
    if MyKey ~= Args[1] then return end
    self:FlushArchive()
end


-- 销毁期清理：反注册全局消息监听、取消未完成的就绪轮询定时器
function UGCPlayerState:ClearArchiveListeners()
    local function UnListen(Listener, Message, bUserDefined)
        if Listener == nil or Message == nil then return end
        -- DSCloseNotify 索引取自 UserDefinedMessages、注册却走内置 ListenGlobalMessage，
        -- 平台文档要求自定义消息用 UnListenUserDefinedMessage：两个都试，日志能看出哪个生效
        local Apis = { UGCGenericMessageSystem.UnListenMessage }
        if bUserDefined then
            table.insert(Apis, 1, UGCGenericMessageSystem.UnListenUserDefinedMessage)
        end
        for _, Api in ipairs(Apis) do
            local Ok, Ret = pcall(Api, Listener, Message)
            if not Ok then
                ugcprint("[YXArchive] 反注册消息监听失败 " .. tostring(Ret))
                return
            end
            if type(Ret) == "number" and Ret >= 1 then
                ugcprint("[YXArchive] 反注册消息监听成功 ret=" .. tostring(Ret))
                return
            end
            if type(Ret) ~= "number" then
                ugcprint("[YXArchive] 反注册消息监听返回异常 ret=" .. tostring(Ret))
                return
            end
        end
        ugcprint("[YXArchive] 反注册消息监听未匹配")
    end
    for _, Msg in ipairs(self.ArchiveMessages or {}) do
        UnListen(self.ArchiveMsgListener, Msg)
    end
    self.ArchiveMessages = nil
    self.ArchiveMsgListener = nil
    UnListen(self, self.ArchiveDSCloseMessage, true)
    self.ArchiveDSCloseMessage = nil
    if self.ArchiveReadyTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ArchiveReadyTimer)
        self.ArchiveReadyTimer = nil
    end
    ugcprint("[YXArchive] 监听与轮询定时器已清理")
end

function UGCPlayerState:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        if self.CoffinTimer then
            UGCTimerUtility.RemoveLuaTimer(self.CoffinTimer)
            self.CoffinTimer = nil
        end
        for _, Item in ipairs(self.CoffinDrops or {}) do UGCPlayerState.RemoveCoffinActor(Item) end
        self.PendingOriginalTreasure = nil
        self.bCoinsEnding = true
        if self.CoinSaveTimer then
            UGCTimerUtility.RemoveLuaTimer(self.CoinSaveTimer)
            self.CoinSaveTimer = nil
        end
        self.bStrengthEnding = true
        self.bSpeedEnding = true
        self:StopSpeedSaveTimer()
        local guide = NewGuide.Manager()
        if guide then guide:ForgetPlayer(self) end
        self:FlushArchive()
        self:ClearArchiveListeners()
    end
    UGCPlayerState.SuperClass.ReceiveEndPlay(self) 
end

function UGCPlayerState:GetReplicatedProperties()
    return 
    "PlayerPanelSpeed",
    "bRunningMachine",
    "PlayerCoins",
    "PlayerStrength",
    "StrengthTrainingState"
end

function UGCPlayerState:GetAvailableServerRPCs()
    return
end

return UGCPlayerState
