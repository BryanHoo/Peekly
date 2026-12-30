import Foundation

/// 在 Int 索引上做稳定归并，避免为各种元素类型展开标准库的 Timsort；
/// 通过间接分发阻断 SIL 闭包传播，避免为 20+ 处调用点复制整份归并循环。
/// 每轮交换读写缓冲，相等时先取左侧元素以保持原序。
public enum CompactSort {
    private nonisolated(unsafe) static var sortImpl: (Int, (Int, Int) -> Bool) -> [Int] = runMergeSort

    @inline(never)
    public static func sortedIndices(count: Int, by less: (Int, Int) -> Bool) -> [Int] {
        sortImpl(count, less)
    }

    @inline(never)
    private static func runMergeSort(count: Int, by less: (Int, Int) -> Bool) -> [Int] {
        guard count > 1 else { return count == 1 ? [0] : [] }
        var src = Array(0..<count)
        var dst = Array(repeating: 0, count: count)
        var width = 1
        while width < count {
            // 每轮只借用一次两个独立数组的缓冲，归并时不再逐项检查数组是否需要复制。
            src.withUnsafeBufferPointer { input in
                dst.withUnsafeMutableBufferPointer { output in
                    var left = 0
                    while left < count {
                        let mid = min(left + width, count)
                        let right = min(mid + width, count)
                        var i = left
                        var j = mid
                        for k in left..<right {
                            if j < right && (i == mid || less(input[j], input[i])) {
                                output[k] = input[j]
                                j += 1
                            } else {
                                output[k] = input[i]
                                i += 1
                            }
                        }
                        left = right
                    }
                }
            }
            swap(&src, &dst)
            width *= 2
        }
        return src
    }
}

public extension String {
    /// 共享按行切分，避免各处 `.split(whereSeparator: \.isNewline)` 触发多份泛型/闭包特化膨胀
    @inline(never)
    func splitLines(omittingEmpty: Bool = true) -> [Substring] {
        split(omittingEmptySubsequences: omittingEmpty, whereSeparator: \.isNewline)
    }

    /// 共享按空白切分，避免各处 `.split(whereSeparator: \.isWhitespace)` 重复特化
    @inline(never)
    func splitWhitespace() -> [Substring] {
        split(whereSeparator: \.isWhitespace)
    }

    /// 紧凑静态词表展开（单段字面量替代数十条独立 String 数组/集合初始化指令，显著缩小代码段）
    @inline(never)
    var wordList: [String] { splitWhitespace().map(String.init) }

    /// 紧凑静态词集合展开
    @inline(never)
    var wordSet: Set<String> { Set(wordList) }
}

public extension Array {
    /// 稳定排序并返回新数组（复用索引归并排序，避免 Timsort 泛型膨胀）
    func compactSorted(by areInIncreasingOrder: (Element, Element) -> Bool) -> [Element] {
        guard count > 1 else { return self }
        let order = CompactSort.sortedIndices(count: count) { areInIncreasingOrder(self[$0], self[$1]) }
        var out: [Element] = []
        out.reserveCapacity(count)
        for idx in order { out.append(self[idx]) }
        return out
    }

    /// 原地稳定排序（复用索引归并排序）
    mutating func compactSort(by areInIncreasingOrder: (Element, Element) -> Bool) {
        guard count > 1 else { return }
        self = compactSorted(by: areInIncreasingOrder)
    }
}

public extension Array where Element: Comparable {
    func compactSorted() -> [Element] { compactSorted(by: <) }
    mutating func compactSort() { compactSort(by: <) }
}
