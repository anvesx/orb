import Foundation
import Testing
@testable import OrbKit

@Suite struct FailureTests {
    static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../contracts/failures.json").standardized

    struct Contract: Decodable {
        struct Entry: Decodable { var code, severity, title, say: String; var actions: [String] }
        struct Status: Decodable { var code, title: String }
        var failures: [Entry]
        var statuses: [Status]
        var examples: [JSONValue]
    }

    func contract() throws -> Contract { try JSONDecoder().decode(Contract.self, from: Data(contentsOf: Self.url)) }

    @Test func theCatalogueIsTheSharedContract() throws {
        let c = try contract()
        #expect(Set(Failure.catalogue.keys) == Set(c.failures.map(\.code)))
        for e in c.failures {
            let f = try #require(Failure.catalogue[e.code])
            #expect(f.severity.rawValue == e.severity && f.title == e.title && f.say == e.say, "\(e.code)")
            #expect(f.actions.map(\.rawValue) == e.actions, "\(e.code)")
        }
        #expect(Failure.statuses == Dictionary(uniqueKeysWithValues: c.statuses.map { ($0.code, $0.title) }))
    }

    @Test func aWorkerFailureCarriesItsWordsAndDetail() throws {
        let c = try contract()
        let data = try JSONEncoder().encode(c.examples[0])
        let f = try #require(BenchEvent(data: data).flatMap(Failure.init))
        #expect(f.code == "key_rejected" && f.fatal && f.actions == [.openSettings])
        #expect(f.detail == "Gemini Live refused the API key.")
        let unknown = try #require(BenchEvent(data: Data(#"{"type":"failure","code":"new_thing"}"#.utf8)).flatMap(Failure.init))
        #expect(unknown.code == "new_thing" && unknown.fatal && unknown.title == "Something went wrong")  // safe default
    }
}
