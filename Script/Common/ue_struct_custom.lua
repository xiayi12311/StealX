-- auto exported UStruct while compiling 

-- sorted by struct name asc 

---@class YX_Area
---@field ID int32
---@field Name FString
---@field SpeedNeed float
---@field StrengthNeed float

---@class YX_EggRarityStruct
---@field Rarity FString
---@field BaseIncubateTime float
---@field PetSizeCoef float

---@class YX_EggStruct
---@field ID int32
---@field Rarity FString
---@field Weight float
---@field PetClass UClass
---@field Name FString
---@field MeshPath FString
---@field IncomePerSecond float
---@field DropWeight int32

---@class YX_Resource
---@field Resource table<FString,YX_ResourceRow>

---@class YX_ResourceRow
---@field SoftClass table<FString,UClass>
---@field SoftObject table<FString,UObject>
---@field  FString

---@class YX_RunningMachineStruct
---@field ID int32
---@field Name FString
---@field AttrName FString
---@field AddSpeedScale float
---@field AddInterval float
---@field AddSpeed int32

