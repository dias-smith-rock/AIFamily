import Foundation

/// 日程侧滑 / 下拉刷新卡死排查埋点。控制台过滤：`ScheduleFreeze`
enum ScheduleFreezeProbe {
    private static let prefix = "[ScheduleFreeze]"

    @MainActor
    private static var seq = 0

    @MainActor
    private static func nextSeq() -> Int {
        seq += 1
        return seq
    }

    @MainActor
    static func log(_ event: String, _ fields: [String: String] = [:]) {
        #if DEBUG
        let n = nextSeq()
        print(format(seq: n, phase: nil, event: event, fields: fields))
        #endif
    }

    @MainActor
    static func begin(_ event: String, _ fields: [String: String] = [:]) -> Int {
        let n = nextSeq()
        #if DEBUG
        print(format(seq: n, phase: "BEGIN", event: event, fields: fields))
        #endif
        return n
    }

    @MainActor
    static func end(_ token: Int, _ event: String, _ fields: [String: String] = [:]) {
        #if DEBUG
        print(format(seq: token, phase: "END", event: event, fields: fields))
        #endif
    }

    private static func format(seq: Int, phase: String?, event: String, fields: [String: String]) -> String {
        var parts = ["\(prefix) #\(seq)"]
        if let phase {
            parts.append(phase)
        }
        parts.append(event)
        let body = fields
            .map { "\($0.key)=\($0.value)" }
            .sorted()
            .joined(separator: " ")
        if body.isEmpty == false {
            parts.append(body)
        }
        return parts.joined(separator: " ")
    }
}
