-- VectorHelper：项目通用工具库（全局类）
-- 加载方式：已登记在 UGCLuaBindFiles.txt，由 UGCGameState 启动时 UGCRequire 加载一次后常驻全局
-- 使用处直接调用 VectorHelper.XXX，无需 require
-- 约定：
--   1. 返回向量的函数一律返回普通 table {X=, Y=, Z=}；引擎 FVector 用 ToLuaTable 转成普通表
--   2. 返回旋转的函数一律返回普通 table {Roll=, Pitch=, Yaw=}
--   3. 入参非法（nil / 缺分量）时返回 0 或 nil，不抛错
VectorHelper = {}

--========================== 向量运算 ==========================

-- 点积：两向量对应分量相乘后求和，返回标量
---@param v1 table {X=, Y=, Z=}
---@param v2 table {X=, Y=, Z=}
---@return number
function VectorHelper.Dot(v1, v2)
    return v1.X * v2.X + v1.Y * v2.Y + v1.Z * v2.Z
end

-- 叉积：两向量构成的平面法向量
---@param v1 table {X=, Y=, Z=}
---@param v2 table {X=, Y=, Z=}
---@return table {X=, Y=, Z=}
function VectorHelper.Cross(v1, v2)
    return {
        X = v1.Y * v2.Z - v2.Y * v1.Z,
        Y = v1.Z * v2.X - v2.Z * v1.X,
        Z = v1.X * v2.Y - v2.X * v1.Y
    }
end

-- 向量对应分量相乘，返回新向量
---@param v1 table {X=, Y=, Z=}
---@param v2 table {X=, Y=, Z=}
---@return table {X=, Y=, Z=}
function VectorHelper.Mul(v1, v2)
    return {X = v1.X * v2.X, Y = v1.Y * v2.Y, Z = v1.Z * v2.Z}
end

-- 向量每个分量乘以一个标量，返回新向量
---@param v1 table {X=, Y=, Z=}
---@param number number
---@return table {X=, Y=, Z=}
function VectorHelper.MulNumber(v1, number)
    return {X = v1.X * number, Y = v1.Y * number, Z = v1.Z * number}
end

-- 向量相加：v1 + v2，返回新向量
---@param v1 table {X=, Y=, Z=}
---@param v2 table {X=, Y=, Z=}
---@return table {X=, Y=, Z=}
function VectorHelper.Add(v1, v2)
    return {X = v1.X + v2.X, Y = v1.Y + v2.Y, Z = v1.Z + v2.Z}
end

-- 向量相减：v1 - v2，返回新向量
---@param v1 table {X=, Y=, Z=}
---@param v2 table {X=, Y=, Z=}
---@return table {X=, Y=, Z=}
function VectorHelper.Sub(v1, v2)
    return {X = v1.X - v2.X, Y = v1.Y - v2.Y, Z = v1.Z - v2.Z}
end

-- 长度的平方（不开方，用于快速比较长度）
---@param v table {X=, Y=, Z=}
---@return number
function VectorHelper.LengthSquared(v)
    return v.X ^ 2 + v.Y ^ 2 + v.Z ^ 2
end

-- 向量长度（模长）
---@param v table {X=, Y=, Z=}
---@return number
function VectorHelper.Length(v)
    return math.sqrt(VectorHelper.LengthSquared(v))
end

-- 单位化：长度归一化为 1，零向量返回 (0,0,0)
---@param v table {X=, Y=, Z=}
---@return table {X=, Y=, Z=}
function VectorHelper.Normalize(v)
    local len = VectorHelper.Length(v)
    if len == 0 then
        return {X = 0, Y = 0, Z = 0}
    end
    return {X = v.X / len, Y = v.Y / len, Z = v.Z / len}
end

-- 两点的三维直线距离，参数非法时返回 0
---@param vector1 table {X=, Y=, Z=}
---@param vector2 table {X=, Y=, Z=}
---@return number
function VectorHelper.GetDistance3D(vector1, vector2)
    if vector1 == nil or vector2 == nil then return 0 end
    if vector1.X == nil or vector2.X == nil then return 0 end
    if vector1.Y == nil or vector2.Y == nil then return 0 end
    if vector1.Z == nil or vector2.Z == nil then return 0 end
    local disX = vector1.X - vector2.X
    local disY = vector1.Y - vector2.Y
    local disZ = vector1.Z - vector2.Z
    return math.sqrt(disX ^ 2 + disY ^ 2 + disZ ^ 2)
end

-- 两点的二维直线距离（只算 X、Y，忽略 Z），参数非法时返回 0
---@param vector1 table {X=, Y=, Z=}
---@param vector2 table {X=, Y=, Z=}
---@return number
function VectorHelper.GetDistance2D(vector1, vector2)
    if vector1 == nil or vector2 == nil then return 0 end
    if vector1.X == nil or vector2.X == nil then return 0 end
    if vector1.Y == nil or vector2.Y == nil then return 0 end
    local disX = vector1.X - vector2.X
    local disY = vector1.Y - vector2.Y
    return math.sqrt(disX ^ 2 + disY ^ 2)
end

-- 向量转普通 table（引擎 FVector / Vector.New 的结果都可用）
---@param v table {X=, Y=, Z=}
---@return table {X=, Y=, Z=}
function VectorHelper.ToLuaTable(v)
    return {X = v.X, Y = v.Y, Z = v.Z}
end

-- 转字符串（保留两位小数），便于打印调试
---@param v table {X=, Y=, Z=}
---@return string
function VectorHelper.ToString(v)
    return string.format("(%.2f,%.2f,%.2f)", v.X, v.Y, v.Z)
end

--========================== 旋转与缩放 ==========================

-- 旋转量(Rotator)转普通 table
---@param v table {Roll=, Pitch=, Yaw=}
---@return table {Roll=, Pitch=, Yaw=}
function VectorHelper.RotToLuaTable(v)
    return {Roll = v.Roll, Pitch = v.Pitch, Yaw = v.Yaw}
end

-- 返回零旋转（0,0,0）
---@return table {Roll=0, Pitch=0, Yaw=0}
function VectorHelper.RotZero()
    return {Roll = 0, Pitch = 0, Yaw = 0}
end

-- 返回单位缩放（1,1,1）
---@return table {X=1, Y=1, Z=1}
function VectorHelper.ScaleOne()
    return {X = 1, Y = 1, Z = 1}
end

--========================== 随机 ==========================

-- 在以 v 为圆心、radius 为半径的圆内均匀取随机点（Z 不变）；radius 支持小数
---@param v table {X=, Y=, Z=}
---@param radius number
---@return table {X=, Y=, Z=}
function VectorHelper.RandomVector(v, radius)
    local angle = math.random() * 2 * math.pi
    local distance = math.sqrt(math.random()) * radius
    return {
        X = v.X + math.cos(angle) * distance,
        Y = v.Y + math.sin(angle) * distance,
        Z = v.Z
    }
end

-- 旋转随机化：在原有 Yaw 上随机加上 [-360, 360] 的整数偏移
---@param r table {Roll=, Pitch=, Yaw=}
---@return table {Roll=, Pitch=, Yaw=}
function VectorHelper.RandomRotatorYaw(r)
    local rz = math.random(-360, 360)
    return {Roll = r.Roll, Pitch = r.Pitch, Yaw = r.Yaw + rz}
end

--========================== 表与数组工具 ==========================

-- 深拷贝：递归复制表内容；元表保持引用（不克隆类表，避免破坏实例与类的同一性）
---@param original any
---@return any
function VectorHelper.DeepCopy(original)
    if type(original) ~= "table" then
        return original
    end
    local copy = {}
    for origKey, origValue in pairs(original) do
        copy[VectorHelper.DeepCopy(origKey)] = VectorHelper.DeepCopy(origValue)
    end
    return setmetatable(copy, getmetatable(original))
end

-- 浅拷贝：只复制第一层，嵌套表仍与原表共享引用（适合扁平数组/单层表）
---@param original any
---@return any
function VectorHelper.ShallowCopy(original)
    if type(original) ~= "table" then
        return original
    end
    local copy = {}
    for k, v in pairs(original) do
        copy[k] = v
    end
    return copy
end

-- 在表中查找指定值，返回其键；未找到或表为空返回 false
---@param InTable table
---@param InValue any
---@return any|false
function VectorHelper.FindTarget(InTable, InValue)
    if InTable then
        for k, v in pairs(InTable) do
            if InValue == v then
                return k
            end
        end
    end
    return false
end

-- 从数组中随机取一个元素，空表返回 nil
---@param InTable table
---@return any|nil
function VectorHelper.GetRandomValueByTable(InTable)
    local count = #InTable
    if count == 0 then
        return nil
    end
    return InTable[math.random(1, count)]
end

-- 创建非重复数组（去重）
---@param array table 原始数组
---@return table 去重后的数组
function VectorHelper.UniqueArray(array)
    if not array or type(array) ~= "table" then
        return {}
    end

    local result = {}
    local seen = {}

    for _, value in ipairs(array) do
        if not seen[value] then
            table.insert(result, value)
            seen[value] = true
        end
    end

    return result
end

-- 检查数组中是否包含某个值
---@param array table 数组
---@param value any 要检查的值
---@return boolean 是否包含
function VectorHelper.ArrayContains(array, value)
    if not array or type(array) ~= "table" then
        return false
    end

    for _, v in ipairs(array) do
        if v == value then
            return true
        end
    end

    return false
end

-- 向非重复数组添加元素（如果不存在则添加）
---@param array table 数组
---@param value any 要添加的值
---@return boolean 是否成功添加
function VectorHelper.ArrayAddUnique(array, value)
    if not array or type(array) ~= "table" then
        return false
    end

    if not VectorHelper.ArrayContains(array, value) then
        table.insert(array, value)
        return true
    end

    return false
end

-- 从数组中移除元素（移除所有匹配项）
---@param array table 数组
---@param value any 要移除的值
---@return boolean 是否成功移除
function VectorHelper.ArrayRemoveValue(array, value)
    if not array or type(array) ~= "table" then
        return false
    end

    local removed = false

    -- 从后向前遍历，避免索引变化问题
    for i = #array, 1, -1 do
        if array[i] == value then
            table.remove(array, i)
            removed = true
        end
    end

    return removed
end

-- 合并两个数组并去重
---@param array1 table 第一个数组
---@param array2 table 第二个数组
---@return table 合并后的去重数组
function VectorHelper.ArrayMergeUnique(array1, array2)
    local result = {}
    local seen = {}

    -- 添加第一个数组的元素
    if array1 and type(array1) == "table" then
        for _, value in ipairs(array1) do
            if not seen[value] then
                table.insert(result, value)
                seen[value] = true
            end
        end
    end

    -- 添加第二个数组的元素
    if array2 and type(array2) == "table" then
        for _, value in ipairs(array2) do
            if not seen[value] then
                table.insert(result, value)
                seen[value] = true
            end
        end
    end

    return result
end

-- 获取数组交集（两个数组都包含的元素）
---@param array1 table 第一个数组
---@param array2 table 第二个数组
---@return table 交集数组
function VectorHelper.ArrayIntersection(array1, array2)
    if not array1 or type(array1) ~= "table" or not array2 or type(array2) ~= "table" then
        return {}
    end

    local result = {}
    local seen = {}

    -- 标记第一个数组的元素
    for _, value in ipairs(array1) do
        seen[value] = true
    end

    -- 检查第二个数组中的元素是否在第一个数组中
    for _, value in ipairs(array2) do
        if seen[value] then
            table.insert(result, value)
            seen[value] = false  -- 避免重复添加
        end
    end

    return result
end

-- 获取数组差集（array1中有但array2中没有的元素）
---@param array1 table 第一个数组
---@param array2 table 第二个数组
---@return table 差集数组
function VectorHelper.ArrayDifference(array1, array2)
    if not array1 or type(array1) ~= "table" then
        return {}
    end

    local result = {}
    local seen = {}

    -- 标记第二个数组的元素
    if array2 and type(array2) == "table" then
        for _, value in ipairs(array2) do
            seen[value] = true
        end
    end

    -- 添加第一个数组中不在第二个数组中的元素
    for _, value in ipairs(array1) do
        if not seen[value] then
            table.insert(result, value)
        end
    end

    return result
end

-- 数组去重并排序
---@param array table 数组
---@param comparator function|nil 比较函数（可选）
---@return table 去重排序后的数组
function VectorHelper.ArrayUniqueSort(array, comparator)
    local uniqueArray = VectorHelper.UniqueArray(array)

    if comparator and type(comparator) == "function" then
        table.sort(uniqueArray, comparator)
    else
        table.sort(uniqueArray)
    end

    return uniqueArray
end

-- 获取数组长度（序列边界，与 # 等价；rawlen 不触发 __len 元方法）
---@param array table 数组
---@return number 数组长度
function VectorHelper.ArrayLength(array)
    if not array or type(array) ~= "table" then
        return 0
    end

    return rawlen(array)
end

-- 统计表的键值对数量（pairs 计数）：稀疏表、纯键值表用它，rawlen / # 量不出这个数
---@param array table 表
---@return number 键值对数量
function VectorHelper.CountPairs(array)
    if not array or type(array) ~= "table" then
        return 0
    end

    local count = 0
    for _, value in pairs(array) do
        count = count + 1
    end

    return count
end

-- 检查数组是否为空
---@param array table 数组
---@return boolean 是否为空
function VectorHelper.ArrayIsEmpty(array)
    return VectorHelper.ArrayLength(array) == 0
end

-- 清空数组（逐位置 nil，不做 table.remove 搬移）
---@param array table 数组
function VectorHelper.ArrayClear(array)
    if array and type(array) == "table" then
        for i = #array, 1, -1 do
            array[i] = nil
        end
    end
end
