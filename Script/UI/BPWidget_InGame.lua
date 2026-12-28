---@class BPWidget_InGame_C:UUserWidget
---@field BPWidget_CurSpeed BPWidget_CurSpeed_C
---@field BPWidget_IteractionButtons BPWidget_IteractionButtons_C
---@field BPWidget_ViewZooming BPWidget_ViewZooming_C
---@field Button_TreasureAtlas UButton
---@field Button_TreasureBag UButton
---@field CanvasPanel_Buttons UCanvasPanel
---@field CanvasPanel_Widgets UCanvasPanel
--Edit Below--
local BPWidget_InGame = { bInitDoOnce = false } 

--- 初始化局内界面。
--- 执行端：仅客户端
function BPWidget_InGame:Construct()
    if UGCGameSystem.IsServer() then return end
    self:LuaInit()
    if not UE.IsValid(self.QuickBar) then
        local Path = UGCGameSystem.GetUGCResourcesFullPath("Asset/UI/BPWidget_QuickBar.BPWidget_QuickBar_C")
        local Class = UE.LoadClass(Path)
        if not UE.IsValid(Class) then return end
        local Widget = UserWidget.NewWidgetObjectBP(UGCGameSystem.GetLocalPlayerController(), Class)
        if not UE.IsValid(Widget) then return end
        local Slot = self.CanvasPanel_Widgets:AddChildToCanvas(Widget)
        Slot:SetAnchors({Minimum=Vector2D.New(0,0), Maximum=Vector2D.New(1,1)})
        Slot:SetOffsets({Left=0, Top=0, Right=0, Bottom=0})
        Slot:SetZOrder(6)
        Widget:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
        self.QuickBar = Widget
    end
	
end

-- function BPWidget_InGame:Tick(MyGeometry, InDeltaTime)
-- end
--- 清理局内界面绑定。
--- 执行端：仅客户端
function BPWidget_InGame:Destruct()
    if UGCGameSystem.IsServer() or not self.bInitDoOnce then return end
    self.Button_TreasureBag.OnClicked:Remove(self.Button_TreasureBag_OnClicked, self)
    self.Button_TreasureAtlas.OnClicked:Remove(self.OpenAtlas, self)
    if UE.IsValid(self.QuickBar) then self.QuickBar:RemoveFromParent() end
    self.QuickBar = nil
    self.bInitDoOnce = false
end

--- 打开宝物图鉴。
--- 执行端：仅客户端
function BPWidget_InGame:OpenAtlas()
    if UGCGameSystem.IsServer() or not UE.IsValid(self) then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if UE.IsValid(PC) then PC.YXWidgetMangerComponent:ShowUIByName("TreasureAtlas") end
end
-- [Editor Generated Lua] function define Begin:
--- 初始化局内界面按钮。
--- 执行端：仅客户端
function BPWidget_InGame:LuaInit()
    if UGCGameSystem.IsServer() then return end
	if self.bInitDoOnce then
		return;
	end
	self.bInitDoOnce = true;
    self.Button_TreasureAtlas.OnClicked:Add(self.OpenAtlas, self)
	-- [Editor Generated Lua] BindingProperty Begin:
	-- [Editor Generated Lua] BindingProperty End;
	
	-- [Editor Generated Lua] BindingEvent Begin:
	self.Button_TreasureBag.OnClicked:Add(self.Button_TreasureBag_OnClicked, self);
	-- [Editor Generated Lua] BindingEvent End;
end

--- 点击按钮切换宝物背包。
--- 执行端：仅客户端
function BPWidget_InGame:Button_TreasureBag_OnClicked()
	ugcprint("[BPWidget_InGame] Button_TreasureBag_OnClicked")
	local PlayerController = UGCGameSystem.GetLocalPlayerController()
	PlayerController.YXWidgetMangerComponent:ShowUIByName("TreasureBag")
end

-- [Editor Generated Lua] function define End;

return BPWidget_InGame
