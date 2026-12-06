import Foundation

/// A `CFBundleVersion` such as `20261206.1934`, compared one integer at a time.
nonisolated struct AppBuild: Comparable, Sendable {
    private let components: [Int]

    init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil }
        guard numbers.count == parts.count else { return nil }
        components = numbers
    }

    static let current = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        .flatMap(AppBuild.init)

    static func == (lhs: AppBuild, rhs: AppBuild) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }

    static func < (lhs: AppBuild, rhs: AppBuild) -> Bool {
        for index in 0..<max(lhs.components.count, rhs.components.count) {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}
