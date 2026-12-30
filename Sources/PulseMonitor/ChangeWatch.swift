import Foundation

/// Directory events discover files, but a writer can keep a descriptor open for
/// an entire session. Watch those inodes too. All calls run on the monitor queue.
final class ChangeWatch {
    private let queue: DispatchQueue
    private let deliver: (Set<URL>) -> Void
    private var files = [URL: DispatchSourceFileSystemObject]()
    private var known = Set<URL>()
    private var pending = Set<URL>()
    private var batch: DispatchSourceTimer?
    private var lastLogRead = -Double.infinity
    private var due = Double.infinity
    private var cadence = WriteCadence()
    private var delivered = [URL: FileStamp]()

    // Directory and descriptor notifications often describe the same physical write.
    private struct FileStamp: Equatable {
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int

        init?(_ url: URL) {
            var s = stat()
            guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
            inode = s.st_ino
            size = s.st_size
            seconds = s.st_mtimespec.tv_sec
            nanos = s.st_mtimespec.tv_nsec
        }
    }

    init(queue: DispatchQueue, deliver: @escaping (Set<URL>) -> Void) {
        self.queue = queue
        self.deliver = deliver
    }

    func sync(_ desired: Set<URL>, changed: Set<URL>, full: Bool) {
        if !full && known == desired && changed.allSatisfy({ files[$0] != nil }) { return }
        for url in known.subtracting(desired) {
            files.removeValue(forKey: url)?.cancel()
            delivered.removeValue(forKey: url)
        }
        if full { delivered.removeAll(keepingCapacity: true) }
        let added = full ? desired : desired.subtracting(known).union(changed.intersection(desired))
        known = desired
        for url in added where files[url] == nil {
            let fd = open(url.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { close(fd); continue }
            let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .extend, .rename, .delete, .revoke], queue: queue)
            watch.setCancelHandler { close(fd) }
            watch.setEventHandler { [weak self] in
                guard let self, let current = self.files[url], current.handle == fd else { return }
                if !current.data.intersection([.rename, .delete, .revoke]).isEmpty {
                    self.files.removeValue(forKey: url)?.cancel()
                }
                self.enqueue([url])
            }
            files[url] = watch
            watch.resume()
        }
    }

    /// Directory events can arrive long after the vnode delivered the same write.
    /// Discard those echoes without starting another timer.
    func directoryChanged(_ paths: Set<URL>) {
        enqueue(paths.filter { url in
            guard !pending.contains(url) else { return false }
            guard files[url] != nil, let last = delivered[url] else { return true }
            return FileStamp(url) != last
        })
    }

    /// Bound the work during streaming writes without postponing a busy file indefinitely.
    func enqueue(_ paths: Set<URL>) {
        guard !paths.isEmpty else { return }
        pending.formUnion(paths)
        let now = ProcessInfo.processInfo.systemUptime
        // A desktop notification can advance the deadline for an existing
        // batch. Reuse one disarmed timer instead of queuing cancelled wakeups.
        let desktop = paths.contains { $0.pathExtension == "log" }
        let delay = desktop ? max(0, lastLogRead + 0.055 - now) : cadence.delay(at: now)
        guard now + delay < due else { return }
        if delay == 0 {
            if due.isFinite { batch?.schedule(deadline: .distantFuture) }
            flush()
            return
        }
        if batch == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.flush() }
            timer.resume()
            batch = timer
        }
        due = now + delay
        batch?.schedule(deadline: .now() + delay, leeway: .milliseconds(4))
    }

    private func flush() {
        due = .infinity
        var changed = Set<URL>()
        for url in pending {
            // Capture before reading so an append during the read is never lost.
            let stamp = FileStamp(url)
            if stamp == nil || stamp != delivered[url] { changed.insert(url) }
            if known.contains(url) { delivered[url] = stamp }
        }
        pending.removeAll(keepingCapacity: true)
        guard !changed.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        cadence.recordRead(at: now)
        if changed.contains(where: { $0.pathExtension == "log" }) { lastLogRead = now }
        deliver(changed)
    }

    func stop() {
        batch?.cancel()
        batch = nil
        due = .infinity
        lastLogRead = -.infinity
        pending.removeAll()
        for f in files.values { f.cancel() }
        files.removeAll()
        known.removeAll()
        delivered.removeAll()
        cadence = WriteCadence()
    }
}

/// A short coalescing window for a first event, then bounded reads for streaming
/// output. This never schedules work by itself or pushes a pending deadline back.
struct WriteCadence {
    private var last = -Double.infinity
    private var start = -Double.infinity

    mutating func recordRead(at time: TimeInterval) {
        if time - last >= 0.35 { start = time }
        last = time
    }

    func delay(at time: TimeInterval) -> TimeInterval {
        let gap = time - last
        let interval = time - start >= 1 ? 0.18 : 0.06
        return max(0.012, interval - gap)
    }
}
