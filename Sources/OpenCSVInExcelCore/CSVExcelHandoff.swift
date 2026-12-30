import Foundation

public struct CSVOpenRequests {
    private var completedPaths: Set<URL> = []
    private var completedFiles: Set<CSVFiles.Identity> = []
    private var attemptedPaths: Set<URL> = []
    private var attemptedFiles: Set<CSVFiles.Identity> = []

    public init() {}

    public mutating func beginBatch() {
        attemptedPaths.removeAll(keepingCapacity: true)
        attemptedFiles.removeAll(keepingCapacity: true)
    }

    public mutating func attempt(_ url: URL) -> Bool {
        let path = url.standardizedFileURL
        return !completedPaths.contains(path) && attemptedPaths.insert(path).inserted
    }

    public mutating func attempt(_ identity: CSVFiles.Identity) -> Bool {
        !completedFiles.contains(identity) && attemptedFiles.insert(identity).inserted
    }

    public mutating func recordCompleted(_ delivery: CSVExcelHandoff.Delivery) {
        completedPaths.insert(delivery.original.standardizedFileURL)
        completedFiles.insert(delivery.sourceIdentity)
        if case let .original(original) = delivery.target { completedFiles.insert(original.identity) }
    }
}

public struct CSVExcelHandoff {
    public struct Delivery: Sendable {
        let sourceIdentity: CSVFiles.Identity
        public let original: URL
        public let destination: URL
        let target: CSVFiles.OpenTarget

        public init(sourceIdentity: CSVFiles.Identity, original: URL, destination: URL, target: CSVFiles.OpenTarget) {
            self.sourceIdentity = sourceIdentity
            self.original = original
            self.destination = destination
            self.target = target
        }
    }

    public let deliveries: [Delivery]

    public init(_ deliveries: [Delivery]) {
        self.deliveries = deliveries
    }

    public var convertedOriginals: [URL] {
        deliveries.compactMap { $0.target.wasConvertedInPlace ? $0.original : nil }
    }

    @MainActor
    public func open(using request: ([URL]) async throws -> Void) async throws -> [URL] {
        try await request(deliveries.map(\.destination))
        return deliveries.compactMap { delivery in
            if case .copy = delivery.target { return delivery.original }
            return nil
        }
    }
}
