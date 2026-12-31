// ChildProcessGroups.swift
// The process groups a child's own children run in when those are not the
// child's: work it started in the background, set apart from it so that it
// outlives the child. A signal to the child, or to the child's group, does
// not reach it, and once the child exits nothing ties it to the child any
// more — its parent is then launchd. So the groups are found while the child
// lives, and ended after it has gone: ended first, a child that waits on its
// work would see it end and act on that.

import Foundation
import Darwin

enum ChildProcessGroups {

    /// The groups of `pid`'s direct children that are neither `pid`'s own
    /// group nor this app's.
    static func foreign(ofParent pid: pid_t) -> [pid_t] {
        guard pid > 1 else { return [] }
        let parentGroup = getpgid(pid)
        let ownGroup = getpgrp()
        var groups: [pid_t] = []
        for child in children(of: pid) {
            let group = getpgid(child)
            guard group > 1, group != parentGroup, group != ownGroup,
                  !groups.contains(group) else { continue }
            groups.append(group)
        }
        return groups
    }

    /// `pid`'s direct children, as the kernel lists them now.
    static func children(of pid: pid_t) -> [pid_t] {
        let type = UInt32(PROC_PPID_ONLY)
        let needed = proc_listpids(type, UInt32(pid), nil, 0)
        guard needed > 0 else { return [] }
        // Room for children started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(needed) / MemoryLayout<pid_t>.size + 32)
        let filled = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(type, UInt32(pid), buffer.baseAddress, Int32(buffer.count))
        }
        guard filled > 0 else { return [] }
        return pids.prefix(Int(filled) / MemoryLayout<pid_t>.size).filter { $0 > 0 && $0 != pid }
    }

    /// End `groups` once the child that started them has gone (`isGone`),
    /// waiting at most `wait` for it: SIGTERM to each group, and SIGKILL to
    /// any still there `grace` later. Off the main thread.
    static func end(_ groups: [pid_t], wait: TimeInterval, grace: TimeInterval = 3,
                    after isGone: @escaping @Sendable () -> Bool) {
        guard !groups.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            let deadline = Date().addingTimeInterval(wait)
            while !isGone(), Date() < deadline { usleep(50_000) }
            for group in groups { killpg(group, SIGTERM) }
            let killAt = Date().addingTimeInterval(grace)
            while Date() < killAt, groups.contains(where: { killpg($0, 0) == 0 }) { usleep(100_000) }
            for group in groups where killpg(group, 0) == 0 { killpg(group, SIGKILL) }
        }
    }
}
