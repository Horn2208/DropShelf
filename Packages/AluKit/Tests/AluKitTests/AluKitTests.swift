import Foundation
import Testing
@testable import AluKit

@Test func textureHasTwoPixelsPerPointAndIsCached() {
    let a = BrushedTexture.images(width: 10.2, height: 4)
    #expect(a.shade.width == 22 && a.shade.height == 8)
    #expect(a.mask.width == 22 && a.mask.height == 8)
    #expect(BrushedTexture.images(width: 10.2, height: 4).shade === a.shade)
}

@Test func highlightStaysInsideTheSurface() {
    #expect(aluHighlight(0) == 0.38)
    #expect(aluHighlight(-100) == aluHighlight(-1.6))
    #expect((0...1).contains(aluHighlight(1.6)) && (0...1).contains(aluHighlight(-1.6)))
}

@Test func shaderLoadsFromThePackageBundle() {
    #expect(Bundle.module.url(forResource: "default", withExtension: "metallib") != nil)
    #expect(AluShader.available)
}
