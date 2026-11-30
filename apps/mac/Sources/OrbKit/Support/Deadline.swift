/// `work`'s result, or nil when `budget` passes first; `work` is cancelled then.
func within<T: Sendable>(_ budget: Duration, _ work: @escaping @Sendable () async throws -> T) async -> Result<T, Error>? {
    await withTaskGroup(of: Result<T, Error>?.self) { group in
        group.addTask {
            do { return .success(try await work()) } catch { return .failure(error) }
        }
        group.addTask {
            try? await Task.sleep(for: budget)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}
