import Foundation
import Testing
@testable import OrbKit

@Suite struct SceneContractTests {
    struct Valid: Decodable { var name: String; var beats: Int; var spec: DiagramSpec }
    struct Invalid: Decodable { var name: String; var why: String; var beats: Int; var spec: DiagramSpec; var repaired: DiagramSpec? }
    struct Examples: Decodable { var valid: [Valid]; var invalid: [Invalid] }

    static let contracts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../contracts")
        .standardized

    static func examples() throws -> Examples {
        try JSONDecoder().decode(Examples.self, from: Data(contentsOf: contracts.appending(path: "scene-examples.json")))
    }

    @Test func validExamplesHaveNoProblemsAndRepairLeavesThemAlone() throws {
        let valid = try Self.examples().valid
        #expect(!valid.isEmpty)
        for c in valid {
            #expect(c.spec.problems(beats: c.beats).isEmpty, Comment(rawValue: c.name))
            #expect(c.spec.repaired(beats: c.beats) == c.spec, Comment(rawValue: c.name))
        }
    }

    @Test func invalidExamplesAreFoundAndRepairedAsTheContractSays() throws {
        let invalid = try Self.examples().invalid
        #expect(invalid.count >= 10)
        for c in invalid {
            #expect(!c.spec.problems(beats: c.beats).isEmpty, Comment(rawValue: c.why))
            let fixed = c.spec.repaired(beats: c.beats)
            #expect(fixed == c.repaired, Comment(rawValue: c.name))
            if let fixed { #expect(fixed.problems(beats: c.beats).isEmpty, Comment(rawValue: c.name)) }
        }
    }

    @Test func theSchemaAndTheTypesAgreeOnEveryEnum() throws {
        let data = try Data(contentsOf: Self.contracts.appending(path: "scene.schema.json"))
        let schema = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let props = schema["properties"] as! [String: Any]
        let node = ((props["nodes"] as! [String: Any])["items"] as! [String: Any])["properties"] as! [String: Any]
        func enumOf(_ p: [String: Any], _ key: String) -> Set<String> { Set((p[key] as! [String: Any])["enum"] as! [String]) }
        #expect(enumOf(props, "layout") == Set(DiagramSpec.Layout.allCases.map(\.rawValue)))
        #expect(enumOf(node, "shape") == Set(DiagramSpec.Shape.allCases.map(\.rawValue)))
        #expect(enumOf(node, "tone") == Set(DiagramSpec.Tone.allCases.map(\.rawValue)))
    }

    @Test func encodingKeepsTheWireKeys() throws {
        let c = try Self.examples().valid[0]
        let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(c.spec)) as! [String: Any]
        let source = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.contracts.appending(path: "scene-examples.json"))) as! [String: Any]
        let expected = ((source["valid"] as! [[String: Any]])[0])["spec"] as! [String: Any]
        #expect(NSDictionary(dictionary: raw).isEqual(to: expected))
    }
}
