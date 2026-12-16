-- UGCGameState 统一加载。仅处理最多 48 位的非负十进制整数字符串。
BigNumber = {}

-- A bounded string also keeps the replicated attribute small.
local MaxDigits = 48

function BigNumber.Normalize(Value)
    if type(Value) ~= "string" or #Value > MaxDigits or not Value:match("^[0-9]+$") then return end
    local Digits = Value:gsub("^0+", "")
    return Digits == "" and "0" or Digits
end

function BigNumber.IsAtLeast(Value, Minimum)
    Value, Minimum = BigNumber.Normalize(Value), BigNumber.Normalize(Minimum)
    if not Value or not Minimum then return false end
    if #Value ~= #Minimum then return #Value > #Minimum end
    return Value >= Minimum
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

function BigNumber.Compact(Value)
    local Digits = BigNumber.Normalize(Value)
    if not Digits then return "--" end

    local Length = #Digits
    if Length <= 4 then return Digits end

    local Count, Suffix
    if Length >= 17 then
        Count, Suffix = 1, "e" .. tostring(Length - 1)
    elseif Length >= 13 then
        Count, Suffix = Length - 12, "万亿"
    elseif Length >= 9 then
        Count, Suffix = Length - 8, "亿"
    else
        Count, Suffix = Length - 4, "万"
    end

    local Decimal = Digits:sub(Count + 1, Count + 2):gsub("0+$", "")
    return Digits:sub(1, Count) .. (Decimal == "" and "" or "." .. Decimal) .. Suffix
end

return BigNumber
