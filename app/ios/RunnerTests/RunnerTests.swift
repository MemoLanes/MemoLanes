import UniformTypeIdentifiers
import XCTest

final class RunnerTests: XCTestCase {
  private func activationRule() throws -> NSPredicate {
    let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
    let share = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("ShareExtension.appex")))
    let config = try XCTUnwrap(share.infoDictionary?["NSExtension"] as? [String: Any])
    let attributes = try XCTUnwrap(config["NSExtensionAttributes"] as? [String: Any])
    return NSPredicate(format: try XCTUnwrap(attributes["NSExtensionActivationRule"] as? String))
  }

  private func item(_ attachments: [[String]]) -> [String: Any] {
    ["attachments": attachments.map { ["registeredTypeIdentifiers": $0] }]
  }

  func testImportTypesSupportOpenWithAndShare() throws {
    let rule = try activationRule()
    let documents = try XCTUnwrap(
      Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]])
    let types = try XCTUnwrap(documents.first?["LSItemContentTypes"] as? [String])
    XCTAssertFalse(types.contains(UTType.data.identifier))
    XCTAssertFalse(types.contains(UTType.fileURL.identifier))
    for ext in ["mldx", "fwss", "gpx", "kml", "csv", "zip"] {
      let type = try XCTUnwrap(UTType(filenameExtension: ext))
      XCTAssertTrue(types.contains(type.identifier), ext)
      XCTAssertTrue(rule.evaluate(with: ["extensionItems": [item([[type.identifier]])]]), ext)
    }
  }

  func testShareAllowsOneGenericFileButNotKnownUnrelatedTypes() throws {
    let rule = try activationRule()
    let file = ["public.file-url", "public.url"]
    func matches(_ items: [[String: Any]]) -> Bool {
      rule.evaluate(with: ["extensionItems": items])
    }
    XCTAssertTrue(matches([item([file])]))
    XCTAssertTrue(matches([item([file + ["dyn.example"]])]))
    XCTAssertFalse(matches([item([file, file])]))
    XCTAssertFalse(matches([item([file]), item([file])]))
    for type in ["public.url", "public.data", "public.plain-text"] {
      XCTAssertFalse(matches([item([[type]])]), type)
    }
    for type in ["public.jpeg", "public.mpeg-4", "com.adobe.pdf", "public.plain-text"] {
      XCTAssertFalse(matches([item([file + [type]])]), type)
    }
  }
}
