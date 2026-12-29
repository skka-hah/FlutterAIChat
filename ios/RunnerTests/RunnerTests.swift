import Flutter
import UIKit
import XCTest

class RunnerTests: XCTestCase {
  func testApplicationSceneUsesFlutterDelegateAndStoryboard() throws {
    let manifest = try XCTUnwrap(
      Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
    let configurations = try XCTUnwrap(manifest["UISceneConfigurations"] as? [String: Any])
    let scenes = try XCTUnwrap(
      configurations["UIWindowSceneSessionRoleApplication"] as? [[String: Any]])
    let scene = try XCTUnwrap(scenes.first)
    let delegateName = try XCTUnwrap(scene["UISceneDelegateClassName"] as? String)
    let delegateClass = try XCTUnwrap(NSClassFromString(delegateName))
    XCTAssertTrue(delegateClass is FlutterSceneDelegate.Type)
    XCTAssertEqual(scene["UISceneStoryboardFile"] as? String, "Main")
  }
}
