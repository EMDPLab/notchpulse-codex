import Foundation

/// Directory events discover files, but a writer can keep a descriptor open for
/// an entire session. Watch those inodes too. All calls run on the monitor queue.
final class ChangeWatch {
    private let queue: DispatchQueue
    private let deliver: (Set<URL>) -> Void
    private var files = [URL: DispatchSourceFileSystemObject]()
    private var known = Set<URL>()
    private var pending = Set<URL>()
    private var batch: DispatchWorkItem?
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

    /// Bound the work during streaming writes without postponing a busy file indefinitely.
    func enqueue(_ paths: Set<URL>) {
        pending.formUnion(paths)
        guard batch == nil, !pending.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.batch = nil
            var changed = Set<URL>()
            for url in self.pending {
                // Capture before reading so an append during the read is never lost.
                let stamp = FileStamp(url)
                if stamp == nil || stamp != self.delivered[url] { changed.insert(url) }
                if self.known.contains(url) { self.delivered[url] = stamp }
            }
            self.pending.removeAll(keepingCapacity: true)
            guard !changed.isEmpty else { return }
            self.cadence.recordRead(at: ProcessInfo.processInfo.systemUptime)
            self.deliver(changed)
        }
        batch = work
        let delay = cadence.delay(at: ProcessInfo.processInfo.systemUptime)
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func stop() {
        batch?.cancel()
        batch = nil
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
