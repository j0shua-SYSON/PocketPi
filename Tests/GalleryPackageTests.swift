import XCTest

final class GalleryPackageTests: XCTestCase {
    func testOnlyPublishedVersionsCanBecomeInstallArguments() {
        let name = "@example/pi-tools"
        for version in ["1.2.3","0.0.0-0","1.2.3-beta.5+build.07"] { XCTAssertTrue(GalleryPackage.valid(name:name,version:version)) }
        for version in ["latest","1.2.3@invalid","01.2.3","1.2.3-01","1.2.3-alpha..5","1.2.3+.","1.2.3\n"] {
            XCTAssertFalse(GalleryPackage.valid(name:name,version:version),version)
        }
        for invalid in ["--help","../test","pkg;echo","npm:@scope/pkg","@scope/pkg@1"] {
            XCTAssertFalse(GalleryPackage.valid(name:invalid,version:"1.0.0"),invalid)
        }
        XCTAssertEqual(GalleryPackage.npmIdentity("npm:@example/pi-tools@^1.2")?.name,name)
        XCTAssertEqual(GalleryPackage.npmIdentity("npm:pkg@~8")?.specification,"~8")
        XCTAssertNil(GalleryPackage.npmIdentity("npm:@example/pi-tools")?.specification)
        XCTAssertNil(GalleryPackage.npmIdentity("git:github.com/example/pi-tools"))
    }

    func testUpdateComparisonHandlesLargeAndMalformedVersions() {
        func package(_ version:String) -> GalleryPackage {
            GalleryPackage(id:"pkg",version:version,summary:"",homepage:nil,repository:nil)
        }
        XCTAssertTrue(package("100000000000000000000.0.0").newer(than:"npm:pkg@9.0.0"))
        XCTAssertTrue(package("1.0.0-rc.11").newer(than:"npm:pkg@1.0.0-rc.2"))
        XCTAssertFalse(package("1.0.0+new").newer(than:"npm:pkg@1.0.0+old"))
        XCTAssertFalse(package("").newer(than:"npm:pkg@1.0.0"))
        XCTAssertFalse(package("2.0.0").newer(than:"npm:other@1.0.0"))
    }
}
