---@class YXFloatTextComponent_C:ActorComponent
--Edit Below--
local YXFloatTextComponent = {}
local FloatTextZOrder = 1000  -- 飘字加入视口的层级（整数，无单位），数值越大越靠前。

-- 飘字 Widget 资源路径
YXFloatTextComponent.WidgetClassPath = 'Asset/UI/BPWidget_FloatText.BPWidget_FloatText_C'

-- 锚点高度（相对角色脚部，cm）：所有飘字都从这一点往外扩散，形成 V 形
--   角色脚部
--      │  HeadHeight(50，约胸口高度)
--      ▼
--   角色胸口
--      │  AboveHeadOffset
--      ▼
--   飘字锚点（V 形的顶点）
YXFloatTextComponent.HeadHeight = 50
YXFloatTextComponent.AboveHeadOffset = 0  -- 在基础高度上追加的偏移（厘米），正值向上。

-- V 形扩散的横向展开量（屏幕像素）：每条飘字终点相对角色的横向偏移
YXFloatTextComponent.SpreadSpacing = 45
-- 同屏最大飘字数量（超出时强制结束最早的一条）
local MaxVisibleCount = 6
-- 扩散槽位序列（乘 SpreadSpacing；正数向右、负数向左、0 为垂直向上），长度需 >= MaxVisibleCount
YXFloatTextComponent.SlotOffsetRanks = { 0, 1, -1, 2, -2, 3 }
YXFloatTextComponent.MaxVisibleCount = math.max(1, math.min(MaxVisibleCount, #YXFloatTextComponent.SlotOffsetRanks))

--- 引擎回调：初始化飘字列表与槽位表，并把自身登记到 Owner 上（PC.YXFloatTextComponent）
--- 执行端：双端可用（DS 上不创建 Widget，仅客户端真正有表现）
function YXFloatTextComponent:ReceiveBeginPlay()
    YXFloatTextComponent.SuperClass.ReceiveBeginPlay(self)
    -- 注意：实例级数据必须在这里初始化，不能放在类定义处（否则多个实例共享同一份数据会互相污染）
    self.ActiveFloatTexts = {}  -- 当前存活的飘字 Widget 列表
    self.WidgetSlots = {}       -- Widget -> 横向错开槽位序号
    self.AnchorLabels = {}
    local Owner = self:GetOwner()
    if Owner then
        Owner.YXFloatTextComponent = self
    end
end

--- 引擎回调：销毁全部存活飘字并清空列表，避免组件结束时残留 Widget
--- 执行端：双端可用
function YXFloatTextComponent:ReceiveEndPlay()
    if self.ActiveFloatTexts then
        for _, Widget in pairs(self.ActiveFloatTexts) do
            self:DestroyFloatTextWidget(Widget)
        end
        self.ActiveFloatTexts = {}
        self.WidgetSlots = {}
    end
    for Label in pairs(self.AnchorLabels or {}) do
        Label:Close()
    end
    self.AnchorLabels = nil
    YXFloatTextComponent.SuperClass.ReceiveEndPlay(self)
end

-- 独立锚点不占用玩家速度飘字的扩散槽位，关闭后丢弃迟到的异步回调。
--- 在目标上方显示飘字。
---@param Actor AActor 飘字跟随目标
---@param Height number 相对目标的高度（厘米）
---@param Text string 飘字内容
---@param Color FLinearColor|nil 飘字颜色
---@param TextScale number|nil 飘字缩放倍数
---@return table|nil 飘字控制句柄，可调用 Close 关闭或 Replay 重播
function YXFloatTextComponent:ShowFloatTextAt(Actor, Height, Text, Color, TextScale)
    if UGCGameSystem.IsServer() then return end
    local Labels = self.AnchorLabels
    if not Labels or not UGCObjectUtility.IsObjectValid(Actor) then return end

    local Label = { bLoading = true }
    Labels[Label] = true
    --- 关闭当前飘字。
    function Label.Close()
        if UGCGameSystem.IsServer() or not Labels[Label] then return end
        Labels[Label] = nil
        if UE.IsValid(Label.Widget) and UE.IsValid(self) then
            self:DestroyFloatTextWidget(Label.Widget)
        end
        Label.Widget = nil
    end
    --- 隐藏指定控件。
    ---@param Widget UUserWidget 飘字控件实例
    function Label.Hide(Widget)
        if UGCGameSystem.IsServer() or not UE.IsValid(Widget) then return end
        Widget:SetVisibility(ESlateVisibility.Collapsed)
    end
    --- 重新播放飘字。
    ---@return boolean 是否成功重播
    function Label.Replay()
        if UGCGameSystem.IsServer() or not Labels[Label] then return false end
        if Label.bLoading then return true end
        local Widget = Label.Widget
        if not UE.IsValid(Widget) or not UE.IsValid(Actor) then
            Label:Close()
            return false
        end
        Widget:StopFloat()
        Widget:InitFloatText(Actor, Height, 0, Text, Label.Hide)
        return true
    end
    UGCWidgetUtility.CreateWidgetAsync(UGCGameSystem.GetUGCResourcesFullPath(self.WidgetClassPath), function(Widget)
        Label.bLoading = false
        if not UE.IsValid(Widget) then
            Label:Close()
            return
        end
        if not Labels[Label] or not UE.IsValid(self) or not UE.IsValid(Actor) then
            UGCWidgetUtility.DestroyWidget(Widget)
            Label:Close()
            return
        end
        Label.Widget = Widget
        if TextScale then Widget.TextScale = TextScale end
        if Color then Widget:SetColorAndOpacity(Color) end
        Widget:AddToViewport(FloatTextZOrder)
        Label:Replay()
    end)
    return Label
end

--- 在拥有该组件的角色头顶弹出一条飘字（纯客户端 UI，DS 上自动跳过）
--- 用法示例：PC.YXFloatTextComponent:ShowFloatText("+0.05 速度")
--- 执行端：仅客户端（没有本地玩家时直接返回）
---@param InText string 飘字内容
function YXFloatTextComponent:ShowFloatText(InText)
    -- 没有本地玩家（DS 服务器）时不创建
    if UGCGameSystem.GetLocalPlayerController() == nil then
        return
    end
    if not self.ActiveFloatTexts then
        self.ActiveFloatTexts = {}
        self.WidgetSlots = {}
    end

    -- 同屏数量超限时，强制结束最早的一条
    while #self.ActiveFloatTexts >= self.MaxVisibleCount do
        self:FinishFloatText(self.ActiveFloatTexts[1])
    end

    -- 组件挂在 PlayerController 上时锚点取其 Pawn，直接挂在角色上时取自身
    local AnchorActor = self:GetAnchorActor()
    if AnchorActor == nil then
        return
    end

    local HeightOffset = self.HeadHeight + self.AboveHeadOffset

    UGCWidgetUtility.CreateWidgetAsync(
        UGCGameSystem.GetUGCResourcesFullPath(self.WidgetClassPath),
        function (Widget)
            if Widget == nil then return end
            -- 创建期间组件已结束（对局结束等）：直接丢弃
            if self.ActiveFloatTexts == nil or self:GetOwner() == nil then
                UGCWidgetUtility.DestroyWidget(Widget)
                return
            end
            Widget:AddToViewport(FloatTextZOrder)
            -- 槽位在回调里分配，同帧连发也能拿到不同槽位
            local SlotIndex = self:GetFreeSlotIndex()
            local SpreadOffsetX = (self.SlotOffsetRanks[SlotIndex] or 0) * self.SpreadSpacing
            Widget:InitFloatText(AnchorActor, HeightOffset, SpreadOffsetX, InText,
                function (InWidget) self:FinishFloatText(InWidget) end)
            table.insert(self.ActiveFloatTexts, Widget)
            self.WidgetSlots[Widget] = SlotIndex
        end)
end

--- 获取锚点 Actor：Owner 是 PlayerController 时返回其 Pawn，否则返回 Owner 本身
--- 执行端：仅客户端（飘字链路内部调用）
---@return AActor|nil 角色或组件所属对象
function YXFloatTextComponent:GetAnchorActor()
    local Owner = self:GetOwner()
    if Owner == nil then
        return nil
    end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerController(Owner)
    return Pawn or Owner
end

--- 找一个未被占用的横向错开槽位（1 ~ MaxVisibleCount）
--- 执行端：仅客户端
---@return number 可用的位置序号
function YXFloatTextComponent:GetFreeSlotIndex()
    if self.WidgetSlots == nil then
        return 1
    end
    local UsedSlots = {}
    for _, SlotIndex in pairs(self.WidgetSlots) do
        UsedSlots[SlotIndex] = true
    end
    for SlotIndex = 1, self.MaxVisibleCount do
        if not UsedSlots[SlotIndex] then
            return SlotIndex
        end
    end
    return 1  -- 理论上不会走到这里（同屏数量有上限）
end

--- 飘字播放结束（Widget 回调）或被超限淘汰时调用，回收 Widget 并释放槽位
--- 执行端：仅客户端
---@param Widget UUserWidget 要结束的飘字控件
function YXFloatTextComponent:FinishFloatText(Widget)
    if Widget == nil or self.ActiveFloatTexts == nil then
        return
    end
    for Index, ActiveWidget in ipairs(self.ActiveFloatTexts) do
        if ActiveWidget == Widget then
            table.remove(self.ActiveFloatTexts, Index)
            break
        end
    end
    self.WidgetSlots[Widget] = nil
    self:DestroyFloatTextWidget(Widget)
end

--- 停止并销毁单个飘字 Widget（先移出视口再销毁）
--- 执行端：仅客户端
---@param Widget UUserWidget 要销毁的飘字控件
function YXFloatTextComponent:DestroyFloatTextWidget(Widget)
    if Widget == nil then
        return
    end
    Widget:StopFloat()
    if Widget:IsInViewport() then
        Widget:RemoveFromViewport()
    end
    UGCWidgetUtility.DestroyWidget(Widget)
end

return YXFloatTextComponent
