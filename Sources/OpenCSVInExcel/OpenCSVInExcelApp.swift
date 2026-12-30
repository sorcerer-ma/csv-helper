import AppKit
import OpenCSVInExcelCore

@main
@MainActor
final class OpenCSVInExcelApp: NSObject, NSApplicationDelegate {
    private var files: [URL] = []
    private var scheduled: Task<Void, Never>?
    private var finishedLaunching = false
    private var running = false

    static func main() {
        let application = NSApplication.shared
        let delegate = OpenCSVInExcelApp()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        finishedLaunching = true
        schedule()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        files.append(contentsOf: urls)
        schedule()
    }

    private func schedule() {
        guard finishedLaunching, !running else { return }
        scheduled?.cancel()
        scheduled = Task {
            // Coalesce document events sent separately during launch.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            await run()
        }
    }

    private func run() async {
        scheduled = nil
        running = true
        do {
            let cache = try await Task.detached(priority: .userInitiated) {
                let cache = try CSVCache.applicationCache()
                cache.removeExpiredCopies()
                return cache
            }.value
            if files.isEmpty {
                Dialogs.showHelp()
            }
            while !files.isEmpty {
                let batch = files
                files.removeAll(keepingCapacity: true)
                await process(batch, cache: cache)
            }
        } catch {
            if files.isEmpty { Dialogs.showHelp() }
            Dialogs.showError(file: nil, message: error.localizedDescription)
        }
        NSApplication.shared.terminate(nil)
    }

    private func process(_ batch: [URL], cache: CSVCache) async {
        let workspace = NSWorkspace.shared
        guard let excel = workspace.urlForApplication(withBundleIdentifier: "com.microsoft.Excel") else {
            Dialogs.showError(
                file: batch.count == 1 ? batch.first : nil,
                message: "未找到 Microsoft Excel，无法打开所选文件。Microsoft Excel was not found."
            )
            return
        }

        var published: [(original: URL, copy: CSVCache.Handoff)] = []
        for file in batch {
            do {
                let (candidates, previews) = try await Task.detached(priority: .userInitiated) {
                    let candidates = try CSVEncoding.candidates(for: CSVFiles.read(file))
                    let previews = candidates.count > 1 ? CSVEncoding.previews(for: candidates) : []
                    return (candidates, previews)
                }.value
                let choice: Int
                if candidates.count == 1 {
                    choice = 0
                } else {
                    guard let index = Dialogs.chooseEncoding(file: file, previews: previews),
                          candidates.indices.contains(index) else { continue }
                    choice = index
                }
                let text = candidates[choice].text
                let copy = try await Task.detached(priority: .userInitiated) {
                    let prepared = try cache.makeCopy(text: text, originalName: file.lastPathComponent)
                    return try prepared.markHandedOff()
                }.value
                published.append((file, copy))
            } catch {
                Dialogs.showError(file: file, message: error.localizedDescription)
            }
        }
        guard !published.isEmpty else { return }

        let batchCopies = published
        let handoffs = await Task.detached(priority: .userInitiated) {
            batchCopies.map { original, copy in (original, Result { try copy.validatedURL() }) }
        }.value

        var ready: [(original: URL, copy: URL)] = []
        var failures: [(original: URL, error: Error)] = []
        for (original, outcome) in handoffs {
            switch outcome {
            case let .success(copy): ready.append((original, copy))
            case let .failure(error): failures.append((original, error))
            }
        }
        defer {
            for (original, error) in failures {
                Dialogs.showError(file: original, message: error.localizedDescription)
            }
        }
        guard !ready.isEmpty else { return }

        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        // The workspace callback can outlive the document event that initiated it.
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                workspace.open(ready.map(\.copy), withApplicationAt: excel, configuration: options) { _, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        } catch {
            let names = ready.map { $0.original.lastPathComponent }.joined(separator: "\n")
            let message = "无法在 Excel 中打开副本。Could not open copies in Excel.\n\(error.localizedDescription)"
            if ready.count == 1 {
                Dialogs.showError(file: ready[0].original, message: message)
            } else {
                Dialogs.showError(file: nil, message: message + "\n\n" + names)
            }
        }
    }
}
