-- UGCGameState 统一加载。仅处理最多 48 位的非负十进制整数字符串。
BigNumber = {}

-- A bounded string also keeps the replicated attribute small.
local MaxDigits = 48
local FallbackDigits = 6 -- 没有可用单位表时，超过六位就用科学计数法。

function BigNumber.Normalize(Value)
    if type(Value) ~= "string" or #Value > MaxDigits or not Value:match("^[0-9]+$") then return end
    local Digits = Value:gsub("^0+", "")
    return Digits == "" and "0" or Digits
end

-- 仅供本文件使用。科学计数法和百分数共用十进制移位，结果必须能精确表示为整数。
function BigNumber.ParseScaledConfig(Value, Places)
    if type(Value) ~= "string" then return end
    local Mantissa, Exponent = Value:match("^([0-9.]+)[eE]([+-]?[0-9]+)$")
    if not Mantissa then
        if Places == 0 then return BigNumber.Normalize(Value) end
        Mantissa, Exponent = Value, "0"
    end
    local Whole, Fraction = Mantissa:match("^([0-9]+)%.([0-9]+)$")
    if not Whole then
        Whole, Fraction = Mantissa:match("^[0-9]+$"), ""
    end
    if not Whole or #Whole + #Fraction > MaxDigits or #Exponent > 3 then return end
    local Digits = BigNumber.Normalize(Whole .. Fraction)
    if Digits == "0" then return Digits end
    local Shift = tonumber(Exponent) + Places - #Fraction
    if #Digits + Shift > MaxDigits or #Digits + Shift < 1 then return end
    if Shift >= 0 then return Digits .. string.rep("0", Shift) end
    if Digits:sub(Shift):find("[^0]") then return end
    return Digits:sub(1, Shift - 1)
end

function BigNumber.ParseConfig(Value)
    return BigNumber.ParseScaledConfig(Value, 0)
end

-- 非负整数先比位数，等长时按数字字符串比较。非法输入返回 nil。
function BigNumber.Compare(Left, Right)
    Left, Right = BigNumber.Normalize(Left), BigNumber.Normalize(Right)
    if not Left or not Right then return end
    if #Left ~= #Right then return #Left < #Right and -1 or 1 end
    if Left == Right then return 0 end
    return Left < Right and -1 or 1
end

function BigNumber.IsAtLeast(Value, Minimum)
    local Order = BigNumber.Compare(Value, Minimum)
    return Order ~= nil and Order >= 0
end

function BigNumber.Add(Left, Right)
    Left, Right = BigNumber.Normalize(Left), BigNumber.Normalize(Right)
    if not Left or not Right then return end

    local Digits = {}
    local I, J, Carry = #Left, #Right, 0
    while I > 0 or J > 0 or Carry > 0 do
        local A = I > 0 and Left:byte(I) - 48 or 0
        local B = J > 0 and Right:byte(J) - 48 or 0
        local Sum = A + B + Carry
        Digits[#Digits + 1] = string.char(48 + Sum % 10)
        I, J, Carry = I - 1, J - 1, math.floor(Sum / 10)
    end
    if #Digits > MaxDigits then return end
    return table.concat(Digits):reverse()
end

-- 差值为负时返回 nil，扣到恰好为零时返回 "0"。
function BigNumber.Subtract(Left, Right)
    Left, Right = BigNumber.Normalize(Left), BigNumber.Normalize(Right)
    if not Left or not Right or #Left < #Right then return end

    local Digits, Borrow = {}, 0
    for I = #Left, 1, -1 do
        local J = I - #Left + #Right
        local Diff = Left:byte(I) - 48 - Borrow - (J > 0 and Right:byte(J) - 48 or 0)
        Borrow = Diff < 0 and 1 or 0
        Digits[#Digits + 1] = string.char(48 + Diff + 10 * Borrow)
    end
    if Borrow ~= 0 then return end
    return BigNumber.Normalize(table.concat(Digits):reverse())
end

-- 仅供本文件使用。逐位乘加，每步都在双精度整数安全区间内。先保留中间进位，除完万分比再检查位数。
local MaxFactor = 900719925474099
function BigNumber.ProductDigits(Value, Factor, Carry)
    local Digits = BigNumber.Normalize(Value)
    if not Digits or type(Factor) ~= "number" or Factor < 0 or Factor > MaxFactor or Factor % 1 ~= 0 then return end
    if Factor == 0 or Digits == "0" then return string.format("%.0f", Carry) end
    local Result = {}
    for I = #Digits, 1, -1 do
        local Product = (Digits:byte(I) - 48) * Factor + Carry
        Result[#Result + 1] = string.char(48 + Product % 10)
        Carry = math.floor(Product / 10)
    end
    while Carry > 0 do
        Result[#Result + 1] = string.char(48 + Carry % 10)
        Carry = math.floor(Carry / 10)
    end
    return table.concat(Result):reverse()
end

function BigNumber.MultiplyInt(Value, Factor)
    local Product = BigNumber.ProductDigits(Value, Factor, 0)
    if Product and #Product <= MaxDigits then return Product end
end

-- 百分数转为万分数，34.56 表示 34.56%，即 3456 个万分点。
function BigNumber.PercentToBP(Value)
    if type(Value) == "number" then Value = tostring(Value) end
    local Digits = BigNumber.ParseScaledConfig(Value, 2)
    local Rate = Digits and tonumber(Digits)
    if Rate and Rate <= MaxFactor then return Rate end
end

-- Rate 为总倍率的万分数，10000 表示一倍。调用方把返回的余量带入下次结算。
function BigNumber.MultiplyRatio(Value, Rate, Remainder)
    if Remainder == nil then Remainder = 0 end
    if type(Remainder) ~= "number" or Remainder < 0 or Remainder >= 10000 or Remainder % 1 ~= 0 then return end
    local Product = BigNumber.ProductDigits(Value, Rate, Remainder)
    if not Product or #Product > MaxDigits + 4 then return end
    local Whole = #Product > 4 and Product:sub(1, -5) or "0"
    return Whole, tonumber(Product:sub(-4))
end

-- 每局只整理一次单位表。按指数降序查找，表行顺序不影响结果。
function BigNumber.BuildUnits(Rows)
    local KeysByPower = {}
    for Key, Row in pairs(Rows) do
        local Power, Suffix = Row.Exponent, Row.Suffix
        if type(Suffix) == "string" and Suffix ~= "" and type(Power) == "number"
            and Power > 0 and Power < MaxDigits and Power % 1 == 0 then
            -- 同一档优先采用标准行名（如 E12），否则按行名排序，避免依赖遍历顺序。
            local Existing = KeysByPower[Power]
            local Standard = string.format("E%d", Power)
            if Existing == nil or Key == Standard or (Existing ~= Standard and tostring(Key) < tostring(Existing)) then
                KeysByPower[Power] = Key
            end
        end
    end
    local Units = {}
    for Power, Key in pairs(KeysByPower) do
        Units[#Units + 1] = { Power = Power, Suffix = Rows[Key].Suffix }
    end
    if #Units == 0 then return end
    table.sort(Units, function(A, B) return A.Power > B.Power end)
    -- 最高单位再往上一档时采用科学计数法，档距取末两档的指数差。
    local Step = Units[2] and Units[1].Power - Units[2].Power or Units[1].Power
    Units.ScientificAt = Units[1].Power + Step
    return Units
end

-- 只用于显示。显式参数优先，截断小数并去尾零，原始大数不转浮点数。
function BigNumber.Compact(Value, DecimalPlaces)
    local Digits = BigNumber.Normalize(Value)
    if not Digits then return "--" end
    local State = UGCGameSystem and UGCGameSystem.GetGameState()
    local Config = State and UE.IsValid(State) and State:GetNumberDisplayConfig()
    local Units = Config and Config.Units
    local Power, Suffix
    if #Digits > (Units and Units.ScientificAt or FallbackDigits) then
        Power = #Digits - 1
        Suffix = "e" .. tostring(Power)
    elseif Units then
        for _, Unit in ipairs(Units) do
            if #Digits > Unit.Power then
                Power, Suffix = Unit.Power, Unit.Suffix
                break
            end
        end
    end
    if not Power then return Digits end

    local Places = DecimalPlaces or (Config and Config.DecimalPlaces) or 2
    Places = math.max(0, math.min(Power, math.floor(Places)))
    local Count = #Digits - Power
    local Decimal = Digits:sub(Count + 1, Count + Places):gsub("0+$", "")
    return Digits:sub(1, Count) .. (Decimal == "" and "" or "." .. Decimal) .. Suffix
end

return BigNumber
