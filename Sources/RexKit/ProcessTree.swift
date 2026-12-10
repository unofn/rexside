import Darwin

/// Parent processes, read with `sysctl` (`KERN_PROC_PID`).
enum ProcessTree {
    /// `pid`, its parent, that one's parent, … nearest first, stopping before launchd (pid 1). Empty when
    /// `pid` no longer exists; shorter when a process on the way exits meanwhile.
    static func chain(from pid: Int32, limit: Int = 64) -> [Int32] {
        var chain: [Int32] = []
        var p = pid
        while p > 1, chain.count < limit, !chain.contains(p), let parent = parent(of: p) {
            chain.append(p)
            p = parent
        }
        return chain
    }

    /// The parent of `pid`, or nil when there is no such process.
    static func parent(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        // A pid that doesn't exist still "succeeds", with nothing written.
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else {
            return nil
        }
        return info.kp_eproc.e_ppid
    }
}
