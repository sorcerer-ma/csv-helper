import AppKit
import OpenCSVInExcelCore

@main
@MainActor
final class OpenCSVInExcelApp: NSObject, NSApplicationDelegate {
    private var files: [URL] = []
    private var scheduled: Task<Void, Never>?
    private var finishedLaunching = false
    private var running = false
    private var requests = CSVOpenRequests()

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
        let converter = CSVConverter()
        if files.isEmpty {
            Dialogs.showHelp()
        }
        while !files.isEmpty {
            let batch = files
            files.removeAll(keepingCapacity: true)
            await process(batch, converter: converter)
        }
        NSApplication.shared.terminate(nil)
    }

    private func process(_ batch: [URL], converter: CSVConverter) async {
        let workspace = NSWorkspace.shared
        guard let excel = workspace.urlForApplication(withBundleIdentifier: "com.microsoft.Excel") else {
            Dialogs.showError(
                file: batch.count == 1 ? batch.first : nil,
                message: "未找到 Microsoft Excel，无法打开所选文件。Microsoft Excel was not found."
            )
            return
        }

        requests.beginBatch()
        var runningExcel: NSRunningApplication?
        var destinations: [(original: URL, sourceIdentity: CSVFiles.Identity, target: CSVFiles.OpenTarget)] = []
        for file in batch {
            guard requests.attempt(file) else { continue }
            do {
                let (document, previews) = try await Task.detached(priority: .userInitiated) {
                    let document = try CSVFiles.inspect(file)
                    let previews = document.candidates.count > 1 ? CSVEncoding.previews(for: document.candidates) : []
                    return (document, previews)
                }.value
                guard requests.attempt(document.identity) else { continue }

                let choice: Int
                if document.candidates.count == 1 {
                    choice = 0
                } else {
                    guard let index = Dialogs.chooseEncoding(file: file, previews: previews),
                          document.candidates.indices.contains(index) else { continue }
                    choice = index
                }
                if runningExcel == nil || runningExcel?.isTerminated == true {
                    let launch = NSWorkspace.OpenConfiguration()
                    launch.activates = false
                    runningExcel = try await workspace.openApplication(at: excel, configuration: launch)
                }
                guard let runningExcel, !runningExcel.isTerminated else { throw ExcelUnavailable() }
                guard let target = try await converter.prepare(document, choice: choice, excel: runningExcel) else { continue }
                // Keep the converted inode deduplicated within this batch as well.
                if case let .original(original) = target { _ = requests.attempt(original.identity) }
                destinations.append((file, document.identity, target))
            } catch {
                Dialogs.showError(file: file, message: error.localizedDescription)
            }
        }
        guard !destinations.isEmpty else { return }

        let batchDestinations = destinations
        let handoffs = await Task.detached(priority: .userInitiated) {
            batchDestinations.map { original, sourceIdentity, target in
                (original, sourceIdentity, target, Result { try target.validatedURL() })
            }
        }.value

        var ready: [CSVExcelHandoff.Delivery] = []
        var failures: [(original: URL, message: String)] = []
        for (original, sourceIdentity, target, outcome) in handoffs {
            switch outcome {
            case let .success(destination):
                ready.append(.init(sourceIdentity: sourceIdentity, original: original,
                                   destination: destination, target: target))
            case let .failure(error):
                let converted = target.wasConvertedInPlace ? [original] : []
                failures.append((original, handoffMessage(error.localizedDescription, converted: converted)))
            }
        }
        defer {
            for (original, message) in failures {
                Dialogs.showError(file: original, message: message)
            }
        }
        guard !ready.isEmpty else { return }

        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        let handoff = CSVExcelHandoff(ready)
        do {
            let readOnlyOriginals = try await handoff.open { urls in
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    workspace.open(urls, withApplicationAt: excel, configuration: options) { app, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if app != nil {
                            continuation.resume()
                        } else {
                            continuation.resume(throwing: ExcelUnavailable())
                        }
                    }
                }
            }
            for delivery in ready { requests.recordCompleted(delivery) }
            if !readOnlyOriginals.isEmpty { Dialogs.showReadOnlyCopies(files: readOnlyOriginals) }
        } catch {
            let names = ready.map { $0.original.lastPathComponent }.joined(separator: "\n")
            let detail = ready.count == 1 ? error.localizedDescription : error.localizedDescription + "\n\n" + names
            let message = handoffMessage(detail, converted: handoff.convertedOriginals)
            Dialogs.showError(file: ready.count == 1 ? ready[0].original : nil, message: message)
        }
    }

    private func handoffMessage(_ detail: String, converted: [URL]) -> String {
        let message = "无法在 Excel 中打开 CSV。Could not open CSV files in Excel.\n\(detail)"
        guard !converted.isEmpty else { return message }
        let paths = converted.map(\.path).joined(separator: "\n")
        return message + "\n\n这些原文件已转换为 UTF-8 BOM。These originals were already converted to UTF-8 with BOM.\n" + paths
    }
}

private actor CSVConverter {
    private var fallbackCache: CSVCache?

    func prepare(_ document: CSVFiles.Document, choice: Int, excel: NSRunningApplication) throws -> CSVFiles.OpenTarget? {
        try document.prepareForExcel(selection: choice, confirmExcelAvailable: {
            if excel.isTerminated { throw ExcelUnavailable() }
        }) {
            if let fallbackCache { return fallbackCache }
            let cache = try CSVCache.applicationCache()
            cache.removeExpiredCopies()
            fallbackCache = cache
            return cache
        }
    }
}

private struct ExcelUnavailable: LocalizedError {
    var errorDescription: String? {
        "Microsoft Excel 无法使用。Microsoft Excel is unavailable."
    }
}
