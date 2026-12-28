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

    init(queue: DispatchQueue, deliver: @escaping (Set<URL>) -> Void) {
        self.queue = queue
        self.deliver = deliver
    }

    func sync(_ desired: Set<URL>, changed: Set<URL>, full: Bool) {
        for url in known.subtracting(desired) { files.removeValue(forKey: url)?.cancel() }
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
            let paths = self.pending
            self.pending.removeAll(keepingCapacity: true)
            self.batch = nil
            if !paths.isEmpty { self.deliver(paths) }
        }
        batch = work
        queue.asyncAfter(deadline: .now() + .milliseconds(350), execute: work)
    }

    func stop() {
        batch?.cancel()
        batch = nil
        pending.removeAll()
        for f in files.values { f.cancel() }
        files.removeAll()
        known.removeAll()
    }
}
