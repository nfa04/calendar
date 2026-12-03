import Cocoa
import FlutterMacOS
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import calendar_masha

/// The Mac side of `shrinkOnMac` (lib/photos.dart). CI runs these on a Mac
/// (the "macOS native tests" job in ci.yml).
class PictureChannelTests: XCTestCase {

  /// A picture the way an iPhone saves it: HEIC, stored landscape with an
  /// orientation tag saying "turn it a quarter to show it" (EXIF 6).
  private func iPhoneHeic(width: Int, height: Int) throws -> Data {
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    ctx.setFillColor(red: 0.8, green: 0.5, blue: 0.3, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try XCTUnwrap(ctx.makeImage())
    let out = NSMutableData()
    let dest = try XCTUnwrap(
      CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil),
      "this Mac can't write HEIC")
    CGImageDestinationAddImage(
      dest, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    return out as Data
  }

  private func size(ofJpeg data: Data) throws -> (Int, Int, String) {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let props = try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    return (
      try XCTUnwrap(props[kCGImagePropertyPixelWidth] as? Int),
      try XCTUnwrap(props[kCGImagePropertyPixelHeight] as? Int),
      try XCTUnwrap(CGImageSourceGetType(source) as String?)
    )
  }

  func testHeicBecomesAnUprightShrunkJpeg() throws {
    let heic = try iPhoneHeic(width: 3000, height: 2000)
    let jpeg = try XCTUnwrap(PictureChannel.toJpeg(heic, maxEdge: 1400))
    let (w, h, type) = try size(ofJpeg: jpeg)
    XCTAssertEqual(type, UTType.jpeg.identifier)
    // turned upright: portrait now, longest side cut to maxEdge
    XCTAssertEqual(h, 1400)
    XCTAssertEqual(Double(w), 1400.0 * 2 / 3, accuracy: 2)
  }

  func testNotAPictureGivesNil() {
    XCTAssertNil(PictureChannel.toJpeg(Data([1, 2, 3]), maxEdge: 1400))
  }

  /// The call exactly as lib/photos.dart sends it.
  func testTheChannelCallFromDart() throws {
    let heic = try iPhoneHeic(width: 600, height: 400)
    let done = expectation(description: "result")
    var answer: Any?
    PictureChannel.handle(
      FlutterMethodCall(
        methodName: "toJpeg",
        arguments: ["bytes": FlutterStandardTypedData(bytes: heic), "maxEdge": 1400])
    ) {
      answer = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 10)
    let jpeg = try XCTUnwrap(answer as? FlutterStandardTypedData)
    let (w, h, _) = try size(ofJpeg: jpeg.data)
    XCTAssertEqual(w, 400)  // already small enough: only turned upright
    XCTAssertEqual(h, 600)
    XCTAssertEqual(PictureChannel.name, "org.nfa04.calendar/picture")
  }
}
