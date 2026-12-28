---@class YX_GMUI_C:UUserWidget
---@field Btn_AddAttribute UButton
---@field Btn_AddCoins UButton
---@field Btn_AddStrength UButton
---@field Btn_SetAttribute UButton
---@field Btn_SetStrength UButton
---@field Button_Function UButton
---@field Button_GiveItem UButton
---@field Button_GM UButton
---@field CanvasPanel_GM UCanvasPanel
---@field CB_Attribute UComboBoxString
---@field EditableTextBox_Function UEditableTextBox
---@field EditableTextBox_ItemID UEditableTextBox
---@field TB_Attribute UEditableTextBox
---@field TB_Coins UEditableTextBox
---@field TB_Strength UEditableTextBox
---@field TextBlock_Linked UTextBlock
--Edit Below--
local YX_GMUI = { bInitDoOnce = false } 

YX_GMUI.bHint = true

function YX_GMUI:Construct()
	self:LuaInit();
    ugcprint("YX_GMUI:Construct") 
	local GameState = UGCGameSystem.GetGameState()
    self.Button_GM.OnClicked:Add(function()
        if self.CanvasPanel_GM:GetVisibility() == ESlateVisibility.SelfHitTestInvisible then
            self.CanvasPanel_GM:SetVisibility(ESlateVisibility.Collapsed)
        else
            self.CanvasPanel_GM:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
            local PlayerController = UGCGameSystem.GetLocalPlayerController()
            self.EditableTextBox_Function:SetUserFocus(PlayerController)
        end
    end, self);

    self.Button_GiveItem.OnClicked:Add(function()
        local PlayerController = UGCGameSystem.GetLocalPlayerController()
        local ItemID, NumStr = string.match(self.EditableTextBox_ItemID.Text, "^%s*(%d+)%s*(%d*)")
        ItemID = tonumber(ItemID)
        local Num = NumStr == "" and 1 or tonumber(NumStr)
        if ItemID and Num and Num > 0 and math.floor(Num) == Num then
            -- PlayerController:RPC_Server_GMGiveItem(ItemID, Num)
        end
    end, self);
    
    self.Button_Function.OnClicked:Add(function()
        local tCode = self.EditableTextBox_Function.Text
        self:ParseCommand(tCode)
    end, self);
    self.EditableTextBox_Function.OnTextChanged:Add(self.OnGMFunctionTextChanged, self);
    self.EditableTextBox_Function.OnTextCommitted:Add(function(self,Text,CommitMethod)
        local PlayerController = UGCGameSystem.GetLocalPlayerController()
        if CommitMethod == ETextCommit.OnEnter then
            if self.TextBlock_Linked:GetText() == "" then
                self:ParseCommand(Text)
                if not self.bHint then
                    local tText = string.lower(Text)
                    if tText == "openhint" then
                        self.bHint = true
                    end
                end  
                self.EditableTextBox_Function:SetText("")              
            else
                -- 确认提示：先清提示再填入输入框，避免下次回车仍停在确认分支
                local HintText = self.TextBlock_Linked:GetText()
                self.TextBlock_Linked:SetText("")
                self.EditableTextBox_Function:SetText(HintText)
            end
        end        
    end, self);

    -- 注册到 PlayerController，接收已注册的 GM 命令名用于输入提示
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    if PlayerController ~= nil and PlayerController.RegisterGMUI ~= nil then
        PlayerController:RegisterGMUI(self)
    end
end

function YX_GMUI:Tick(MyGeometry, InDeltaTime)
    

end

-- function YX_GMUI:Destruct()

-- end

-- 解析字符串调用GM功能
function YX_GMUI:ParseCommand(tCode)   
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    PlayerController:ParseCommand(tCode)     
end

YX_GMUI.GMFunctionName = {}
function YX_GMUI:AddGMFunctionName(FunctionName)
    table.insert(self.GMFunctionName, FunctionName)
end

--输入字符时
function YX_GMUI:OnGMFunctionTextChanged(InText)
    -- 如果输入为空，清除提示文本
    if InText == "" then
        self.TextBlock_Linked:SetText("")
        return
    end
    
    -- 将输入转换为小写进行匹配
    local lowerInput = string.lower(InText)
    local matchedCommands = {}
    local bExactMatch = false
    
    -- 在GMFunctionName数组中查找匹配的命令
    for _, funcName in ipairs(self.GMFunctionName) do
        local lowerFuncName = string.lower(funcName)
        
        -- 使用字符串查找进行匹配
        if string.find(lowerFuncName, lowerInput, 1, true) then
            table.insert(matchedCommands, funcName)
            -- 输入已是完整命令名：无需提示，回车直接执行
            if lowerFuncName == lowerInput then
                bExactMatch = true
            end
        end
    end
    
    -- 无匹配或已是完整命令名：清除提示
    if bExactMatch or #matchedCommands == 0 then
        self.TextBlock_Linked:SetText("")
        return
    end
    
    if self.bHint then
        self.TextBlock_Linked:SetText(matchedCommands[1])
    end
end

function YX_GMUI:OnBtnAddCoinsClicked()
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or not UGCGameSystem.IsEnableGM(PC) then return end
    local Value = self.TB_Coins.Text:match("^%s*(%S+)%s*$")
    PC:GM_Function("AddCoins", {Value or ""})
end

-- 力量保持原始字符串，避免大整数经过浮点转换丢失精度。
function YX_GMUI:SubmitStrength(Command)
    if UGCGameSystem.IsServer() then return end
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) or not UGCGameSystem.IsEnableGM(PC) then return end
    local Value = self.TB_Strength.Text:match("^%s*(%S+)%s*$")
    if not BigNumber.ParseConfig(Value) then
        if UE.IsValid(PC.YXWidgetMangerComponent) then
            PC.YXWidgetMangerComponent:ShowTipsUI("请输入最多 48 位的非负整数，支持 1e6")
        end
        return
    end
    PC:GM_Function(Command, {Value})
end

function YX_GMUI:OnBtnAddStrengthClicked()
    self:SubmitStrength("AddStrength")
end

function YX_GMUI:OnBtnSetStrengthClicked()
    self:SubmitStrength("SetStrength")
end

-- [Editor Generated Lua] function define Begin:
function YX_GMUI:LuaInit()
	if self.bInitDoOnce then
		return;
	end
	self.bInitDoOnce = true;
	-- [Editor Generated Lua] BindingProperty Begin:
	-- [Editor Generated Lua] BindingProperty End;
	
	-- [Editor Generated Lua] BindingEvent Begin:
	self.Btn_AddAttribute.OnClicked:Add(self.OnBtnAddAttributeClicked, self);
	--self.Button_8.OnClicked:Add(self.Button_8_OnClicked, self);
	self.Btn_SetAttribute.OnClicked:Add(self.OnBtnSetAttributeClicked, self);
    self.Btn_AddCoins.OnClicked:Add(self.OnBtnAddCoinsClicked, self)
    self.Btn_AddStrength.OnClicked:Add(self.OnBtnAddStrengthClicked, self)
    self.Btn_SetStrength.OnClicked:Add(self.OnBtnSetStrengthClicked, self)
	-- [Editor Generated Lua] BindingEvent End;
end

function YX_GMUI:OnBtnAddAttributeClicked()
    ugcprint("[YX_GMUI] OnBtnAddAttributeClicked")
    local PlayerController = UGCGameSystem.GetLocalPlayerController()
    local AttributeString = self.CB_Attribute:GetSelectedOption()
    -- 选项是显示名，如 "UGC移动速度倍率（UGCGeneralMoveSpeedScale）"，需取括号内的属性名
    local AttributeName = string.match(AttributeString, "（([%w|]+)）") or string.match(AttributeString, "%(([%w|]+)%)") or ""
    local Value = tonumber(self.TB_Attribute.Text)
    if AttributeName == "" or Value == nil then
        ugcprint("[YX_GMUI] 无效的属性名或数值: " .. AttributeString .. " / " .. tostring(self.TB_Attribute.Text))
        return
    end
    PlayerController:GM_Function("AddGameAttributeValue", { AttributeName, Value })
end

function YX_GMUI:OnBtnSetAttributeClicked()
	ugcprint("[YX_GMUI] OnBtnSetAttributeClicked")
	local PlayerController = UGCGameSystem.GetLocalPlayerController()
	local AttributeString = self.CB_Attribute:GetSelectedOption()
	-- 选项是显示名，如 "UGC移动速度倍率（UGCGeneralMoveSpeedScale）"，需取括号内的属性名
	local AttributeName = string.match(AttributeString, "（([%w|]+)）") or string.match(AttributeString, "%(([%w|]+)%)") or ""
	local Value = tonumber(self.TB_Attribute.Text)
	if AttributeName == "" or Value == nil then
		ugcprint("[YX_GMUI] 无效的属性名或数值: " .. AttributeString .. " / " .. tostring(self.TB_Attribute.Text))
		return
	end
	PlayerController:GM_Function("SetGameAttributeValue", { AttributeName, Value })
end

-- [Editor Generated Lua] function define End;

return YX_GMUI