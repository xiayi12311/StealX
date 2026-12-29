---@class YXWidgetMangerComponent_C:ActorComponent
--Edit Below--
local YXWidgetMangerComponent = {}
local Delegate = require("common.Delegate")

-- 商城界面注册名与移动锁来源
local CommerceShopName = "CommerceShop"
local CommerceShopLockSource = "Shop"

-- 界面初始化完成委托（参数：界面注册名）
YXWidgetMangerComponent.YXWidgetInitCompletedDelegate = Delegate.New()

-- 界面注册表：Res = 资源表 Key（YX_ResourceTable 的 UI 行），ZOrder 按段位约定
-- Tag = "bNotAutoCreate"：重界面不预创建，首次使用时再建
YXWidgetMangerComponent.WidgetTable = {}

function YXWidgetMangerComponent:ReceiveBeginPlay()
    YXWidgetMangerComponent.SuperClass.ReceiveBeginPlay(self)
    if self:GetOwner():HasAuthority() == false then
        self.WidgetTable =
        {
            PopupTips = {
                Res = "PopupTips",
                ZOrder = 12000,
                Widget = nil,
            },
            TreasureAtlas = {
                ClassPath = UGCGameSystem.GetUGCResourcesFullPath("Asset/UI/BPWidget_TreasureAtlas.BPWidget_TreasureAtlas_C"),
                ZOrder = 10000,
            },
            TreasureBag = {
                ClassPath = UGCGameSystem.GetUGCResourcesFullPath("Asset/UI/BPWidget_TreasureBag.BPWidget_TreasureBag_C"),
                ZOrder = 10000,
            },
            Shop = {
                ClassPath = UGCGameSystem.GetUGCResourcesFullPath("Asset/UI/BPWidget_TreasureShop.BPWidget_TreasureShop_C"),
                ZOrder = 10000,
            },
            CommerceShop = {
                Res = "ShopUI",
                ZOrder = 11999,
                Tag = "bNotAutoCreate",
            },
            DayNightCountdown = {
                Res = "DayNightCountdown",
                ZOrder = 10005,
                Visibility = ESlateVisibility.HitTestInvisible,
            },
            GuardianChaseWarning = {
                ClassPath = UGCGameSystem.GetUGCResourcesFullPath(
                    "Asset/UI/BPWidget_GuardianChaseWarning.BPWidget_GuardianChaseWarning_C"),
                ZOrder = 11900,
                Visibility = ESlateVisibility.HitTestInvisible,
                bSkipLifecycleCallbacks = true,
                Tag = "bNotAutoCreate",
            },
        }
        self.PendingShow = {}
        YX_Res.SelfCheck()
        self:PreloadWidgets()
        local owner = self:GetOwner()
        self:SetGuardianChaseWarning(owner.bGuardianChaseWarning == true)
        self.ChaseWarningChanged = owner:GetGuardianChaseWarningChanged()
        self.ChaseWarningChanged:Add(self.SetGuardianChaseWarning, self)
    end
end

function YXWidgetMangerComponent:ReceiveEndPlay()
    -- 组件销毁前先收尾商城会话，避免移动锁残留。
    self:CloseCommerceShop()
    if self.ChaseWarningChanged then
        self.ChaseWarningChanged:Remove(self.SetGuardianChaseWarning, self)
        self.ChaseWarningChanged = nil
    end
    -- 先清空注册和待显示请求，避免控件销毁回调重新打开界面。
    local Widgets = self.WidgetTable
    self.WidgetTable = {}
    self.PendingShow = {}
    for _, Data in pairs(Widgets or {}) do
        if UE.IsValid(Data.Widget) then
            Data.Widget:RemoveFromParent()
        end
    end
    YXWidgetMangerComponent.SuperClass.ReceiveEndPlay(self)
end

-- 仅供追击状态委托使用。
function YXWidgetMangerComponent:SetGuardianChaseWarning(bVisible)
    if UGCGameSystem.IsServer() then return end
    if bVisible then
        self:ShowUIByName("GuardianChaseWarning", true)
    else
        self:CloseUIByName("GuardianChaseWarning")
    end
end

-- 预创建：遍历非 bNotAutoCreate 的界面，异步加载类并创建到视口（初始 Collapsed）
function YXWidgetMangerComponent:PreloadWidgets()
    for UIName, Data in pairs(self.WidgetTable) do
        if Data.Tag ~= "bNotAutoCreate" then
            self:CreateWidgetAsync(UIName)
        end
    end
end

-- 异步创建界面：类加载完成后创建、挂视口、Collapsed，并广播初始化完成
function YXWidgetMangerComponent:CreateWidgetAsync(UIName)
    local Data = self.WidgetTable and self.WidgetTable[UIName]
    if Data == nil then
        ugcprint("[YXWidgetMangerComponent:CreateWidgetAsync] 未注册的界面: " .. tostring(UIName))
        return
    end
    if Data.Widget ~= nil or Data.bLoading then
        return
    end
    Data.bLoading = true
    local onLoaded = function(UIClass)
        if UE.IsValid(self) then self:OnWidgetClassLoaded(UIName, UIClass) end
    end
    if Data.ClassPath then
        if not UGCObjectUtility.AsyncLoadClass(Data.ClassPath, onLoaded, nil) then
            Data.bLoading = false
        end
    else
        YX_Res.GetAsync("UI", Data.Res, onLoaded)
    end
end

-- 界面类加载完成：创建实例并缓存
function YXWidgetMangerComponent:OnWidgetClassLoaded(UIName, UIClass)
    local Data = self.WidgetTable and self.WidgetTable[UIName]
    if Data == nil then
        return
    end
    Data.bLoading = false
    if UIClass == nil or not UGCObjectUtility.IsObjectValid(UIClass) then
        ugcprint("[YXWidgetMangerComponent:OnWidgetClassLoaded] 加载界面类失败: " .. tostring(UIName) .. " Res: " .. tostring(Data.Res))
        self:OnWidgetCreateFailed(UIName)
        return
    end
    if Data.Widget ~= nil then
        return
    end
    local Widget = UserWidget.NewWidgetObjectBP(self:GetOwner(), UIClass)
    if Widget == nil then
        ugcprint("[YXWidgetMangerComponent:OnWidgetClassLoaded] 创建界面失败: " .. tostring(UIName))
        self:OnWidgetCreateFailed(UIName)
        return
    end
    Widget:AddToViewport(Data.ZOrder)
    Widget:SetVisibility(ESlateVisibility.Collapsed)
    Data.Widget = Widget
    if UIName == "PopupTips" then
        Widget:BindTrapHold(self:GetOwner())
    end
    ugcprint("[YXWidgetMangerComponent] 界面创建完成: " .. tostring(UIName))

    self.YXWidgetInitCompletedDelegate:Broadcast(UIName)

    -- 异步创建期间请求过显示的界面，创建完成后补显示
    if self.PendingShow ~= nil and self.PendingShow[UIName] then
        self.PendingShow[UIName] = nil
        self:ShowUIByName(UIName, false)
    end
end

-- 取界面实例：有缓存直接返回；无缓存且 bCreateWhenNotFound 时发起异步创建，本次返回 nil
function YXWidgetMangerComponent:GetWidgetWithName(UIName, bCreateWhenNotFound)
    if bCreateWhenNotFound == nil then
        bCreateWhenNotFound = true
    end
    local Data = self.WidgetTable and self.WidgetTable[UIName]
    if Data == nil then
        return nil
    end
    if Data.Widget == nil and bCreateWhenNotFound then
        self:CreateWidgetAsync(UIName)
    end
    return Data.Widget
end

function YXWidgetMangerComponent:ShowUIByName(UIName, bCreateWhenNotFound)
    if self.WidgetTable == nil then return end
    if bCreateWhenNotFound == nil then
        bCreateWhenNotFound = true
    end
    local Widget = self:GetWidgetWithName(UIName, bCreateWhenNotFound)
    if Widget == nil then
        -- 异步创建中：加载完成后自动补显示
        if bCreateWhenNotFound and self.WidgetTable[UIName] ~= nil then
            self.PendingShow = self.PendingShow or {}
            self.PendingShow[UIName] = true
        end
        return
    end
    ugcprint("[YXWidgetMangerComponent:ShowUIByName] " .. tostring(UIName))
    local Data = self.WidgetTable[UIName]
    Widget:SetVisibility(Data.Visibility or ESlateVisibility.SelfHitTestInvisible)
    if not Data.bSkipLifecycleCallbacks and Widget.OnOpen then
        Widget:OnOpen()
    end
end

-- 关闭界面：置 Collapsed 并回调 OnClose（不创建未创建的界面）
function YXWidgetMangerComponent:CloseUIByName(UIName)
    if self.WidgetTable == nil then return end
    if self.PendingShow then self.PendingShow[UIName] = nil end
    local Data = self.WidgetTable[UIName]
    if Data == nil or Data.Widget == nil then
        return
    end
    ugcprint("[YXWidgetMangerComponent:CloseUIByName] " .. tostring(UIName))
    Data.Widget:SetVisibility(ESlateVisibility.Collapsed)
    if not Data.bSkipLifecycleCallbacks and Data.Widget.OnClose then
        Data.Widget:OnClose()
    end
end

-- 界面是否可视：只查 GetVisibility，Collapsed / Hidden 之外都算可视
function YXWidgetMangerComponent:IsInViewportByName(UIName)
    local Data = self.WidgetTable and self.WidgetTable[UIName]
    if Data == nil or Data.Widget == nil then
        return false
    end
    local Vis = Data.Widget:GetVisibility()
    return Vis ~= ESlateVisibility.Collapsed and Vis ~= ESlateVisibility.Hidden
end

-- 弹出Tips服务器端（发给本组件所属玩家的 PC）
function YXWidgetMangerComponent:ShowTipsUI_Server(InString)
    local PC = self:GetOwner()
    local GS = UGCGameSystem.GetGameState()
    if PC == nil or GS == nil or GS.YX_RPCComponent == nil then
        ugcprint("[YXWidgetMangerComponent:ShowTipsUI_Server] 取不到 PC 或 GameState 上的 YX_RPCComponent")
        return
    end
    GS.YX_RPCComponent:SendToClientUnreliable(PC, "S2C_ShowTipsUI", InString)
end

-- 弹出Tips
function YXWidgetMangerComponent:ShowTipsUI(InString)
    local Widget = self:GetWidgetWithName("PopupTips")
    if Widget == nil then
        return
    end
    if Widget.ShowTipsUI == nil then
        ugcprint("[YXWidgetMangerComponent:ShowTipsUI] PopupTips 未实现 ShowTipsUI")
        return
    end
    Widget:ShowTipsUI(InString)
end

-- 界面类加载或创建失败：清掉待显示请求，商城会话同步收尾，避免卡住移动锁。
function YXWidgetMangerComponent:OnWidgetCreateFailed(UIName)
    if self.PendingShow then self.PendingShow[UIName] = nil end
    if UIName == CommerceShopName then
        self:CloseCommerceShop()
    end
end

-- 打开商城：先停移再显示，界面异步就绪后补显示；重复进入只开一次。
function YXWidgetMangerComponent:OpenCommerceShop(ShopActor)
    if UGCGameSystem.IsServer() then return end
    if self.WidgetTable == nil or self.WidgetTable[CommerceShopName] == nil then
        ugcprint("[YXWidgetMangerComponent:OpenCommerceShop] 商城界面未注册")
        return
    end
    if self.CommerceShopActor or not UE.IsValid(ShopActor) then return end
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) or not UE.IsValid(GameState.YX_RPCComponent) then
        ugcprint("[YXWidgetMangerComponent:OpenCommerceShop] 取不到 GameState 上的 YX_RPCComponent")
        return
    end
    self.CommerceShopActor = ShopActor
    self:BindCommerceShopPawn()
    GameState.YX_RPCComponent:S2C_SetControlLock(true, CommerceShopLockSource)
    ugcprint("[YXWidgetMangerComponent:OpenCommerceShop] 商摊=" .. tostring(ShopActor))
    self:ShowUIByName(CommerceShopName)
    local Data = self.WidgetTable[CommerceShopName]
    if not Data or (not Data.Widget and not Data.bLoading) then
        self:OnWidgetCreateFailed(CommerceShopName)
    end
end

-- 关闭商城：无参是主动关闭，带商摊参数是商摊侧清理；只释放商城持有的锁。
function YXWidgetMangerComponent:CloseCommerceShop(ShopActor)
    if UGCGameSystem.IsServer() then return end
    if not self.CommerceShopActor or (ShopActor and ShopActor ~= self.CommerceShopActor) then return end
    -- 先清标记再关界面：界面 OnClose 会回调本函数，靠标记避免递归。
    self.CommerceShopActor = nil
    self:UnbindCommerceShopPawn()
    self:ReleaseCommerceShopLock()
    ugcprint("[YXWidgetMangerComponent:CloseCommerceShop] 商摊=" .. tostring(ShopActor))
    self:CloseUIByName(CommerceShopName)
end

function YXWidgetMangerComponent:ReleaseCommerceShopLock()
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) or not UE.IsValid(GameState.YX_RPCComponent) then return end
    GameState.YX_RPCComponent:S2C_SetControlLock(false, CommerceShopLockSource)
end

-- 商城打开期间监听本机角色：强制传送或角色销毁时收尾本次交互。
function YXWidgetMangerComponent:BindCommerceShopPawn()
    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    if not UE.IsValid(Pawn) or self.CommerceShopPawn == Pawn then return end
    self:UnbindCommerceShopPawn()
    self.CommerceShopPawn = Pawn
    local Ok, Err = pcall(function()
        Pawn.OnPlayerTeleport:Add(self.OnCommerceShopPawnTeleport, self)
        Pawn.OnEndPlay:Add(self.OnCommerceShopPawnEndPlay, self)
    end)
    if not Ok then
        ugcprint("[YXWidgetMangerComponent:BindCommerceShopPawn] 绑定角色事件失败: " .. tostring(Err))
    end
end

function YXWidgetMangerComponent:UnbindCommerceShopPawn()
    local Pawn = self.CommerceShopPawn
    self.CommerceShopPawn = nil
    if not UE.IsValid(Pawn) then return end
    pcall(function()
        Pawn.OnPlayerTeleport:Remove(self.OnCommerceShopPawnTeleport, self)
        Pawn.OnEndPlay:Remove(self.OnCommerceShopPawnEndPlay, self)
    end)
end

function YXWidgetMangerComponent:OnCommerceShopPawnTeleport()
    self:CloseCommerceShop()
end

-- 角色正在销毁，委托随之失效，只收尾不再解绑。
function YXWidgetMangerComponent:OnCommerceShopPawnEndPlay()
    self.CommerceShopPawn = nil
    self:CloseCommerceShop()
end

return YXWidgetMangerComponent
