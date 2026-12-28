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
    let types = documents.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }

    // The preferred identifier can depend on which apps are installed.
    // Exercise Fog of World's identifiers even on a clean simulator.
    let formats = [
      "mldx": ["com.memolanes.mldx"],
      "fwss": ["com.ollix.fogofworld.snapshot"],
      "gpx": ["com.topografix.gpx", "public.gpx"],
      "kml": ["com.google.earth.kml", "public.kml"],
      "csv": ["public.comma-separated-values-text"],
      "zip": ["public.zip-archive", "com.pkware.zip-archive"],
    ]
    XCTAssertEqual(Set(types), Set(formats.values.joined()))
    for (ext, identifiers) in formats {
      let preferred = try XCTUnwrap(UTType(filenameExtension: ext))
      XCTAssertTrue(identifiers.contains(preferred.identifier), "\(ext): \(preferred.identifier)")
      for identifier in identifiers {
        for representations in [[identifier], [identifier, "public.file-url", "public.url"]] {
          XCTAssertTrue(rule.evaluate(with: ["extensionItems": [item([representations])]]), identifier)
        }
      }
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
    for type in [
      "public.jpeg", "public.mpeg-4", "com.adobe.pdf", "public.plain-text", "com.garmin.tcx",
    ] {
      XCTAssertFalse(matches([item([file + [type]])]), type)
    }
  }
}
