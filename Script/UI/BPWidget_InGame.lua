---@class BPWidget_InGame_C:UUserWidget
---@field BPWidget_CurSpeed BPWidget_CurSpeed_C
---@field BPWidget_IteractionButtons BPWidget_IteractionButtons_C
---@field BPWidget_ViewZooming BPWidget_ViewZooming_C
---@field Button_TreasureBag UButton
---@field CanvasPanel_Buttons UCanvasPanel
---@field CanvasPanel_Widgets UCanvasPanel
--Edit Below--
local BPWidget_InGame = { bInitDoOnce = false } 

function BPWidget_InGame:Construct()
	self:LuaInit();
	
end

-- function BPWidget_InGame:Tick(MyGeometry, InDeltaTime)
-- end
-- function BPWidget_InGame:Destruct()
-- end
-- [Editor Generated Lua] function define Begin:
function BPWidget_InGame:LuaInit()
	if self.bInitDoOnce then
		return;
	end
	self.bInitDoOnce = true;
	-- [Editor Generated Lua] BindingProperty Begin:
	-- [Editor Generated Lua] BindingProperty End;
	
	-- [Editor Generated Lua] BindingEvent Begin:
	self.Button_TreasureBag.OnClicked:Add(self.Button_TreasureBag_OnClicked, self);
	-- [Editor Generated Lua] BindingEvent End;
end

function BPWidget_InGame:Button_TreasureBag_OnClicked()
	ugcprint("[BPWidget_InGame] Button_TreasureBag_OnClicked")
	local PlayerController = UGCGameSystem.GetLocalPlayerController()
	PlayerController.YXWidgetMangerComponent:ShowUIByName("TreasureBag")
end

-- [Editor Generated Lua] function define End;

return BPWidget_InGame