---@class BPWidget_RunningMachinePanel_C:UUserWidget
---@field Button_Upgrade UButton
---@field CanvasPanel_1 UCanvasPanel
---@field Image_BG UImage
---@field TextBlock_LevelChange UTextBlock
---@field TextBlock_Upgrade UTextBlock
--Edit Below--
local BPWidget_RunningMachinePanel = { bInitDoOnce = false } 
local GameData = UGCGameSystem.UGCRequire("Script.Common.UGCGameData")


function BPWidget_RunningMachinePanel:Construct()
	if UGCGameSystem.IsServer() then return end
	self:LuaInit();
	
end


-- 世界空间面板和透明点击层都保留本次显示的等级与报价。
function BPWidget_RunningMachinePanel:SetUpgradeLevel(Level)
	if UGCGameSystem.IsServer() or self.UpgradeLevel == Level then return end
	local NextLevel, Cost, Reason = GameData.GetRunningMachineUpgrade(Level)
	self.UpgradeLevel, self.UpgradeCost = Level, Cost
	if NextLevel then
		self.TextBlock_LevelChange:SetText(string.format("%d级 → %d级", Level, NextLevel))
		self.TextBlock_Upgrade:SetText("升级  " .. GameData.FormatCoins(Cost) .. " 金币")
	else
		self.TextBlock_LevelChange:SetText(string.format("%d级", Level))
		self.TextBlock_Upgrade:SetText(Reason)
	end
	self.Button_Upgrade:SetIsEnabled(NextLevel ~= nil)
end

function BPWidget_RunningMachinePanel:Destruct()
	if UGCGameSystem.IsServer() or not self.bInitDoOnce then return end
	if UE.IsValid(self.Button_Upgrade) then
		self.Button_Upgrade.OnClicked:Remove(self.Button_Upgrade_OnClicked, self)
	end
	self.bInitDoOnce = false
end

-- [Editor Generated Lua] function define Begin:
function BPWidget_RunningMachinePanel:LuaInit()
	if UGCGameSystem.IsServer() or self.bInitDoOnce then
		return;
	end
	self.bInitDoOnce = true;
	-- [Editor Generated Lua] BindingProperty Begin:
	-- [Editor Generated Lua] BindingProperty End;
	
	-- [Editor Generated Lua] BindingEvent Begin:
	self.Button_Upgrade.OnClicked:Add(self.Button_Upgrade_OnClicked, self);
	-- [Editor Generated Lua] BindingEvent End;
end

function BPWidget_RunningMachinePanel:Button_Upgrade_OnClicked()
	if UGCGameSystem.IsServer() or self.UpgradeCost == nil then return end
	local PC = UGCGameSystem.GetLocalPlayerController()
	if UE.IsValid(PC) then
		UnrealNetwork.CallUnrealRPC(PC, PC, "C2S_UpgradeRunningMachine", self.UpgradeLevel, self.UpgradeCost)
	end
end

-- [Editor Generated Lua] function define End;

return BPWidget_RunningMachinePanel
