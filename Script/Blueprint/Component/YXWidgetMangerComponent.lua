---@class YXWidgetMangerComponent_C:ActorComponent
--Edit Below--
local YXWidgetMangerComponent = {}
local Delegate = require("common.Delegate")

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
        return
    end
    if Data.Widget ~= nil then
        return
    end
    local Widget = UserWidget.NewWidgetObjectBP(self:GetOwner(), UIClass)
    if Widget == nil then
        ugcprint("[YXWidgetMangerComponent:OnWidgetClassLoaded] 创建界面失败: " .. tostring(UIName))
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

return YXWidgetMangerComponent
