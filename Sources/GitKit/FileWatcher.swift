import Foundation
import CoreServices

/// An FSEvents stream delivering batches of changed paths on the main queue: changed directories, or with
/// `fileEvents` the changed files themselves. FSEvents itself coalesces events for `latency` seconds,
/// which is our debounce.
@MainActor
final class FileWatcher {
    struct Event: Sendable {
        var path: String
        /// The kernel dropped events or the root changed: rescan everything.
        var mustRescan: Bool
    }

    private final class Box: Sendable {
        let handler: @MainActor @Sendable ([Event]) -> Void
        init(handler: @escaping @MainActor @Sendable ([Event]) -> Void) { self.handler = handler }
    }

    private var stream: FSEventStreamRef?
    private let box: Box
    let paths: [String]

    init(paths: [String], latency: TimeInterval = 0.3, fileEvents: Bool = false,
         handler: @escaping @MainActor @Sendable ([Event]) -> Void) {
        self.paths = paths
        box = Box(handler: handler)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot |
                                             (fileEvents ? kFSEventStreamCreateFlagFileEvents : 0))
        guard let s = FSEventStreamCreate(nil, fileWatcherCallback, &context, paths as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return }
        FSEventStreamSetDispatchQueue(s, DispatchQueue.main)
        if FSEventStreamStart(s) {
            stream = s
        } else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }

    isolated deinit { stop() }

    var isRunning: Bool { stream != nil }

    func stop() {
        guard let s = stream else { return }
        stream = nil
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }

    nonisolated fileprivate static func deliver(info: UnsafeMutableRawPointer, events: [Event]) {
        let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
        // The stream runs on the main queue.
        MainActor.assumeIsolated { box.handler(events) }
    }
}

private func fileWatcherCallback(_ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
                                 _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
                                 _ ids: UnsafePointer<FSEventStreamEventId>) {
    guard let info else { return }
    let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
    let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
                                         kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
    var events: [FileWatcher.Event] = []
    events.reserveCapacity(count)
    for i in 0..<count {
        guard let p = array[i] as? String else { continue }
        events.append(.init(path: p, mustRescan: flags[i] & rescan != 0))
    }
    FileWatcher.deliver(info: info, events: events)
}
