import XCTest
@testable import CropCore

/// Working copies of photographs kept on the Mac's own disk, so that a page can be shown without the disk the
/// photographs live on, which may be asleep and take seconds to wake.
final class PhotoCacheTests: XCTestCase {
    var folder: URL!
    var cache: PhotoCache!
    override func setUpWithError() throws {
        folder=FileManager.default.temporaryDirectory.appendingPathComponent("photocache-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder.appendingPathComponent("photos"),withIntermediateDirectories:true)
        cache=PhotoCache(folder:folder.appendingPathComponent("cache"),limit:50_000_000)
    }
    override func tearDown() {PhotoCache.shared=nil;try? FileManager.default.removeItem(at:folder)}
    func photo(_ name: String, width: Int = 800, height: Int = 600, gray: CGFloat = 0.5) throws -> URL {
        let c=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray:gray,alpha:1));c.fill(CGRect(x:0,y:0,width:width,height:height));c.setFillColor(CGColor(gray:0,alpha:1));c.fill(CGRect(x:width/4,y:height/4,width:width/8,height:height/2))
        let url=folder.appendingPathComponent("photos/"+name);try Exporter.encode(c.makeImage()!,as:.png,quality:1,dpi:nil).write(to:url);return url
    }
    func testAPhotographReadOnceIsShownAgainWithoutItsDisk() throws {
        PhotoCache.shared=cache
        let url=try photo("a.png")
        XCTAssertFalse(cache.holds(url.path))
        let first=try Imaging.load(url,maxPixel:PhotoCache.pixels);cache.waitUntilWritten()
        XCTAssertTrue(cache.holds(url.path),"Reading it at working size keeps a copy")
        // The disk goes away, as good as asleep.
        let away=folder.appendingPathComponent("photos-away");try FileManager.default.moveItem(at:folder.appendingPathComponent("photos"),to:away)
        let again=try Imaging.load(url,maxPixel:PhotoCache.pixels)
        XCTAssertEqual(again.width,first.width);XCTAssertEqual(again.height,first.height)
        XCTAssertEqual(try Imaging.load(url,maxPixel:200).width,200,"Smaller sizes come from the copy too")
        XCTAssertEqual(cache.originalSize(url.path),CGSize(width:800,height:600),"How large the photograph itself is was noted with the copy")
        XCTAssertNil(cache.originalSize("/nowhere/else.png"))
        XCTAssertThrowsError(try Imaging.load(url,maxPixel:100000),"Full size, as export wants, is only ever the original")
        // Without the cache nothing is kept and the original is always read.
        PhotoCache.shared=nil;XCTAssertThrowsError(try Imaging.load(url,maxPixel:200))
    }
    func testOnlyWorkingSizeReadsMakeACopyAndTheCopyIsTheSamePicture() throws {
        PhotoCache.shared=cache
        let url=try photo("b.png",width:1200,height:900,gray:0.8)
        _=try Imaging.load(url,maxPixel:300);cache.waitUntilWritten();XCTAssertFalse(cache.holds(url.path),"A small read does not make a copy smaller than a page needs")
        let original=try Imaging.load(url,maxPixel:PhotoCache.pixels);cache.waitUntilWritten()
        let copy=try XCTUnwrap(cache.image(for:url.path,maxPixel:PhotoCache.pixels))
        func tone(_ image: CGImage, _ x: Int, _ y: Int) -> Int {var px=[UInt8](repeating:0,count:4);CGContext(data:&px,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(image,in:CGRect(x:-x,y:-(image.height-1-y),width:image.width,height:image.height));return Int(px[0])}
        XCTAssertEqual(copy.width,original.width);XCTAssertEqual(tone(copy,100,100),tone(original,100,100),accuracy:3);XCTAssertEqual(tone(copy,400,450),tone(original,400,450),accuracy:3)
    }
    func testACopyOfAPhotographThatHasChangedIsDropped() throws {
        PhotoCache.shared=cache
        let url=try photo("c.png");_=try Imaging.load(url,maxPixel:PhotoCache.pixels);cache.waitUntilWritten()
        XCTAssertTrue(cache.validate(url.path),"Unchanged, the copy stands")
        _=try photo("c.png",width:640,height:480,gray:0.2)
        XCTAssertFalse(cache.validate(url.path),"The photograph was replaced");XCTAssertFalse(cache.holds(url.path))
        XCTAssertEqual(try Imaging.load(url,maxPixel:PhotoCache.pixels).width,640,"and is read afresh")
        // A photograph that cannot be reached is no reason to drop its copy: that is what the copy is for.
        cache.waitUntilWritten();try FileManager.default.removeItem(at:url);XCTAssertTrue(cache.validate(url.path));XCTAssertTrue(cache.holds(url.path))
    }
    func testTheCopiesStayWithinTheirLimitAndCanBeCleared() throws {
        let small=PhotoCache(folder:folder.appendingPathComponent("small"),limit:60_000);PhotoCache.shared=small
        for n in 0..<8 {_=try Imaging.load(try photo("d\(n).png",width:1000,height:800,gray:CGFloat(n)/10),maxPixel:PhotoCache.pixels);small.waitUntilWritten()}
        XCTAssertGreaterThan(small.size,0);small.trim();XCTAssertLessThanOrEqual(small.size,60_000,"Oldest copies go first")
        XCTAssertTrue(small.holds(folder.appendingPathComponent("photos/d7.png").path) || small.size==0)
        small.clear();XCTAssertEqual(small.size,0);XCTAssertFalse(small.holds(folder.appendingPathComponent("photos/d7.png").path))
    }
    func testAPhotographSetAsideOrCutShortIsNotServedFromACopyMadeLater() throws {
        PhotoCache.shared=cache
        let url=try photo("e.png");_=try Imaging.load(url,maxPixel:PhotoCache.pixels);cache.waitUntilWritten()
        Imaging.hold([url.path]);defer{Imaging.release()}
        XCTAssertThrowsError(try Imaging.load(url,maxPixel:PhotoCache.pixels),"Set aside means set aside, copy or no copy")
    }
}
