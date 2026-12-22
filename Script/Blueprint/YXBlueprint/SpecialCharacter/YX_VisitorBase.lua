---@class YX_VisitorBase_C:YX_SpecialCharacterBase_C
---@field VisitorBubble UWidgetComponent
---@field ShoesSKMesh USkeletalMeshComponent
---@field LowerBodySKMesh USkeletalMeshComponent
---@field HeadSKMesh USkeletalMeshComponent
---@field HairSKMesh USkeletalMeshComponent
---@field MasterMesh USkeletalMeshComponent
---@field WalkAnimation UAnimSequence
---@field VisitAnimations ULuaArrayHelper<UAnimSequence>
--Edit Below--
local YX_VisitorBase = {}

local Base = require("Script.Blueprint.YXBlueprint.SpecialCharacter.YX_SpecialCharacterBase")
YX_VisitorBase = setmetatable({}, {__index = Base})
YX_VisitorBase.__index = Base

local VisitLines = {
    ["普通"] = {
        "这玩意儿也有人收藏？",
        "看着挺有年代感。",
        "这不是我家同款吗？",
        "应该值不了几个钱吧。",
        "这也能算古董？",
        "还挺有意思的。",
    },
    ["稀有"] = {
        "这个品相不错啊！",
        "感觉有点年头了。",
        "这东西我在博物馆见过。",
        "老板眼光不错！",
        "这回应该能赚不少。",
        "快拍下来，我要发朋友圈！",
    },
    ["珍贵"] = {
        "这件藏品有点东西！",
        "这得值不少钱吧？",
        "这品相简直绝了！",
        "我愿意出高价收购！",
        "快来看，这里出好东西了！",
        "这次真是开眼界了！",
    },
    ["传世"] = {
        "这可是传世级别的宝物！",
        "这种东西可遇不可求啊！",
        "这得请专家来掌眼！",
        "我愿意出重金收藏！",
        "今天算是没白来！",
        "快通知其他收藏家！",
    },
    ["国宝"] = {
        "天呐！这竟然是真的！",
        "这东西居然能在这里出现！",
        "博物馆都不一定有！",
        "这价值恐怕难以估量！",
        "赶紧拍照留念！",
        "这绝对是镇馆之宝！",
    },
    ["神话"] = {
        "这辈子居然能亲眼看到！",
        "这简直是传说中的宝物！",
        "快来人！出神物了！",
        "我是不是在做梦？",
        "这次真的见证历史了！",
        "这样的宝物居然被他挖到了！",
    },
    ["隐藏"] = {
        "全场都沸腾了！",
        "这是什么逆天运气？",
        "这东西居然真的存在！",
        "我得赶紧通知整个收藏圈！",
        "今天的主角就是他！",
        "这已经不是钱能衡量的了！",
        "让我再看一眼！",
        "这次真的开了眼！",
    },
}

local BubbleDistance = 3000
-- 各管理器共享发言顺序，镜头移动时优先保留先出现的气泡。
local ActiveVisitors = {}
local LastProjectionTime
local BubbleSize
local BubbleTextWidth = 257

-- 排除表由调用方按展物筛好：本人上一句和同一展物游客当前气泡里的台词都不能重复。
local function CollectShowingLines(CrowdMembers)
    local Showing = {}
    for _, Entry in ipairs(CrowdMembers or {}) do
        local Visitor = Entry and Entry.Visitor
        if UGCObjectUtility.IsObjectValid(Visitor) and Visitor.CurrentLine then
            Showing[Visitor.CurrentLine] = true
        end
    end
    return Showing
end

function YX_VisitorBase:GetRandomVisitLine(Excluded, LineGroup)
    if UGCGameSystem.IsServer() then return end
    local Lines = VisitLines[LineGroup]
    if not Lines then return end
    local Candidates = {}
    for _, Line in ipairs(Lines) do
        if Line ~= self.LastLine and not (Excluded and Excluded[Line]) then
            Candidates[#Candidates + 1] = Line
        end
    end
    return VectorHelper.GetRandomValueByTable(Candidates)
end

local function InBubbleRange(Visitor)
    if UGCGameSystem.IsServer() then return end
    local Pawn = UGCGameSystem.GetLocalPlayerPawn()
    if not UGCObjectUtility.IsObjectValid(Pawn) then return false end
    local Origin = UGCActorComponentUtility.GetActorLocation(Pawn)
    local Target = UGCActorComponentUtility.GetActorLocation(Visitor)
    return Origin and Target and VectorHelper.GetDistance3D(Origin, Target) <= BubbleDistance
end

function YX_VisitorBase:StopVisitBubble()
    if UGCGameSystem.IsServer() then return end
    if self.BubbleEndTime then
        for Index, Visitor in ipairs(ActiveVisitors) do
            if Visitor == self then
                table.remove(ActiveVisitors, Index)
                break
            end
        end
    end
    self.BubblePosition = nil
    if UGCObjectUtility.IsObjectValid(self.ActiveBubble) then
        self.ActiveBubble:HideBubble()
    end
    self.ActiveBubble, self.BubbleEndTime = nil, nil
    self.CurrentLine = nil
end

local function ProjectBubble(Visitor)
    if UGCGameSystem.IsServer() then return end
    return UGCWidgetUtility.ProjectWorldLocationToWidgetPosition(Visitor.VisitorBubble:K2_GetComponentLocation())
end

local function OverlapsEarlier(Position, Count)
    if not Position then return false end
    for Index = 1, Count do
        local Other = ActiveVisitors[Index].BubblePosition
        if Other and math.abs(Position.X - Other.X) < BubbleSize.X
            and math.abs(Position.Y - Other.Y) < BubbleSize.Y then
            return true
        end
    end
    return false
end

-- 同一帧只投影一次已显示的气泡，新发言直接加入本帧结果。
function YX_VisitorBase:UpdateVisitBubble(Now)
    if UGCGameSystem.IsServer() then return end
    if LastProjectionTime == Now then return end
    LastProjectionTime = Now
    local Index = 1
    while Index <= #ActiveVisitors do
        local Visitor = ActiveVisitors[Index]
        if not UGCObjectUtility.IsObjectValid(Visitor) then
            table.remove(ActiveVisitors, Index)
        elseif Now >= Visitor.BubbleEndTime or not InBubbleRange(Visitor)
            or not UGCObjectUtility.IsObjectValid(Visitor.VisitorBubble) then
            Visitor:StopVisitBubble()
        else
            local Position = ProjectBubble(Visitor)
            if OverlapsEarlier(Position, Index - 1) then
                Visitor:StopVisitBubble()
            else
                Visitor.BubblePosition = Position
                Index = Index + 1
            end
        end
    end
end

function YX_VisitorBase:TryVisitBubble(Now, CrowdMembers, LineGroup)
    if UGCGameSystem.IsServer() then return end
    if self.BubbleEndTime or not InBubbleRange(self) then return end
    if not UGCObjectUtility.IsObjectValid(self.VisitorBubble) then return end
    local Bubble = self.VisitorBubble:GetUserWidgetObject()
    if not UGCObjectUtility.IsObjectValid(Bubble) or not Bubble.ShowBubble then return end
    if not BubbleSize then
        local Slot = UGCWidgetUtility.SlotAsCanvasSlot(Bubble.Image_BG)
        if not Slot then return end
        BubbleSize = Slot:GetSize()
    end
    self:UpdateVisitBubble(Now)
    local Position = ProjectBubble(self)
    if not Position or OverlapsEarlier(Position, #ActiveVisitors) then return end
    local Line = self:GetRandomVisitLine(CollectShowingLines(CrowdMembers), LineGroup)
    if not Line then return end
    if UGCObjectUtility.IsObjectValid(Bubble.TextBlock_Bubble) then
        Bubble.TextBlock_Bubble:SetWrapTextAt(BubbleTextWidth)
    end
    local Duration = Bubble:ShowBubble(Line)
    if Duration then
        self.ActiveBubble = Bubble
        self.CurrentLine, self.LastLine = Line, Line
        self.BubbleEndTime = Now + Duration
        self.BubblePosition = Position
        ActiveVisitors[#ActiveVisitors + 1] = self
    end
end

function YX_VisitorBase:SetPooled(Pooled)
    if UGCGameSystem.IsServer() then return end
    if Pooled then
        self:StopVisitBubble()
        self:SetActorHiddenInGame(true)
        self.PoolMeshes = {}
        local Bubble = self.VisitorBubble
        if UGCObjectUtility.IsObjectValid(Bubble) and Bubble:IsComponentTickEnabled() then
            self.PooledBubbleTick = true
            Bubble:SetComponentTickEnabled(false)
        end
        for _, Mesh in ipairs(self.CrowdSkeletalMeshes) do
            if UGCObjectUtility.IsObjectValid(Mesh) and Mesh:IsComponentTickEnabled() then
                self.PoolMeshes[#self.PoolMeshes + 1] = Mesh
                Mesh:SetComponentTickEnabled(false)
            end
        end
    else
        for _, Mesh in ipairs(self.PoolMeshes) do
            if UGCObjectUtility.IsObjectValid(Mesh) then Mesh:SetComponentTickEnabled(true) end
        end
        self.PoolMeshes = nil
        if self.PooledBubbleTick then
            self.PooledBubbleTick = nil
            if UGCObjectUtility.IsObjectValid(self.VisitorBubble) then
                self.VisitorBubble:SetComponentTickEnabled(true)
            end
        end
        if not self.CrowdSlots then self:SetActorHiddenInGame(false) end
    end
end

function YX_VisitorBase:StartWalking()
    if UGCGameSystem.IsServer() then return end
    self:StopVisitBubble()
    if UGCObjectUtility.IsObjectValid(self.MasterMesh) and UGCObjectUtility.IsObjectValid(self.WalkAnimation) then
        if not self.FollowerTicksDisabled then
            for _, Mesh in ipairs(self.CrowdSkeletalMeshes or {}) do
                if (Mesh == self.HairSKMesh or Mesh == self.HeadSKMesh or Mesh == self.LowerBodySKMesh or Mesh == self.ShoesSKMesh)
                    and UGCObjectUtility.IsObjectValid(Mesh) and Mesh:GetAttachParent() == self.MasterMesh then
                    Mesh:SetComponentTickEnabled(false)
                end
            end
            self.FollowerTicksDisabled = true
        end
        self.MasterMesh:PlayAnimation(self.WalkAnimation, true)
    end
end

function YX_VisitorBase:StartVisiting()
    if UGCGameSystem.IsServer() then return end
    if not UGCObjectUtility.IsObjectValid(self.MasterMesh) then return end
    local Choices = {}
    for Index = 1, self.VisitAnimations:Num() do
        local Animation = self.VisitAnimations:Get(Index)
        if UGCObjectUtility.IsObjectValid(Animation) then
            Choices[#Choices + 1] = Animation
        end
    end
    local Animation = VectorHelper.GetRandomValueByTable(Choices)
    if Animation then self.MasterMesh:PlayAnimation(Animation, true) end
end

return YX_VisitorBase
